# Módulo Opcional 3: Contingencia para Redes Estrictas (Fallback TCP 443)

[Volver al Índice General](../00-indice-general.md)

Este documento especifica las estrategias de contingencia 100% autoalojadas para mantener acceso a la VPN y a SSH cuando el usuario se encuentra en una red restrictiva (universidad, oficina corporativa, hotel) que bloquea el puerto `22/tcp` y bloquea tráfico UDP saliente (incluyendo `51820/udp`). Corresponde al script `scripts/modules/06-install-tcp443-fallback.sh`.

---

## 1. Matriz de Escenarios de Bloqueo

| Nivel de restricción de la red local | Qué está bloqueado | Mecanismo que funciona |
| :--- | :--- | :--- |
| **Nivel 1 — Bloqueo básico** | Filtros DNS, categorías web, puerto `22/tcp`, pero UDP saliente permitido. | **WireGuard estándar (`51820/udp`)** sin cambios. |
| **Nivel 2 — Firewall estricto (solo TCP 80/443)** | Todo UDP saliente bloqueado y puerto `22/tcp` bloqueado. | **Opción A:** `wstunnel` encapsulando WireGuard sobre WebSocket/TLS (`443/tcp`). |
| **Nivel 3 — Equipo restringido sin cliente VPN** | No se puede instalar cliente WireGuard en el equipo, puerto `22/tcp` bloqueado. | **Opción B:** `sshd` escuchando en `443/tcp` + túnel dinámico SOCKS5 (`ssh -D`). |

---

## 2. Opción A (Recomendada): WireGuard sobre WebSocket/TLS (`wstunnel` en TCP 443)

`wstunnel` (binario único compilado en Rust, ~10–15 MB de RAM) encapsula los datagramas UDP de WireGuard dentro de una conexión WebSocket estándar sobre TLS (`wss://`) en el puerto `443/tcp`. Para el firewall de la red local, la conexión es tráfico HTTPS estándar hacia un servidor web legítimo.

### Flujo de tráfico (integrado detrás de Nginx)

```mermaid
flowchart LR
    subgraph Cliente["Laptop del Usuario (Red Estricta)"]
        WGCli["WireGuard Cliente (Endpoint 127.0.0.1:51820)"]
        WSCli["wstunnel client (UDP 51820 -> WSS :443)"]
    end

    Firewall["Firewall Corporativo / Universidad (Solo permite TCP :443)"]

    subgraph Micro1["Micro #1 (OCI Gateway)"]
        Nginx["Nginx TLS 1.3 :443 (Location secreta /{PREFIX})"]
        WSSrv["wstunnel server (127.0.0.1:8080 -> UDP 127.0.0.1:51820)"]
        WGSrv["WireGuard Kernel (127.0.0.1:51820)"]
    end

    WGCli --> WSCli
    WSCli -- "HTTPS/WSS TCP :443" --> Firewall
    Firewall --> Nginx
    Nginx -- "Path autorizado" --> WSSrv
    WSSrv -- "UDP local" --> WGSrv
```

### Especificación en el servidor (Micro #1)

1. **Servicio `wstunnel-server.service` (usuario sin privilegios `wstunnel` y hardening `systemd`):**
   Escucha únicamente en loopback (`127.0.0.1:8080`), restringiendo el reenvío exclusivamente al puerto UDP local de WireGuard (`127.0.0.1:51820`) y al puerto SSH local (`127.0.0.1:22`, útil para acceso SSH portable sin permisos de Administrador), exigiendo un prefijo secreto (`--restrict-http-upgrade-path-prefix`), con `NoNewPrivileges=true`, `ProtectSystem=strict` y `PrivateTmp=true`:
   ```bash
   /usr/local/bin/wstunnel server \
     --restrict-to 127.0.0.1:51820 \
     --restrict-to 127.0.0.1:22 \
     --restrict-http-upgrade-path-prefix <TOKEN_SECRETO_32_CHARS> \
     ws://127.0.0.1:8080
   ```
2. **Integración en `/etc/nginx/sites-available/wstunnel.conf`:**
   ```nginx
   server {
       listen 443 ssl http2;
       listen [::]:443 ssl http2;
       server_name vpn.tudominio.com;

       ssl_certificate     /etc/letsencrypt/live/vpn.tudominio.com/fullchain.pem;
       ssl_certificate_key /etc/letsencrypt/live/vpn.tudominio.com/privkey.pem;
       ssl_protocols       TLSv1.2 TLSv1.3;
       ssl_prefer_server_ciphers off;

       location ^~ /<TOKEN_SECRETO_32_CHARS>/ {
           proxy_pass http://127.0.0.1:8080;
           proxy_http_version 1.1;
           proxy_set_header Upgrade $http_upgrade;
           proxy_set_header Connection "upgrade";
           proxy_set_header Host $host;
           proxy_read_timeout 3600s;
           proxy_send_timeout 3600s;
           proxy_buffering off;
       }

       # Cualquier otra petición devuelve 404 limpio
       location / {
           return 404;
       }
   }
   ```
   *(Si no se utiliza Nginx, `wstunnel server` puede escuchar directamente en `wss://0.0.0.0:443` usando certificados emitidos por Certbot `standalone` o `webroot`).*

### Uso desde el cliente cuando UDP está bloqueado

1. Iniciar el túnel local en la laptop:
   ```bash
   wstunnel client \
     -L "udp://127.0.0.1:51820:127.0.0.1:51820?timeout_sec=0" \
     --http-upgrade-path-prefix <TOKEN_SECRETO_32_CHARS> \
     wss://vpn.tudominio.com:443
   ```
2. Activar un perfil secundario de WireGuard (`laptop-tcp443.conf`) idéntico al normal, pero con:
   * `Endpoint = 127.0.0.1:51820`
   * `MTU = 1280` (margen adicional por encapsulación TCP/TLS/WebSocket)
   * Ruta estática para que la IP pública del VPS salga por el gateway físico local (evitando bucle de enrutamiento en modo Full Tunnel).

### Uso alternativo sin permisos de Administrador ni cliente WireGuard (`SSH` sobre `wstunnel`)

En equipos donde no se pueden instalar drivers de red (ej. Windows sin cuenta de Administrador), el binario portable `wstunnel` puede usarse directamente como `ProxyCommand` de SSH sobre `HTTPS 443` (compatible con PowerShell, terminal Linux/macOS, WSL y VS Code Remote-SSH):

```sshconfig
Host vpn-gateway-443
    HostName 127.0.0.1
    User <usuario>
    IdentityFile ~/.ssh/tu_clave_privada
    ProxyCommand wstunnel client --http-upgrade-path-prefix <TOKEN_SECRETO_32_CHARS> -L stdio://127.0.0.1:22 wss://vpn.tudominio.com:443
```

Conexión directa: `ssh vpn-gateway-443` (o túnel dinámico SOCKS5 con `ssh -D 1080 -N vpn-gateway-443`).

> [!WARNING]
> **Falsos positivos de antivirus en `wstunnel.exe` (Windows):** Aunque `erebe/wstunnel` es software *open-source* en Rust, diversos motores antivirus y Safe Browsing clasifican el ejecutable de Windows como `Riskware / NetTool / Proxytool` por ser una herramienta de túneles de uso dual. En equipos Windows corporativos con EDR/antivirus estricto se recomienda evitar descargar `wstunnel.exe` y utilizar en su lugar:
> 1. **El binario Linux dentro de WSL** (`wstunnel_*_linux_amd64.tar.gz`) si dispones de WSL, o
> 2. **Multiplexación HTTPS + SSH en `443/tcp` con `ngx_stream_ssl_preread_module`** (Sección 4) para conectarte con el `ssh` nativo sin descargar binarios adicionales, o
> 3. **Consola web / Cloud Shell del proveedor cloud** desde el navegador.

> [!WARNING]
> **Penalización TCP-sobre-TCP:** Encapsular WireGuard (que transporta tráfico TCP interno) dentro de un túnel TCP (`wstunnel`) puede introducir degradación si existe pérdida severa de paquetes (*TCP meltdown*). Este modo debe usarse **únicamente como contingencia** en redes que bloquean UDP; en cualquier red donde UDP 51820 funcione, usar siempre WireGuard directo.

---

## 3. Opción B (Emergencia sin cliente VPN): `sshd` en Puerto `443/tcp`

Cuando el usuario no utiliza Nginx en la Micro #1 y necesita una vía de emergencia desde cualquier terminal (sin instalar software adicional):

1. Configurar `/etc/ssh/sshd_config.d/99-port443.conf`:
   ```text
   Port 22
   Port 443
   PasswordAuthentication no
   PermitRootLogin no
   KbdInteractiveAuthentication no
   ```
2. Abrir `443/tcp` en `nftables` (vía `/etc/nftables.d/input-40-ssh443.nft` validado con `nft -c -f /etc/nftables.conf`) y en la Security List de OCI.
3. Uso desde una red bloqueada:
   * **Acceso SSH directo hacia la Micro #1 y salto al nodo ARM 24 GB:**
     ```bash
     ssh -p 443 -J usuario@<IP_MICRO1>:443 usuario@10.0.0.10
     ```
   * **Navegación web cifrada mediante proxy SOCKS5 local:**
     ```bash
     ssh -D 1080 -N -p 443 usuario@<IP_MICRO1>
     ```
     Luego configurar el navegador para usar Proxy SOCKS5 en `127.0.0.1:1080` con resolución DNS remota activada.

> [!NOTE]
> Las opciones **Nginx en `:443`** y **`sshd` directo en `:443`** son mutuamente excluyentes en una misma IPv4 salvo que se utilice multiplexación en capa 4 (ver Sección 4).

---

## 4. Opción C (0 Descargas en el Cliente): Multiplexar HTTPS y SSH en `443/tcp` con Nginx `stream`

Si necesitas conectarte por `ssh -p 443` usando únicamente el cliente `ssh` nativo de Windows/Linux/macOS (**cero descargas, cero permisos de Administrador y cero alertas de antivirus**) **sin renunciar a Nginx en el puerto `443/tcp`**, ejecuta:

```bash
sudo ./scripts/modules/06-install-tcp443-fallback.sh --nginx-stream
```

El módulo oficial **`ngx_stream_ssl_preread_module`** de Nginx (`libnginx-mod-stream` en Ubuntu/Debian) inspecciona el primer paquete de cada conexión entrante en `443/tcp`:

* Si detecta un *ClientHello* TLS (`$ssl_preread_protocol` no vacío) -> reenvía a `127.0.0.1:8443` (donde escuchan tus bloques `server` HTTPS de Nginx).
* Si no es TLS (tráfico SSH) -> reenvía a `127.0.0.1:22` (`sshd`).

Ejemplo de bloque `stream` añadido automáticamente en `/etc/nginx/nginx.conf` (fuera del bloque `http { ... }`):

```nginx
stream {
    map $ssl_preread_protocol $upstream_443 {
        ""        127.0.0.1:22;
        default   127.0.0.1:8443;
    }

    server {
        listen 443;
        listen [::]:443;
        ssl_preread on;
        proxy_pass $upstream_443;
    }
}
```

*(Los bloques `server` HTTPS en `/etc/nginx/sites-available/*.conf` pasan a escuchar en `listen 127.0.0.1:8443 ssl http2;`).*

### Conexión desde cualquier terminal sin software adicional

```bash
# SSH directo sobre puerto 443
ssh -p 443 -i ~/.ssh/tu_clave usuario@vpn.tudominio.com

# Opcional: túnel dinámico SOCKS5 cifrado sobre 443 (sin permisos de Administrador)
ssh -p 443 -D 1080 -N -i ~/.ssh/tu_clave usuario@vpn.tudominio.com
```

#### Navegación web cifrada mediante el túnel SOCKS5 (sin instalar VPN ni permisos de Administrador)

Con el comando `ssh -p 443 -D 1080 -N ...` activo en una terminal:

* **Google Chrome / Chromium (Windows PowerShell, perfil temporal aislado que no altera tu navegador normal):**
  ```powershell
  & "C:\Program Files\Google\Chrome\Application\chrome.exe" `
    --proxy-server="socks5://127.0.0.1:1080" `
    --host-resolver-rules="MAP * ~NOTFOUND , EXCLUDE 127.0.0.1" `
    --user-data-dir="$env:TEMP\chrome-vpn-socks" `
    "https://ifconfig.me"
  ```
  * `--user-data-dir` fuerza una instancia aislada (sin esta bandera, Chrome ignora `--proxy-server` si ya hay otra ventana abierta).
  * `--host-resolver-rules` obliga a resolver DNS únicamente a través del túnel SOCKS5 (previene fugas DNS locales).
  * Al terminar: cerrar esa ventana de Chrome, presionar `Ctrl + C` en la terminal SSH y eliminar la carpeta temporal (`Remove-Item -Recurse -Force "$env:TEMP\chrome-vpn-socks"`).
* **Firefox:** *Ajustes -> Configuración de red -> Configuración manual de proxy* -> **Servidor SOCKS v5:** `127.0.0.1`, **Puerto:** `1080` y marcar **Proxy DNS al usar SOCKS v5**.

#### Saltar a otros servidores (OCI VCN o VPS externos) con `ProxyJump` sobre `443/tcp`

Cuando el puerto `22/tcp` está bloqueado en tu red local y no tienes WireGuard instalado, puedes usar el Gateway como bastión (*jump host*) sobre `443/tcp` mediante `ProxyJump` en `~/.ssh/config` (compatible con PowerShell, Linux/macOS y VS Code Remote-SSH). Todas las llaves privadas permanecen únicamente en tu equipo local:

```sshconfig
Host vpn-gateway-443
    HostName vpn.tudominio.com
    Port 443
    User <usuario>
    IdentityFile ~/.ssh/tu_clave_gateway

Host oci-prod-arm
    HostName 10.0.0.10
    User ubuntu
    IdentityFile ~/.ssh/tu_clave_arm
    ProxyJump vpn-gateway-443

Host vps-externo
    HostName 203.0.113.50
    User root
    IdentityFile ~/.ssh/tu_clave_vps
    ProxyJump vpn-gateway-443
```

Conexión directa: `ssh oci-prod-arm` o `ssh vps-externo`.

> [!NOTE]
> **Permisos de llave privada en Windows (`UNPROTECTED PRIVATE KEY FILE`):** Si OpenSSH en Windows rechaza la llave por herencia de permisos de la carpeta (ej. Escritorio), corrígelos sin necesidad de permisos de Administrador en PowerShell:
> ```powershell
> $k = "C:\ruta\a\tu_clave_privada"
> icacls $k /inheritance:r
> icacls $k /grant:r "$($env:USERNAME):(R)"
> ```

> [!WARNING]
> **Limitación frente a DPI:** Esta técnica atraviesa cualquier firewall que bloquee el puerto `22/tcp` por número de puerto, pero **no** atraviesa firewalls corporativos con inspección profunda de paquetes (DPI) que exijan protocolo TLS válido en el puerto `443/tcp`. En redes con DPI estricto se requiere `wstunnel` (Opción A) o Cloud Shell.

---

## Navegación

* Anterior: [02-nginx-tunel-inverso.md](./02-nginx-tunel-inverso.md)
* Siguiente: [01-acceso-servidores-y-cierre-ssh.md](../04-casos-de-uso/01-acceso-servidores-y-cierre-ssh.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
