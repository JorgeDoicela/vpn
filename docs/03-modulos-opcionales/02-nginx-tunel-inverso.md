# Módulo Opcional 2: Nginx + Certbot (`webroot`) como Túnel Inverso HTTPS

[Volver al Índice General](../00-indice-general.md)

Este documento describe el uso de **Nginx** (binario nativo en C) junto con **Certbot en modo `--webroot`** en la microinstancia Gateway para exponer selectivamente servicios locales que corren en una estación de trabajo o en un homelab (`localhost`) hacia Internet con certificados TLS 1.3 de Let's Encrypt, enrutando el tráfico de forma cifrada a través de WireGuard. Corresponde al script `scripts/modules/05-install-nginx-tunnel.sh`.

---

## 1. Problema que Resuelve

Durante el desarrollo de software o pruebas de integración (webhooks de pagos, WhatsApp, GitHub, demostraciones a clientes), se requiere exponer un servidor local (`localhost:3000` o `localhost:8080`) con HTTPS válido. Servicios como ngrok o Cloudflare Tunnel introducen límites de sesiones, dominios aleatorios o dependencia de intermediarios externos.

Con WireGuard ya operativo, tu laptop o homelab posee una IP fija dentro del túnel (`10.8.0.2` o `10.8.0.10`). Nginx en la microinstancia de OCI termina TLS en `443/tcp` y reenvía el tráfico por la interfaz `wg0` directamente a tu máquina local, manteniendo un consumo de memoria mínimo (~10–15 MB de RAM en reposo).

```mermaid
flowchart LR
    Webhook["Cliente Externo / Webhook (HTTPS :443)"]
    Nginx["Nginx + Certbot TLS 1.3 en Micro #1"]
    WG["Tunel WireGuard (wg0 cifrado)"]
    Local["Laptop / Homelab (10.8.0.2:3000)"]

    Webhook -- "https://dev.tudominio.com" --> Nginx
    Nginx -- "proxy_pass http://10.8.0.2:3000" --> WG
    WG --> Local
```

---

## 2. Requisitos Previos

1. Un dominio o subdominio con registro DNS tipo `A` apuntando a la IPv4 pública de la Micro #1 (ej. `dev.tudominio.com -> <IP_PUBLICA_MICRO1>`). El script `05-install-nginx-tunnel.sh` verifica esta resolución DNS antes de invocar Certbot.
2. Puertos `80/tcp` (desafío ACME HTTP-01 en `/var/www/certbot` y redirección HTTPS) y `443/tcp` abiertos en:
   * **Security List / NSG de la VCN en OCI** (Ingress Rules).
   * **`nftables` mediante archivo *drop-in*** (`/etc/nftables.d/input-30-nginx.nft`):
     ```nft
     # Permitir tráfico HTTP (ACME) y HTTPS para Nginx
     tcp dport { 80, 443 } accept
     ```
     Aplicado con validación previa: `sudo nft -c -f /etc/nftables.conf && sudo nft -f /etc/nftables.conf`.
3. El servicio local en tu laptop/homelab debe escuchar en la IP de WireGuard (`10.8.0.2`) o en `0.0.0.0` (no únicamente en `127.0.0.1`), y el firewall local de tu equipo debe permitir tráfico entrante desde `10.8.0.1` hacia el puerto de desarrollo.

---

## 3. Especificación Declarativa de Nginx + Certbot (`--webroot`)

En lugar de permitir que el plugin `--nginx` de Certbot modifique automáticamente los bloques `server`, se utiliza **Certbot en modo `--webroot`** (`/var/www/certbot`) con `--deploy-hook "systemctl reload nginx"`. Esto mantiene todos los archivos en `/etc/nginx/sites-available/` limpios, deterministas y 100% controlados por las plantillas del repositorio.

### Emisión y renovación automática del certificado

```bash
# Directorio webroot para desafíos ACME HTTP-01
sudo install -d -m 755 /var/www/certbot

# Emisión inicial sin modificar archivos de Nginx
sudo certbot certonly --webroot \
  -w /var/www/certbot \
  -d dev.tudominio.com \
  --email admin@tudominio.com \
  --agree-tos --non-interactive \
  --deploy-hook "systemctl reload nginx"

# Verificar renovación automática gestionada por systemd
systemctl list-timers | grep certbot
```

### Plantilla `/etc/nginx/sites-available/tunnel-dev.conf`

```nginx
# /etc/nginx/sites-available/tunnel-dev.conf — Túnel inverso hacia peer WireGuard
server {
    listen 80;
    listen [::]:80;
    server_name dev.tudominio.com;

    location ^~ /.well-known/acme-challenge/ {
        root /var/www/certbot;
        default_type "text/plain";
        try_files $uri =404;
    }

    location / {
        return 301 https://$host$request_uri;
    }
}

server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name dev.tudominio.com;

    ssl_certificate     /etc/letsencrypt/live/dev.tudominio.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/dev.tudominio.com/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    ssl_session_cache   shared:SSL:10m;
    ssl_session_timeout 1d;

    location / {
        proxy_pass http://10.8.0.2:3000;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
```

Validación obligatoria antes de recargar Nginx:

```bash
sudo nginx -t && sudo systemctl reload nginx
```

> [!IMPORTANT]
> **Coexistencia con el módulo de fallback TCP 443:** Si activas Nginx en `443/tcp` y también necesitas encapsular WireGuard en `443/tcp` (`wstunnel`) para redes estrictas, ambos comparten el mismo puerto `443/tcp` sin conflictos: Nginx recibe todo en `443/tcp` y enruta una `location` WebSocket secreta (ej. `/<TOKEN_SECRETO>/`) hacia `127.0.0.1:8080` donde escucha `wstunnel`. Este esquema se detalla en [03-fallback-redes-estrictas.md](./03-fallback-redes-estrictas.md).

---

## 4. Consideraciones de Seguridad

* **Cierre cuando no se usa:** Un túnel de desarrollo (`dev.tudominio.com`) no debe quedar expuesto indefinidamente si apunta a un servidor de desarrollo sin autenticación. Basta con retirar el enlace simbólico en `/etc/nginx/sites-enabled/` y ejecutar `sudo nginx -t && sudo systemctl reload nginx` sin afectar la VPN ni otros sitios.
* **Protección básica opcional:** Para vistas previas privadas a clientes, Nginx permite añadir `auth_basic` y `auth_basic_user_file` (generado con `htpasswd` en `0640 root:www-data`) directamente en el bloque `location` sin modificar la aplicación local.
* **Presupuesto de recursos:** Nginx consume ~10–15 MB de RAM en reposo; `certbot.timer` ejecuta comprobaciones breves dos veces al día sin mantener procesos residentes.

---

## Navegación

* Anterior: [01-adguard-home-y-dns-interno.md](./01-adguard-home-y-dns-interno.md)
* Siguiente: [03-fallback-redes-estrictas.md](./03-fallback-redes-estrictas.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
