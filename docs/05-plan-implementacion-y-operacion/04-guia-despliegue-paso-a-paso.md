# Guía de Despliegue Paso a Paso en Producción (AWS, GCP, OCI, VPS y Servidor Propio)

[Volver al Índice General](../00-indice-general.md)

Este documento describe el procedimiento completo y reproducible para desplegar el núcleo VPN en **cualquier servidor Linux (Ubuntu 24.04 LTS o Debian 12/13)** con kernel >= 5.6: **AWS EC2, Google Cloud (GCP), Oracle Cloud (OCI), Hetzner, DigitalOcean, Vultr, Linode o servidor propio/homelab**. Incluye la configuración opcional de dominio, alternativas de acceso cuando la red bloquea el puerto 22 y la resolución de incidentes reales encontrados durante la validación.

> [!NOTE]
> **Alcance verificado:** Procedimiento completo de **Fases 1, 2 y 3** validado en producción (Ubuntu 24.04.5 LTS en OCI `VM.Standard.E2.1.Micro`, `952 MiB` RAM física): núcleo VPN (`01`–`03`), reinicio en frío, auditoría `healthcheck.sh`, cliente móvil 4G, revocación en caliente y los tres módulos opcionales (`04` AdGuard Home, `05` Nginx + Certbot `--webroot` y `06` `wstunnel` detrás de Nginx) operando simultáneamente con `296 MiB` de RAM usados (`655 MiB` disponibles).

---

## 1. Apertura del Puerto `51820/udp` en el Firewall Perimetral

Antes de configurar el sistema operativo, la red o firewall externo del proveedor debe permitir el tráfico entrante hacia WireGuard:

* **Puerto requerido:** `51820/udp` desde `0.0.0.0/0` (y `::/0` si usas Dual-Stack IPv6).
* **Puerto administrativo:** `22/tcp` para acceso inicial por SSH.

### 1.1. Amazon Web Services (AWS EC2)
1. Ir a `EC2` -> `Instances` -> seleccionar la instancia -> pestaña **Security**.
2. Abrir el **Security Group** asignado -> **Edit inbound rules** -> **Add rule**:
   * **Type:** `Custom UDP`
   * **Port range:** `51820`
   * **Source:** `Anywhere-IPv4` (`0.0.0.0/0`) *(y `Anywhere-IPv6` `::/0` si usas Dual-Stack)*.
3. Guardar con **Save rules**.

### 1.2. Google Cloud Platform (GCP Compute Engine)
1. Ir a `VPC network` -> `Firewall` -> **Create a firewall rule**.
2. Configurar:
   * **Direction of traffic:** `Ingress` | **Action on match:** `Allow`
   * **Targets:** `Specified target tags` -> etiqueta `vpn-wireguard`
   * **Source IPv4 ranges:** `0.0.0.0/0`
   * **Protocols and ports:** `Specified protocols and ports` -> marcar **UDP** y escribir `51820`.
3. Ir a `Compute Engine` -> `VM instances` -> **Edit** en tu instancia -> añadir la network tag `vpn-wireguard` y guardar.

### 1.3. Hetzner, DigitalOcean, Vultr y Linode
* En el panel de **Cloud Firewall** del proveedor, crea una regla **Inbound**:
  * **Protocol:** `UDP` | **Port:** `51820` | **Sources:** `All IPv4` (`0.0.0.0/0`).
  * Asigna ese firewall únicamente a la instancia VPN.

### 1.4. Oracle Cloud Infrastructure (OCI) — Aislamiento mediante NSG (Recomendado)
En OCI, agregar `51820/udp` en la `Default Security List` expone esa regla en **todas** las instancias de la subred pública. Si compartes la subred con otros servidores (por ejemplo, una instancia ARM de producción), la práctica recomendada es aislar la regla en un **Network Security Group (NSG)** asignado únicamente a la VNIC de la instancia VPN:

1. Ir a `Networking` -> `Virtual Cloud Networks` -> seleccionar tu VCN -> pestaña **Security**.
2. En **Network Security Groups**, crear (o seleccionar) un grupo dedicado (ej. `nsg-vpn`) con esta regla en **Security Rules**:

| Dirección | Stateless | Source Type | Source CIDR | Protocolo | Source Port | Destination Port | Descripción |
| :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| Ingress | No | CIDR | `0.0.0.0/0` | UDP | All | `51820` | Tráfico VPN WireGuard |

3. Verificar en la pestaña **VNICs** del NSG si ya está enlazado a tu instancia Gateway. Si aparece vacío (*No items to display*):
   * Ir a `Compute` -> `Instances` -> entrar a la instancia Gateway (`VM.Standard.E2.1.Micro`).
   * Pestaña **Networking** -> tabla **Attached VNICs** -> clic en el enlace de la `Primary VNIC`.
   * En **Network security groups**, pulsar **Edit**, seleccionar `nsg-vpn` y guardar con **Save changes**.

### 1.5. Servidor Propio / Homelab / Bare-Metal / Proxmox
1. Asignar una **IP LAN estática** al servidor Linux (ej. `192.168.1.50`).
2. En el router principal de la red, configurar **Port Forwarding (NAT / Virtual Server)**:
   * **Puerto externo/interno:** `51820` | **Protocolo:** `UDP` | **Destino:** `192.168.1.50`.
3. **Requisito crítico:** Tu ISP debe asignarte una **IPv4 pública real** (fija o dinámica con DDNS). Si tu conexión está detrás de **CGNAT**, el servidor propio no puede actuar como gateway receptor de Internet; en ese caso debe conectarse como peer hacia un VPS en la nube (ver [02-homelab-cgnat-y-movilidad.md](../04-casos-de-uso/02-homelab-cgnat-y-movilidad.md)).

---

## 2. Configuración del Endpoint: IP Directa vs. Dominio Personalizado

El proyecto funciona tanto **sin dominio** como **con dominio propio**:

### Opción A: Sin dominio (IPv4 pública directa)
No necesitas crear ningún registro DNS. En el Paso 4 dejarás `WG_ENDPOINT="auto"` en `.env` y los scripts detectarán automáticamente la IPv4 pública del servidor al generar perfiles de clientes.

### Opción B: Con dominio propio (ej. `vpn.tudominio.com`)
1. En el panel DNS de tu proveedor (Cloudflare, Route53, Namecheap, etc.), crea un registro tipo **`A`**:
   * **Name / Subdominio:** `vpn`
   * **IPv4 address:** `<IP_PUBLICA_DEL_SERVIDOR>`
   * **TTL:** `Auto`
2. Si usas **Cloudflare**, desactiva el interruptor **Proxy status** para que quede en **gris (`DNS only`)**.

> [!CAUTION]
> **Incompatibilidad de Cloudflare Proxy (nube naranja) con WireGuard:** El proxy estándar de Cloudflare únicamente reenvía tráfico HTTP/HTTPS (`80/tcp`, `443/tcp`). Si se deja activada la nube naranja, los paquetes UDP al puerto `51820` se descartan antes de llegar al servidor y el túnel nunca completará el handshake.

---

## 3. Acceso SSH al Servidor (Estándar y Contingencia si Bloquean el Puerto 22)

### Conexión estándar desde terminal local
```bash
chmod 400 ~/.ssh/tu_clave_privada
ssh -i ~/.ssh/tu_clave_privada <usuario>@<IP_PUBLICA>
```
*(En Ubuntu suele ser `ubuntu` o `root`; en Debian suele ser `admin`, `debian` o `root`).*

### Contingencia: cuando la red local bloquea el puerto `22/tcp` saliente
En redes universitarias, corporativas o Wi-Fi restrictivas que bloquean `22/tcp` saliente, utiliza la consola web o Cloud Shell de tu proveedor (opera dentro del navegador sobre HTTPS `443/tcp`):

* **AWS EC2:** `EC2` -> `Instances` -> **Connect** -> **EC2 Instance Connect** (en navegador) o **AWS CloudShell** (`>_`).
* **Google Cloud (GCP):** `Compute Engine` -> `VM instances` -> botón **SSH** (abre consola en el navegador) o **Cloud Shell** (`>_`).
* **Hetzner / DigitalOcean / Vultr:** **Web Console / Access Console** dentro del panel de la instancia.
* **Servidor propio:** consola física, IPMI/iDRAC o consola noVNC de Proxmox.
* **Oracle Cloud (OCI):**
  1. Abrir **Oracle Cloud Shell** (`>_` en la barra superior derecha).
  2. En el menú superior derecho de Cloud Shell, pulsar **Upload** y subir tu **clave privada** SSH (sin extensión `.pub`).
  3. Aplicar permisos restrictivos y conectar por SSH:
     ```bash
     chmod 400 ~/tu_clave_privada
     ssh -i ~/tu_clave_privada ubuntu@<IP_PUBLICA>
     ```

> [!WARNING]
> **Error común al subir claves:** Si se sube por error el archivo `.pub` (clave pública) en lugar de la clave privada, SSH devolverá `Load key "...pub": invalid format` y `Permission denied (publickey)`. Verificar siempre que el archivo subido sea la clave privada.

---

## 4. Clonado, Auditoría con `shellcheck` y Configuración de `.env`

### 4.1. Clonar el repositorio y auditar scripts
Si `git` no está instalado en una imagen mínima, instálalo primero (`sudo apt-get update && sudo apt-get install -y git`):

```bash
git clone https://github.com/JorgeDoicela/vpn.git
cd vpn
sudo apt-get update && sudo apt-get install -y shellcheck
shellcheck -x -P scripts/core:scripts/ops scripts/lib/common.sh scripts/core/*.sh scripts/ops/*.sh
```

> [!NOTE]
> **Nota sobre `SC1091` en `shellcheck`:** Si se ejecuta `shellcheck -x` desde la raíz sin la bandera `-P scripts/core:scripts/ops`, `shellcheck` emite el aviso informativo `SC1091` al no encontrar `../lib/common.sh` respecto al directorio actual. Con `-P scripts/core:scripts/ops`, sigue las rutas relativas correctamente y la validación termina limpia.

### 4.2. Configurar variables de entorno (`.env`)
Crea `.env` a partir de la plantilla (nunca se versiona en Git):

```bash
cp .env.example .env
```

Edítalo con `nano .env` según tu entorno:
* **Sin dominio:** deja `WG_ENDPOINT="auto"`.
* **Con dominio propio:** cambia `WG_ENDPOINT="vpn.tudominio.com"` (o con `sed -i 's/^WG_ENDPOINT="auto"/WG_ENDPOINT="vpn.tudominio.com"/' .env`).
* **Modo DNS (`UNBOUND_MODE`):** `recursive` (por defecto, consulta directa a root servers con DNSSEC) o `dot` (DNS-over-TLS hacia `UNBOUND_DOT_UPSTREAMS`).
* **Modo IPv6 (`WG_IPV6_MODE`):** `block-leaks` (por defecto si tu VPS es solo IPv4), `dual-stack` (si tu VPS tiene IPv6 público enrutado) o `disabled`.

Verifica las variables clave antes de ejecutar la instalación:

```bash
grep -E '^(WAN_INTERFACE|SSH_PORT|WG_ENDPOINT|WG_PORT|WG_IPV6_MODE|UNBOUND_MODE)=' .env
```

Ejemplo verificado con dominio personalizado en VPS solo-IPv4:

```text
WAN_INTERFACE=""
SSH_PORT=22
WG_PORT=51820
WG_ENDPOINT="vpn.tudominio.com"
WG_IPV6_MODE="block-leaks"
UNBOUND_MODE="recursive"
```

---

## 5. Ejecución de `01-system-hardening.sh` (Endurecimiento, Zram y `nftables`)

Ejecuta el primer script del núcleo:

```bash
sudo ./scripts/core/01-system-hardening.sh
```

Comportamiento ejecutado y verificado (en Ubuntu 24.04 LTS, `ens3`, `952 MB` RAM física):
1. Detección automática de distribución (`ubuntu` o `debian`), interfaz WAN (`ens3`, `eth0`, etc.) y proveedor OCI.
2. Si detecta OCI o reglas `REJECT` heredadas, respalda `/etc/iptables/rules.v4` (y `v6`) y deshabilita `netfilter-persistent` (y `ufw` si estuviera activo) para evitar conflictos de firewall al reiniciar.
3. Si la RAM física es `<= 2 GB`, instala `systemd-zram-generator` y activa 512 MB de Zram con compresión `zstd`.
4. Aplica `/etc/sysctl.d/99-wireguard.conf` (`net.ipv4.ip_forward=1`, `tcp_congestion_control=bbr`, buffers UDP de 4 MB).
5. Renderiza `/etc/nftables.conf`, valida sintaxis en seco con `nft -c -f` antes de aplicar y habilita `nftables.service` preservando `SSH_PORT` (`22/tcp`) y abriendo `WG_PORT` (`51820/udp`).

### Incidente detectado y corregido en campo (`trap RETURN`)
* **Síntoma observado en primera prueba:** Al finalizar el script tras imprimir `Paso 01 completado`, Bash mostró `./scripts/core/01-system-hardening.sh: line 136: tmp_nft: unbound variable`.
* **Causa raíz:** En Bash bajo `set -u`, `trap 'rm -f "${tmp_nft}"' RETURN` definido dentro de una función se hereda al retorno de `main()`, momento en el cual la variable `local tmp_nft` ya salió de alcance.
* **Corrección aplicada en el repositorio (`01`, `02` y `03`):** Se reemplazó por `trap 'rm -f "${tmp_nft:-}"; trap - RETURN' RETURN` para desregistrar el trap al salir de cada función y proteger la expansión.

---

## 6. Ejecución de `02-install-wireguard.sh` (WireGuard en Kernel)

```bash
sudo ./scripts/core/02-install-wireguard.sh
```

*(Si clonaste antes de la corrección del `trap RETURN`, ejecuta `git pull` antes de correr el script `02`).*

Comportamiento ejecutado y verificado:
1. Instala `wireguard`, `wireguard-tools` y `qrencode`.
2. Genera `server.key` (`0600`) y `server.pub` (`0644`) bajo `umask 077` en `/etc/wireguard/keys/` (idempotente: no sobrescribe si ya existen).
3. Escribe `/etc/wireguard/wg0.conf` (`0600`) limpio sin `PostUp`/`PostDown` (delegados a `nftables`), preservando bloques `[Peer]` existentes si se re-ejecuta.
4. Habilita e inicia `wg-quick@wg0.service` dejando la interfaz `wg0` activa en `51820/udp`.

Verificación rápida opcional en el servidor:

```bash
sudo wg show wg0
sudo nft list ruleset | head -n 30
```

---

## 7. Ejecución de `03-install-unbound.sh` (Resolución DNS Privada)

```bash
sudo ./scripts/core/03-install-unbound.sh
```

Comportamiento ejecutado y verificado en producción (`Ubuntu 24.04`):
1. Instalación de `unbound`, `dns-root-data` y `dnsutils` (`ca-certificates` ya presente).
2. Renderizado de `/etc/unbound/unbound.conf.d/wireguard.conf` en modo `recursive` (con `ip-freebind: yes`, `do-ip6: no` en modo `block-leaks` y reglas `private-address`).
3. Validación de sintaxis con `unbound-checkconf` antes de aplicar.
4. Creación del *drop-in* endurecido en `/etc/systemd/system/unbound.service.d/wireguard.conf` (`After=network-online.target`, `NoNewPrivileges=true`, `PrivateTmp=true`) y habilitación de `unbound.service`.
5. Verificación automática de sockets: escucha exclusiva en `127.0.0.1:53` y `10.8.0.1:53` (sin exposición en `0.0.0.0:53`).

### Incidente detectado tras el primer reinicio (`systemd ordering cycle` y `nftables`)
* **Síntoma 1:** Tras `sudo reboot`, `wg-quick@wg0.service` quedó `inactive (dead)` y `journalctl` registró `nss-lookup.target: Found ordering cycle on wg-quick@wg0.service/stop ... Job wg-quick@wg0.service/stop deleted`.
* **Causa raíz 1:** `wg-quick@.service` incluye `After=nss-lookup.target` y `unbound.service` incluye `Before=nss-lookup.target`. Declarar `After=wg-quick@wg0.service` en el *drop-in* de Unbound cerró un ciclo circular en `systemd`. Como Unbound ya cuenta con `ip-freebind: yes` para enlazar `10.8.0.1` sin que `wg0` exista todavía, se eliminó `wg-quick@wg0.service` del *drop-in* de Unbound.
* **Síntoma 2:** `healthcheck.sh` reportó `Politica DROP no verificada en input y/o forward de nftables` aunque las reglas eran correctas.
* **Causa raíz 2:** En Ubuntu 24.04, `nft list ruleset` imprime `priority filter; policy drop;` (nombre simbólico) en lugar de `priority 0; policy drop;`. Se actualizó `healthcheck.sh` para aceptar `priority (filter|0)`.

---

## 8. Reinicio en Frío y Auditoría Automatizada (`healthcheck.sh`)

Para comprobar que todos los servicios (`nftables`, `wg-quick@wg0`, `unbound`, `systemd-zram-setup@zram0`) arrancan de forma autónoma y sin condiciones de carrera tras un reinicio real:

```bash
sudo reboot
```

Al reconectar por SSH:

```bash
cd ~/vpn
sudo ./scripts/ops/healthcheck.sh
```

Salida verificada en producción tras corregir el ciclo `systemd` de Unbound y la expresión de prioridad de `nftables`:

```text
=== Auditoria de Seguridad y Operacion VPN ===
[PASS] Permisos 700 correctos en /etc/wireguard/keys
[PASS] Permisos 600 correctos en /etc/wireguard/keys/server.key
[PASS] Permisos 600 correctos en /etc/wireguard/wg0.conf
[PASS] Cero claves privadas de clientes almacenadas en /etc/wireguard
[PASS] net.ipv4.ip_forward = 1
[PASS] Control de congestion TCP BBR activo
[PASS] Buffers UDP >= 4 MB (rmem_max=4194304, wmem_max=4194304)
[PASS] netfilter-persistent deshabilitado/inactivo
[PASS] nftables.service activo
[PASS] Sintaxis de /etc/nftables.conf valida (nft -c -f)
[PASS] Sin reglas REJECT icmp-host-prohibited de OCI
[PASS] Politica por defecto DROP en cadenas input y forward de nftables
[PASS] Reglas NAT masquerade y ajuste TCP MSS presentes en nftables
[PASS] Interfaz wg0 activa (peers registrados: 0)
[PASS] Puerto 53 no expuesto en 0.0.0.0 ni [::]
[PASS] Resolver DNS escuchando en 10.8.0.1:53
[PASS] Resolucion DNS funcional via 10.8.0.1 (example.com)
[PASS] Validacion DNSSEC operativa (sigfail.verteiltesysteme.net -> SERVFAIL)
[PASS] Zram activo en instancia <= 2 GB RAM
[PASS] Consumo de memoria dentro del presupuesto: 246 MB usados (< 280 MB)

=== Resumen: PASS=20 | WARN=0 | FAIL=0 ===
```

---

## 9. Provisión de Clientes (QR Efímero), Validación Real y Revocación en Caliente

### 9.1. Provisión de dispositivo móvil y laptop
Para agregar un dispositivo con túnel completo (`--full`) o dividido (`--split`):

```bash
# Dispositivo móvil (escanear QR con la app oficial de WireGuard)
sudo ./scripts/ops/peer-add.sh movil --full

# Laptop (Full Tunnel o Split Tunnel)
sudo ./scripts/ops/peer-add.sh laptop --full
```

Cómo cargar el perfil en cada tipo de dispositivo:
* **Móvil (Android / iOS):** en la app oficial de **WireGuard**, pulsar **`+` -> Escanear desde código QR** y apuntar al QR mostrado en terminal.
* **Laptop / PC (Windows / macOS):** en la app oficial de **WireGuard**, pulsar **Agregar túnel -> Agregar túnel vacío**, copiar y pegar el bloque `[Interface]` + `[Peer]` impreso encima del QR, guardar y pulsar **Activar**.
  * *Nota en Windows con cuentas sin permisos de Administrador:* la interfaz gráfica de WireGuard requiere una cuenta perteneciente al grupo *Administradores*. Si dispones de credenciales de Administrador autorizadas y prefieres activarlo por CLI sin abrir la GUI, puedes usar: `& "C:\Program Files\WireGuard\wireguard.exe" /installtunnelservice "C:\ruta\perfil.conf"` (y `/uninstalltunnelservice <nombre>` para desactivarlo).
* **Cliente Linux:** guardar el bloque `[Interface]` + `[Peer]` en `/etc/wireguard/wg0.conf` (`chmod 600`) y activar con `sudo wg-quick up wg0` (o `sudo systemctl enable --now wg-quick@wg0` para reconexión automática).

Comprobaciones verificadas desde cliente Android sobre red móvil 4G:
* Dirección IP de salida reportada por `ifconfig.me` y `dnsleaktest.com`: IP pública del servidor Gateway (`<IP_PUBLICA_SERVIDOR>`).
* Handshake y tráfico activo verificados en el servidor mediante `sudo wg show wg0` (`10.8.0.2/32, fd42:42:42::2/128`).
* Para comprobar fuga cero de DNS desde el cliente, ejecutar **Standard test** en `dnsleaktest.com` (debe mostrar únicamente la IP del servidor Gateway).

### 9.2. Prueba de revocación en caliente sin cortes
```bash
sudo ./scripts/ops/peer-add.sh test2 --full
sudo ./scripts/ops/peer-revoke.sh test2
sudo wg show wg0
```

Resultado verificado: el peer `test2` fue revocado inmediatamente en kernel y eliminado de `/etc/wireguard/wg0.conf` mediante `wg syncconf`, manteniendo la sesión del cliente móvil activa sin interrupciones.

### Incidente detectado y corregido en campo (`trap EXIT` en `peer-add.sh` y `peer-revoke.sh`)
* **Síntoma:** En la primera ejecución de ambos scripts, Bash devolvió `tmp_dir: unbound variable` y `tmp_conf: unbound variable` al finalizar `main()`.
* **Causa raíz:** Las variables temporales estaban declaradas con `local` dentro de `main()`. Al finalizar `main()`, Bash destruye sus variables `local` antes de invocar `trap ... EXIT` bajo `set -u`, lo que además podía impedir la limpieza de la carpeta temporal en `/tmp/`.
* **Corrección aplicada en el repositorio:** Se sustituyeron por variables de alcance de script (`EPHEMERAL_DIR` y `TMP_WG_CONF`) evaluadas de forma segura (`${VAR:-}`) en el manejador `trap EXIT`, verificando ejecución limpia con código de salida `0`.

---

## 10. Despliegue y Verificación de los Módulos Opcionales (Fase 3)

Los tres módulos de la Fase 3 son **independientes y opcionales**: puedes instalar solo los que necesites o los tres en orden (`04` -> `05` -> `06`).

---

### 10.1. Módulo `04` — AdGuard Home Nativo encadenado a Unbound

**Qué aporta:** bloqueo global de publicidad y rastreadores en todos tus dispositivos (laptop y celular incluso en datos 4G/5G) y resolución de dominios internos privados (`.internal`) manteniendo Unbound como *upstream* local con DNSSEC.

**Puertos nuevos en el firewall del proveedor:** ninguno. Tanto DNS (`10.8.0.1:53`) como el panel web (`10.8.0.1:3000`) escuchan únicamente dentro de `wg0`.

#### Instalación y auditoría
```bash
cd ~/vpn
git pull
shellcheck -x -P scripts/core:scripts/ops:scripts/modules scripts/lib/common.sh scripts/modules/*.sh
sudo ./scripts/modules/04-install-adguard.sh
sudo ./scripts/ops/healthcheck.sh
```

Qué realiza automáticamente el script:
1. Detecta la arquitectura (`amd64` o `arm64`) y descarga el binario oficial de AdGuard Home en `/opt/AdGuardHome/AdGuardHome`.
2. Crea el usuario de sistema sin privilegios `adguard` y configura `AdGuardHome.service` con `CAP_NET_BIND_SERVICE`, `NoNewPrivileges=true`, `ProtectSystem=strict` y `PrivateTmp=true`.
3. Migra Unbound de `10.8.0.1:53` a `127.0.0.1:5335` (conservando `UNBOUND_MODE=recursive|dot` y todas sus directivas de endurecimiento) y valida con `unbound-checkconf`.
4. Genera `/opt/AdGuardHome/AdGuardHome.yaml` con `127.0.0.1:5335` como *upstream* y *bootstrap* único, y la reescritura inicial `vpn.internal -> 10.8.0.1`.
5. Crea `/etc/nftables.d/input-20-adguard.nft` permitiendo `3000/tcp` únicamente desde `wg0` y valida con `nft -c -f /etc/nftables.conf`.

#### Verificación desde el cliente (celular o laptop con VPN activa)
1. Abrir en el navegador `http://vpn.internal:3000` (o `http://10.8.0.1:3000`).
2. Confirmar que carga el **Panel de control de AdGuard Home** con **Protección** activada y consultas DNS registrándose.
3. Para añadir más dominios privados internos (ej. `db.prod.internal -> 10.0.0.10`, `casa.internal -> 10.8.0.10`): ir en el panel a **Filtros -> Reescrituras de DNS -> Añadir reescritura de DNS**.
4. **Actualización futura del binario:** ejecutar `sudo ./scripts/modules/04-install-adguard.sh --upgrade` (conserva tu `AdGuardHome.yaml` y filtros actuales).
5. **Protección opcional con contraseña del panel:** aunque el puerto `3000/tcp` es inaccesible desde Internet, si compartes la VPN con terceros puedes añadir un usuario con hash bcrypt (`htpasswd -B -n -C 10 admin`) en la clave `users:` de `/opt/AdGuardHome/AdGuardHome.yaml` y reiniciar `AdGuardHome.service`.

---

### 10.2. Módulo `05` — Nginx + Certbot (`--webroot`) Túnel Inverso HTTPS

**Qué aporta:** funciona como un **ngrok propio sin intermediarios**. Permite exponer temporalmente con HTTPS válido una aplicación o API que corre en tu propia computadora (`localhost:3000`, `localhost:5173`, etc.) para mostrar avances a clientes o recibir webhooks (Stripe, WhatsApp, GitHub) pasando cifrado por la VPN.

**Por qué usar un subdominio separado del dominio VPN:**
* `vpn.tudominio.com` queda reservado exclusivamente para WireGuard (`51820/udp`) y para el fallback `wstunnel` (`443/tcp`, que devuelve `404` en raíz).
* Un subdominio dedicado y entendible para clientes (ej. `preview.tudominio.com`, `demo.tudominio.com`, `staging.tudominio.com` o `dev.tudominio.com`) se usa para el túnel inverso HTTPS, evitando conflictos entre bloques `server` de Nginx.

#### Paso 1: Abrir `80/tcp` y `443/tcp` en el firewall del proveedor
* **AWS EC2:** Security Group -> *Inbound rules* -> añadir `HTTP (80/tcp)` y `HTTPS (443/tcp)` desde `0.0.0.0/0`.
* **Google Cloud (GCP):** `VPC network` -> `Firewall` -> regla `Ingress` para `tcp:80,443` hacia la etiqueta de tu VM.
* **Hetzner / DigitalOcean / Vultr / Linode:** Cloud Firewall -> reglas `Inbound` para `80/tcp` y `443/tcp`.
* **Oracle Cloud (OCI):** en `<Tu VCN>` -> `Security` -> `Network Security Groups`, verificar que `nsg-web` tenga `Ingress` `0.0.0.0/0 -> TCP -> 80` y `443`. Luego en la `Primary VNIC` de la instancia VPN -> **Network security groups** -> **Edit** -> añadir `nsg-web` junto a `nsg-vpn` (sin quitar `nsg-vpn`) y pulsar **Save changes**.
* **Servidor propio / Homelab:** agregar *Port Forwarding* en el router para `80/tcp` y `443/tcp` hacia la IP LAN fija del servidor.

#### Paso 2: Crear el registro DNS del subdominio
En tu proveedor DNS (ej. Cloudflare), crear un registro tipo **`A`**:
* **Name:** `preview` *(o el subdominio elegido)*
* **IPv4 address:** `<IP_PUBLICA_DEL_SERVIDOR>`
* **Proxy status (Cloudflare):** **Desactivado (gris / `DNS only`)**, obligatorio para que el script verifique la IP real y Certbot `--webroot` complete el desafío ACME HTTP-01.

#### Paso 3: Configurar `.env` y ejecutar el script `05`
```bash
cd ~/vpn
sed -i 's/^NGINX_TUNNEL_DOMAIN=.*/NGINX_TUNNEL_DOMAIN="preview.tudominio.com"/' .env
sed -i 's/^CERTBOT_EMAIL=.*/CERTBOT_EMAIL="tu_correo@ejemplo.com"/' .env
# Ajusta NGINX_TUNNEL_UPSTREAM si tu laptop tiene otra IP en wg0 (ej. 10.8.0.3:3000)
grep -E '^(CERTBOT_EMAIL|NGINX_TUNNEL_DOMAIN|NGINX_TUNNEL_UPSTREAM)=' .env
sudo ./scripts/modules/05-install-nginx-tunnel.sh
```

Qué realiza automáticamente el script:
1. Instala `nginx` y `certbot`.
2. Comprueba vía `dig +short A` que `NGINX_TUNNEL_DOMAIN` resuelve exactamente a la IPv4 pública del servidor.
3. Crea `/etc/nftables.d/input-30-nginx.nft` (`tcp dport { 80, 443 } accept`), valida con `nft -c -f` y aplica `nftables`.
4. Crea `/var/www/certbot`, levanta un bloque HTTP temporal y solicita el certificado Let's Encrypt con `certbot certonly --webroot ... --deploy-hook "systemctl reload nginx"` (sin dejar que Certbot modifique manualmente los archivos de Nginx).
5. Despliega la plantilla declarativa TLS 1.2/1.3 en `/etc/nginx/sites-available/tunnel-dev.conf`, valida con `nginx -t` y recarga Nginx.

#### Cómo usar y apagar el túnel inverso en el día a día
* **Para exponer tu app local:** con la VPN activa en tu laptop, levanta tu servidor local escuchando en `0.0.0.0:3000` (o en tu IP del túnel `10.8.0.x:3000`, nunca solo en `127.0.0.1`) y permite en el firewall local de tu PC el tráfico entrante desde `10.8.0.1` al puerto `3000/tcp`. Abre `https://preview.tudominio.com`.
* **Comportamiento cuando tu app local está apagada:** `https://preview.tudominio.com` muestra el candado HTTPS válido con código `HTTP/2 502 Bad Gateway` (señal normal de que Nginx y TLS están activos esperando el upstream).
* **Para cerrar el túnel temporalmente cuando no lo usas:**
  ```bash
  sudo rm -f /etc/nginx/sites-enabled/tunnel-dev.conf
  sudo nginx -t && sudo systemctl reload nginx
  ```
* **Para volver a encenderlo:**
  ```bash
  sudo ln -sfn /etc/nginx/sites-available/tunnel-dev.conf /etc/nginx/sites-enabled/tunnel-dev.conf
  sudo nginx -t && sudo systemctl reload nginx
  ```

---

### 10.3. Módulo `06` — Contingencia `wstunnel` detrás de Nginx (`TCP 443`) y `--ssh-443`

**Qué aporta:** permite usar WireGuard incluso en redes estrictas (universidades, hoteles, oficinas) que bloquean el puerto `22/tcp` y todo tráfico UDP saliente (`51820/udp`), encapsulando los paquetes de WireGuard dentro de una conexión WebSocket estándar sobre HTTPS (`443/tcp`).

#### Instalación en el servidor (modo recomendado `--wstunnel`)
Reutiliza los puertos `80/tcp` y `443/tcp` abiertos en el Módulo `05` y tu dominio VPN (`vpn.tudominio.com` en `DNS only`):

```bash
cd ~/vpn
sed -i 's/^WSTUNNEL_DOMAIN=.*/WSTUNNEL_DOMAIN="vpn.tudominio.com"/' .env
grep -E '^(WSTUNNEL_DOMAIN|WSTUNNEL_LOCAL_PORT|CERTBOT_EMAIL)=' .env
sudo ./scripts/modules/06-install-tcp443-fallback.sh --wstunnel
```

Qué realiza automáticamente el script:
1. Si `WSTUNNEL_PATH_PREFIX` está vacío en `.env`, genera un token criptográfico aleatorio de 32 caracteres hexadecimales (`openssl rand -hex 16`). **Guárdalo en tu gestor de contraseñas; nunca lo subas a Git.**
2. Descarga la última versión oficial de `wstunnel` (binario Rust) en `/usr/local/bin/wstunnel`.
3. Crea el usuario sin privilegios `wstunnel` y activa `wstunnel-server.service` en loopback (`127.0.0.1:8080 -> 127.0.0.1:51820` para WireGuard y `127.0.0.1:22` para SSH portable).
4. Emite certificado TLS vía Certbot `--webroot` para `WSTUNNEL_DOMAIN` y despliega `/etc/nginx/sites-available/wstunnel.conf`, que reenvía únicamente `location ^~ /<TOKEN_SECRETO_32_CHARS>/` hacia `127.0.0.1:8080` y devuelve `HTTP/2 404` en la raíz `/`.

> [!NOTE]
> **Si olvidas el token secreto en el futuro:** puedes consultarlo en tu servidor con `sudo grep restrict-http-upgrade-path-prefix /etc/systemd/system/wstunnel-server.service`.

#### Uso desde el cliente (Windows / Linux / macOS) cuando una red bloquea UDP o puerto 22
1. Descarga el binario portable de `wstunnel` para tu sistema operativo desde las releases oficiales de `erebe/wstunnel` (no requiere instalación ni permisos de Administrador).
2. **Para túnel WireGuard completo sobre `TCP 443`** (en equipos donde sí puedes usar WireGuard):
   ```bash
   wstunnel client \
     -L "udp://127.0.0.1:51820:127.0.0.1:51820?timeout_sec=0" \
     --http-upgrade-path-prefix <TOKEN_SECRETO_32_CHARS> \
     wss://vpn.tudominio.com:443
   ```
   Y activa en WireGuard un perfil secundario con `Endpoint = 127.0.0.1:51820` y `MTU = 1280` (en modo Split Tunnel evita bucles automáticamente; en Full Tunnel requiere ruta estática hacia la IP pública del VPS).
3. **Para entrar por SSH directo SIN instalar WireGuard y SIN permisos de Administrador** (compatible con PowerShell, WSL y VS Code Remote-SSH):
   ```bash
   ssh -i ~/.ssh/tu_clave -o "ProxyCommand=wstunnel client --http-upgrade-path-prefix <TOKEN_SECRETO_32_CHARS> -L stdio://127.0.0.1:22 wss://vpn.tudominio.com:443" usuario@127.0.0.1
   ```
   > [!NOTE]
   > **Falsos positivos de antivirus en Windows (`wstunnel.exe`):** Varios antivirus clasifican `wstunnel.exe` como `Riskware / NetTool / Proxytool` por ser una herramienta de túneles de uso dual. En Windows corporativos evita descargar `wstunnel.exe`: usa el binario Linux dentro de **WSL**, utiliza **Oracle Cloud Shell** en el navegador, o aplica la multiplexación **HTTPS + SSH en `443/tcp` con `nginx stream`** (`ssh -p 443` nativo sin descargas) documentada en [03-fallback-redes-estrictas.md](../03-modulos-opcionales/03-fallback-redes-estrictas.md).

#### Alternativa recomendada en Windows corporativos (0 descargas, 0 alertas AV): `--nginx-stream`
Para entrar por `ssh -p 443` directo con el `ssh` nativo de Windows/Linux/macOS conviviendo con HTTPS en `443/tcp`:

```bash
sudo ./scripts/modules/06-install-tcp443-fallback.sh --nginx-stream
```

Validación real completada desde Windows PowerShell en red con puerto `22/tcp` bloqueado:
1. Sitios HTTPS intactos a través del multiplexor (`curl.exe -sI https://vpn.tudominio.com` -> `404`; `https://preview.tudominio.com` -> `502`/`504`).
2. Conexión SSH directa exitosa sin permisos de Administrador ni descargas:
   ```powershell
   # Si Windows reporta "UNPROTECTED PRIVATE KEY FILE", corregir permisos sin ser Admin:
   $k = "C:\ruta\a\tu_clave_privada"
   icacls $k /inheritance:r
   icacls $k /grant:r "$($env:USERNAME):(R)"

   # Conexion directa por puerto 443
   ssh -p 443 -i $k usuario@vpn.tudominio.com
   ```
3. **Navegación web cifrada por túnel SOCKS5 en Chrome (validada sin permisos de Administrador ni clientes VPN):**
   * **Terminal 1** (mantener abierta):
     ```powershell
     ssh -p 443 -D 1080 -N -i "C:\ruta\a\tu_clave_privada" usuario@vpn.tudominio.com
     ```
   * **Terminal 2** (abre una ventana aislada de Chrome con resolución DNS forzada por el túnel):
     ```powershell
     & "C:\Program Files\Google\Chrome\Application\chrome.exe" `
       --proxy-server="socks5://127.0.0.1:1080" `
       --host-resolver-rules="MAP * ~NOTFOUND , EXCLUDE 127.0.0.1" `
       --user-data-dir="$env:TEMP\chrome-vpn-socks" `
       "https://ifconfig.me"
     ```
   * **Verificación real:** `ifconfig.me` reportó la IPv4 pública del servidor Gateway (`<IP_PUBLICA_SERVIDOR>`) sin modificar el perfil principal de Chrome ni requerir privilegios elevados. Al cerrar, pulsar `Ctrl + C` en la Terminal 1 y eliminar `$env:TEMP\chrome-vpn-socks`.

#### Alternativa sin Nginx (`--ssh-443`)
Si en otro servidor decides **no instalar Nginx** y solo quieres respaldo SSH en `443/tcp`:
```bash
sudo ./scripts/modules/06-install-tcp443-fallback.sh --ssh-443
```
*(El script valida automáticamente que Nginx no ocupe `443/tcp`, valida `sshd -t` y abre `443/tcp` en `/etc/nftables.d/input-40-ssh443.nft`).*

---

### 10.4. Verificación Completa del Stack (6 Servicios Activos y Métricas Reales)

```bash
sudo ./scripts/ops/healthcheck.sh
systemctl is-active nftables wg-quick@wg0 unbound AdGuardHome nginx wstunnel-server
free -h
curl -sI https://vpn.tudominio.com | head -n 1
curl -sI https://preview.tudominio.com | head -n 1
```

Mediciones reales registradas en producción (`Ubuntu 24.04.5 LTS`, OCI `VM.Standard.E2.1.Micro`, `952 MiB` RAM):

| Indicador | Resultado real medido |
| :--- | :--- |
| Servicios activos simultáneos | `nftables`, `wg-quick@wg0`, `unbound`, `AdGuardHome`, `nginx`, `wstunnel-server` (6/6 `active`) |
| Memoria RAM total usada | `296 MiB` usados / **`655 MiB` disponibles** (`~69%` libre) |
| Zram en uso | `15 MiB` de `475 MiB` |
| Respuesta HTTPS raíz VPN (`vpn.tudominio.com`) | `HTTP/2 404` (TLS 1.3 Let's Encrypt válido, silencioso ante escaneos) |
| Respuesta HTTPS túnel (`preview.tudominio.com`) | `HTTP/2 502` (TLS 1.3 Let's Encrypt válido, listo para upstream local) |
| Auditoría `healthcheck.sh` | `PASS=20 | FAIL=0` (panel AdGuard restringido a `10.8.0.1:3000`, DNSSEC operativo) |

---

## 11. Mantenimiento Operativo y Comandos del Día a Día

| Tarea | Comando en el servidor |
| :--- | :--- |
| Ver dispositivos conectados y tráfico | `sudo wg show wg0` |
| Agregar nuevo dispositivo (QR efímero) | `sudo ./scripts/ops/peer-add.sh <nombre> --full` (o `--split`) |
| Revocar dispositivo al instante sin cortes | `sudo ./scripts/ops/peer-revoke.sh <nombre>` |
| Ejecutar auditoría completa de seguridad | `sudo ./scripts/ops/healthcheck.sh` |
| Validar y recargar `nftables` sin riesgo | `sudo nft -c -f /etc/nftables.conf && sudo nft -f /etc/nftables.conf` |
| Probar renovación automática de Certbot | `sudo certbot renew --dry-run` |
| Ver timers de renovación de certificados | `systemctl list-timers \| grep certbot` |
| Revisar historial de instalación/cambios | `sudo tail -n 50 /var/log/vpn-infra.log` |
| Ver logs de un servicio específico | `sudo journalctl -u AdGuardHome -u unbound -u nginx -u wstunnel-server -n 50 --no-pager` |

---

## Navegación

* Anterior: [03-hoja-de-ruta-y-auditoria.md](./03-hoja-de-ruta-y-auditoria.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
