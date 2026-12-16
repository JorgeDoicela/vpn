# Registro de Decisiones Arquitectónicas (ADR)

[Volver al Índice General](../00-indice-general.md)

Este documento registra las decisiones de diseño fundamentales del proyecto, las alternativas evaluadas y las consecuencias técnicas de cada elección.

---

## ADR-001: Despliegue Nativo en Linux frente a Docker Compose + `wg-easy`

* **Estado:** Aceptada.
* **Contexto:** La instancia objetivo (`VM.Standard.E2.1.Micro`) dispone de 1 GB de RAM física y 1/8 de OCPU. Una alternativa habitual en tutoriales es empaquetar `wg-easy`, AdGuard Home y un proxy inverso dentro de Docker Compose.
* **Decisión:** Desplegar todos los servicios de forma **100% nativa** (módulos de kernel para WireGuard y `nftables`, paquetes oficiales para Unbound y Nginx + Certbot, binarios oficiales en Go/Rust para AdGuard Home y `wstunnel`) gestionados directamente por `systemd`.
* **Justificación técnica:**
  1. **Seguridad de claves:** `wg-easy` almacena las claves privadas de todos los clientes en su volumen persistente para regenerar códigos QR desde el panel web y expone un servidor Node.js administrativo. El modelo nativo elimina las claves privadas de clientes del servidor inmediatamente tras su provisión.
  2. **Integridad de Netfilter/`nftables`:** Docker modifica la política de la cadena `FORWARD` e inyecta cadenas propias (`DOCKER`, `DOCKER-USER`) que entran en conflicto frecuente con firewalls declarativos en `nftables` y el enrutamiento de WireGuard.
  3. **Consumo de recursos:** Evitar `dockerd` y `containerd` ahorra entre 100 y 150 MB de RAM fija y elimina capas de red virtuales (`docker0`, veth pairs) innecesarias en un nodo de 1/8 de OCPU.
* **Consecuencia:** La gestión de peers se realiza mediante scripts CLI auditables (`peer-add.sh`, `peer-revoke.sh`) en lugar de una interfaz web para WireGuard.

---

## ADR-002: Zram en Memoria frente a Archivo Swap en Disco en OCI

* **Estado:** Aceptada.
* **Contexto:** En instancias con 1 GB de RAM, las actualizaciones de sistema (`apt`) o la recarga de listas de filtrado DNS pueden producir picos breves de memoria.
* **Decisión:** Configurar **Zram** (512 MB, compresión `zstd` o `lz4`, prioridad alta) como mecanismo de respaldo de memoria en lugar de un archivo Swap tradicional de 2 GB en el Boot Volume.
* **Justificación técnica:**
  * En Oracle Cloud, un Boot Volume mínimo de 50 GB posee IOPS acotados y el nodo tiene 1/8 de OCPU. El *swapping* a disco introduce latencia de I/O que degrada la estabilidad de los túneles UDP y las respuestas DNS.
  * Zram comprime páginas frías directamente en RAM con latencia de microsegundos y sin desgaste ni contención de disco.
* **Consecuencia:** Se instala `systemd-zram-generator` (o `zram-tools`) durante el script `01-system-hardening.sh` únicamente cuando la RAM física detectada es `<= 2 GB`.

---

## ADR-003: Encadenamiento Modular DNS (Unbound Base + AdGuard Home Opcional)

* **Estado:** Aceptada.
* **Contexto:** Unbound ofrece máxima privacidad como resolver recursivo con DNSSEC sin depender de terceros (Cloudflare, Google, Quad9), pero no ofrece listas de bloqueo de anuncios ni interfaz para gestionar reescrituras DNS internas de forma cómoda. AdGuard Home ofrece bloqueo de anuncios y dominios locales, pero por defecto reenvía consultas a terceros.
* **Decisión:**
  * **Modo núcleo (sin AdGuard):** Unbound escucha en `127.0.0.1:53`, `10.8.0.1:53` (y `fd42:42:42::1:53` si IPv6 está activo), soportando dos modos configurables vía `UNBOUND_MODE` en `.env`: `recursive` (por defecto, consulta directa a servidores raíz con DNSSEC) o `dot` (reenvío cifrado DNS-over-TLS verificado hacia *upstreams* configurables).
  * **Modo extendido (con AdGuard):** Al ejecutar `04-install-adguard.sh`, Unbound se reconfigura automáticamente para escuchar exclusivamente en `127.0.0.1:5335`, y AdGuard Home toma `10.8.0.1:53` utilizando `127.0.0.1:5335` como único servidor *upstream*. El panel web de AdGuard Home queda enlazado únicamente a `10.8.0.1:3000` (inaccesible desde Internet).
* **Consecuencia:** Se combinan bloqueo de anuncios, dominios privados internos (`panel.internal`, `db.prod.internal`) y resolución recursiva directa a los servidores raíz con validación DNSSEC.

---

## ADR-004: Manejo Explícito de Dual-Stack IPv6 según Capacidad del VPS

* **Estado:** Aceptada.
* **Contexto:** Enrutar `::/0` desde el cliente hacia un servidor que no tiene reglas NAT IPv6 ni conectividad IPv6 pública genera un *blackhole* silencioso. Por el contrario, omitir `::/0` en una red Wi-Fi con IPv6 nativo produce fugas de tráfico IPv6 fuera de la VPN.
* **Decisión:** Parametrizar explícitamente el modo IPv6 mediante la variable `WG_IPV6_MODE` en `.env`:
  * `dual-stack`: El VPS tiene IPv6 público enrutado. Se configuran `Address`, reglas IPv6 de `nftables` (`inet filter` + `ip6 nat masquerade` + ajuste MSS) y Unbound en `fd42:42:42::1`.
  * `block-leaks` (valor seguro para VPS solo-IPv4): Se mantiene `fd42:42:42::/64` en el túnel y `::/0` en el cliente para capturar y descartar en `nftables` cualquier intento de fuga IPv6 local, con `do-ip6: no` en Unbound.
  * `disabled`: Solo IPv4 (`0.0.0.0/0`), reservado para entornos controlados sin IPv6.
* **Consecuencia:** Se elimina la inconsistencia entre la configuración del servidor y la del cliente.

---

## ADR-005: `nftables` Puro Declarativo (`/etc/nftables.conf`) frente a UFW + `PostUp`/`PostDown` con `iptables`

* **Estado:** Aceptada.
* **Contexto:** Combinar UFW con comandos `iptables` / `ip6tables` en `PostUp`/`PostDown` de `wg0.conf` divide la política de red en dos capas distintas, depende del backend legado de `iptables` y expone a problemas de orden de evaluación o reglas huérfanas. Además, Ubuntu 24.04 y Debian 12/13 utilizan `nftables` de forma nativa en el kernel.
* **Decisión:**
  * Deshabilitar `netfilter-persistent` (heredado en imágenes de OCI) y prescindir de UFW.
  * Centralizar **todas** las reglas (`inet filter` para `input`/`forward`, `ip`/`ip6 nat` para `masquerade` y `tcp option maxseg size set rt mtu` para MSS clamping) en `/etc/nftables.conf`, complementado por inclusiones modulares en `/etc/nftables.d/*.nft` para módulos opcionales.
  * Utilizar coincidencia por nombre de interfaz (`iifname "wg0"`, `oifname "wg0"`) para que `nftables.service` cargue de forma determinista aunque `wg0` aún no exista al inicio del arranque.
  * Validar siempre la sintaxis antes de aplicar mediante `nft -c -f /etc/nftables.conf`.
* **Consecuencia:** `/etc/wireguard/wg0.conf` queda completamente libre de `PostUp`/`PostDown`; el firewall es 100% atómico, declarativo, Dual-Stack nativo y auditable con `nft list ruleset`.

---

## ADR-006: Estrategia de Contingencia ante Redes que Bloquean UDP (`TCP 443`)

* **Estado:** Aceptada.
* **Contexto:** WireGuard opera exclusivamente sobre UDP (`51820/udp`). En redes universitarias, corporativas o de hoteles que bloquean UDP saliente y el puerto `22/tcp`, un despliegue estándar de WireGuard no logra completar el handshake.
* **Decisión:** Incorporar un módulo opcional (`06-install-tcp443-fallback.sh`) 100% autoalojado con dos opciones no excluyentes:
  1. **Primaria (`wstunnel` sobre TLS 443):** Encapsula los datagramas UDP de WireGuard dentro de un WebSocket cifrado sobre `TCP 443` detrás de Nginx como ruta secreta (o en modo standalone si no se instala Nginx). Permite usar el mismo túnel WireGuard sin abrir cuentas en terceros.
  2. **Emergencia sin cliente VPN (`sshd` en TCP 443):** Permite conexión SSH directa y túnel dinámico SOCKS5 (`ssh -D 1080 -p 443`) desde cualquier equipo donde no sea posible instalar clientes VPN (disponible cuando el puerto 443 no lo ocupa Nginx).
* **Consecuencia:** El proyecto mantiene el 100% de soberanía (sin depender del plano de control de Tailscale) y sigue siendo funcional en redes restrictivas.

---

## ADR-007: Nginx + Certbot (`--webroot`) frente a Caddy para Túnel Inverso y Contingencia TLS

* **Estado:** Aceptada.
* **Contexto:** Para el módulo de túnel inverso HTTPS y el proxy WebSocket de `wstunnel` en `443/tcp`, se evaluaron Caddy (binario Go con ACME embebido) y Nginx + Certbot.
* **Decisión:** Utilizar **Nginx nativo + Certbot en modo `--webroot`** con `deploy-hook "systemctl reload nginx"` y renovación automática vía `certbot.timer`.
* **Justificación técnica:**
  1. **Menor huella de memoria:** Nginx en reposo consume ~10–15 MB frente a ~20–30 MB de Caddy.
  2. **Estándar universal en producción Linux:** Facilita la auditoría, el ajuste fino de TLS 1.3, *rate limiting* y *timeouts* de WebSocket, y aporta mayor valor didáctico para administradores Linux.
  3. **Configuración declarativa limpia:** Usar Certbot con `--webroot` (`/var/www/certbot`) evita que el plugin modifique automáticamente los bloques `server` de Nginx, manteniendo los archivos de `/etc/nginx/sites-available/` bajo control estricto de las plantillas del repositorio.
* **Consecuencia:** Antes de emitir el certificado inicial, el dominio configurado debe resolver al IPv4 público de Micro #1 y tener los puertos `80/tcp` y `443/tcp` abiertos en OCI y `nftables`.

---

## Navegación

* Anterior: [02-topologia-oci-y-red.md](./02-topologia-oci-y-red.md)
* Siguiente: [01-hardening-sistema-y-oci.md](../02-nucleo-vpn/01-hardening-sistema-y-oci.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
