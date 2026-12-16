# Especificación de Scripts, Plantillas y Variables de Entorno

[Volver al Índice General](../00-indice-general.md)

Este documento define el contrato técnico exacto de los archivos que se implementarán en el repositorio durante las fases de código. Sirve como especificación verificable antes de escribir una sola línea de Bash.

> [!NOTE]
> **Estado:** Todos los archivos de **Fase 1** (`scripts/{lib,core,ops}/` y `templates/{system,wireguard,unbound}/`) y **Fase 3** (`scripts/modules/04`–`06` y `templates/{adguard,nginx,fallback}/`) están implementados en el repositorio.

---

## 1. Estándares Obligatorios para Todos los Scripts Bash

Todos los scripts en `scripts/` deberán cumplir:

1. **Cabecera estricta:**
   ```bash
   #!/usr/bin/env bash
   set -euo pipefail
   IFS=$'\n\t'
   ```
2. **Librería compartida (`scripts/lib/common.sh`):** Centraliza logging con timestamp (`/var/log/vpn-infra.log`), verificación de privilegios de `root` (`EUID -eq 0`), detección de distribución (Ubuntu 24.04 / Debian 12-13), detección de OCI, detección automática de `WAN_INTERFACE` e IPv4 pública, respaldos con marca de tiempo (`.bak.YYYYMMDD_HHMMSS`) y carga segura de `.env`.
3. **Validación previa antes de aplicar:** Cualquier cambio crítico de configuración debe validarse en seco antes de recargar servicios (`nft -c -f /etc/nftables.conf`, `unbound-checkconf`, `nginx -t`, verificación de permisos `0600`).
4. **Idempotencia:** Re-ejecutar cualquier script de instalación (`01` a `06`) no debe duplicar reglas de firewall, regenerar claves existentes del servidor ni romper peers ya registrados.
5. **Hardening `systemd`:** Las unidades y *drop-ins* creados para servicios propios (`unbound`, `AdGuardHome`, `wstunnel-server`) deben aplicar mínimo privilegio (`NoNewPrivileges=true`, `PrivateTmp=true`, `CAP_NET_BIND_SERVICE` y usuarios dedicados sin `root` donde aplique).
6. **Linting obligatorio:** Validación sin errores ni advertencias críticas con `shellcheck`.

---

## 2. Catálogo de Scripts a Implementar

| Script | Fase | Responsabilidad exacta | Interacción con servicios |
| :--- | :---: | :--- | :--- |
| `scripts/lib/common.sh` | 1 | Librería común cargada por todos los scripts: logging estructurado, validación de `root`/`.env`, detección de distro (Ubuntu 24.04 / Debian 12-13), detección de OCI, `WAN_INTERFACE`, IPv4 pública y respaldos con timestamp. | Auxiliar (cargada con `source`) |
| `scripts/core/01-system-hardening.sh` | 1 | Detecta OCI, respalda y deshabilita `netfilter-persistent` / `ufw`; habilita Zram si RAM <= 2 GB; escribe `/etc/sysctl.d/99-wireguard.conf`; renderiza `/etc/nftables.conf` y `/etc/nftables.d/` (filter, NAT, MSS, `WG_ALLOW_PEER_TO_PEER`, preservando `SSH_PORT`), valida con `nft -c -f` y habilita `nftables.service`. | `sysctl`, `nftables`, `systemd-zram-generator`, `netfilter-persistent` |
| `scripts/core/02-install-wireguard.sh` | 1 | Instala `wireguard`, `wireguard-tools`, `qrencode`; genera llaves del servidor bajo `umask 077`; renderiza `/etc/wireguard/wg0.conf` limpio (`chmod 600`, sin `PostUp`/`PostDown`) según `WG_IPV6_MODE`; habilita `wg-quick@wg0`. | `wg-quick@wg0.service` |
| `scripts/core/03-install-unbound.sh` | 1 | Instala `unbound`, `dns-root-data` y `ca-certificates`; despliega `/etc/unbound/unbound.conf.d/wireguard.conf` según `UNBOUND_MODE` (`recursive` o `dot`) con `ip-freebind: yes` y `private-address`; crea drop-in `systemd` endurecido (`After=network-online.target`, `NoNewPrivileges=true`, sin ciclo con `wg-quick@wg0`); valida con `unbound-checkconf`. | `unbound.service` |
| `scripts/ops/peer-add.sh` | 1 | Uso: `peer-add.sh <nombre> [--split\|--full] [--ip <ultimo-octeto>]`. Resuelve `WG_ENDPOINT` (dominio o IPv4 pública si es `auto`), genera clave + PSK temporal bajo `umask 077`, asigna siguiente IP libre si no se indica, añade `[Peer]` a `wg0.conf`, aplica `wg syncconf` sin cortes, muestra perfil y QR efímero en terminal y **elimina la clave privada del cliente**. | `wg`, `wg-quick`, `qrencode` |
| `scripts/ops/peer-revoke.sh` | 1 | Uso: `peer-revoke.sh <nombre\|pubkey>`. Revoca el peer inmediatamente en memoria (`wg set wg0 peer <pub> remove`), elimina su bloque en `wg0.conf` y sincroniza con `wg syncconf` sin cortar otros peers. | `wg`, `wg-quick` |
| `scripts/ops/healthcheck.sh` | 1 | Auditoría de solo lectura que verifica: permisos `0600` en `/etc/wireguard/`, ausencia de claves privadas de clientes en disco, `ip_forward`, BBR, `wg0` activa, `nft list ruleset` (política `drop`, NAT, MSS y ausencia de `icmp-host-prohibited`), `ss -ulnp` sin `0.0.0.0:53`, resolución DNSSEC y consumo de RAM/Zram. Devuelve exit code `0` si pasa o `1` si falla algún control crítico. | Solo lectura (`wg`, `nft`, `ss`, `dig`, `sysctl`) |
| `scripts/modules/04-install-adguard.sh` | 3 | Instala el binario oficial de AdGuard Home en `/opt/AdGuardHome/` bajo usuario `adguard` con hardening `systemd` (`CAP_NET_BIND_SERVICE`, `NoNewPrivileges=true`); migra Unbound a `127.0.0.1:5335`; configura AdGuard en `10.8.0.1:53` (panel en `10.8.0.1:3000`); añade `/etc/nftables.d/input-20-adguard.nft` validado con `nft -c -f`. | `unbound.service`, `AdGuardHome.service`, `nftables.service` |
| `scripts/modules/05-install-nginx-tunnel.sh` | 3 | Instala `nginx` y `certbot`; verifica resolución DNS del dominio; crea `/var/www/certbot`; emite certificado TLS vía Certbot `--webroot` con `--deploy-hook "systemctl reload nginx"`; despliega plantilla declarativa en `/etc/nginx/sites-available/`; añade `/etc/nftables.d/input-30-nginx.nft` y valida con `nginx -t` y `nft -c -f`. | `nginx.service`, `certbot.timer`, `nftables.service` |
| `scripts/modules/06-install-tcp443-fallback.sh` | 3 | Instala `wstunnel` bajo usuario `wstunnel` con hardening `systemd` en `127.0.0.1:8080 -> 127.0.0.1:51820` (WG) y `127.0.0.1:22` (SSH) detrás de Nginx (`--wstunnel`); incluye `--nginx-stream` para multiplexar HTTPS + SSH nativo en `443/tcp` (`ngx_stream_ssl_preread`) y `--ssh-443` para modo emergencia sin Nginx. | `wstunnel-server.service`, `nginx.service` o `sshd.service`, `nftables.service` |

---

## 3. Catálogo de Plantillas (`templates/`)

| Plantilla | Destino en el servidor |
| :--- | :--- |
| `templates/system/sysctl-wireguard.conf` | `/etc/sysctl.d/99-wireguard.conf` |
| `templates/system/zram-generator.conf` | `/etc/systemd/zram-generator.conf` |
| `templates/system/nftables.conf.tpl` | `/etc/nftables.conf` |
| `templates/wireguard/wg0.conf.tpl` | `/etc/wireguard/wg0.conf` |
| `templates/wireguard/client.conf.tpl` | Generación efímera de perfiles de cliente (`scripts/ops/peer-add.sh`) |
| `templates/unbound/unbound-wireguard.conf.tpl` | `/etc/unbound/unbound.conf.d/wireguard.conf` |
| `templates/unbound/unbound-systemd-override.conf` | `/etc/systemd/system/unbound.service.d/wireguard.conf` |
| `templates/adguard/adguard-home.yaml.tpl` | `/opt/AdGuardHome/AdGuardHome.yaml` |
| `templates/adguard/adguard-home.service.tpl` | `/etc/systemd/system/AdGuardHome.service` |
| `templates/nginx/nginx-tunnel.conf.tpl` | `/etc/nginx/sites-available/tunnel-dev.conf` |
| `templates/nginx/nginx-wstunnel.conf.tpl` | `/etc/nginx/sites-available/wstunnel.conf` |
| `templates/fallback/wstunnel-server.service.tpl` | `/etc/systemd/system/wstunnel-server.service` |

---

## 4. Diccionario Completo de Variables de Entorno (`.env.example`)

El archivo `.env` real **nunca** se versiona en Git (bloqueado en `.gitignore`). Solo se versiona `.env.example`.

| Variable | Tipo | Valor por defecto | Obligatoria | Descripción técnica |
| :--- | :--- | :--- | :---: | :--- |
| `WG_INTERFACE` | string | `wg0` | Sí | Nombre de la interfaz virtual de WireGuard. |
| `WG_PORT` | integer | `51820` | Sí | Puerto UDP de escucha del túnel WireGuard. |
| `WG_ENDPOINT` | string | `auto` | Sí | `auto` (o vacío) detecta la IPv4 pública automáticamente; o especificar un FQDN personalizado (ej. `vpn.tudominio.com`). |
| `WAN_INTERFACE` | string | *(autodetectado)* | No | Interfaz de salida a Internet (`ens3`, `eth0`, `enp0s3`). Si se deja vacío, se detecta vía `ip -br route show default`. |
| `SSH_PORT` | integer | `22` | Sí | Puerto SSH activo del servidor para protegerlo explícitamente al aplicar `/etc/nftables.conf`. |
| `WG_IPV4_CIDR` | cidr | `10.8.0.0/24` | Sí | Subred IPv4 privada del túnel. |
| `WG_SERVER_IPV4` | ip | `10.8.0.1` | Sí | Dirección IPv4 de la interfaz `wg0` y del resolver DNS interno. |
| `WG_IPV6_MODE` | enum | `block-leaks` | Sí | Modo IPv6: `dual-stack` (VPS con IPv6 público), `block-leaks` (VPS solo-IPv4 capturando `::/0`), o `disabled`. |
| `WG_IPV6_CIDR` | cidr | `fd42:42:42::/64` | Condicional | Prefijo IPv6 ULA del túnel (requerido si `WG_IPV6_MODE != disabled`). |
| `WG_SERVER_IPV6` | ip | `fd42:42:42::1` | Condicional | Dirección IPv6 de `wg0`. |
| `WG_MTU` | integer | `1420` | Sí | MTU de `wg0` y perfiles estándar (reducir a `1280` en enlaces con encapsulación adicional). |
| `WG_ALLOW_PEER_TO_PEER` | boolean | `true` | Sí | Permite tráfico `wg0 -> wg0` en `nftables` (necesario para acceder a homelab/equipos entre peers). |
| `OCI_VCN_CIDR` | cidr | `10.0.0.0/16` | No | Subred privada de la VCN de Oracle Cloud, añadida automáticamente a perfiles Split Tunnel. |
| `UNBOUND_MODE` | enum | `recursive` | Sí | Modo de resolución DNS de Unbound: `recursive` (servidores raíz + DNSSEC) o `dot` (DNS-over-TLS verificado). |
| `UNBOUND_DOT_UPSTREAMS` | string | `9.9.9.9@853#dns.quad9.net,149.112.112.112@853#dns.quad9.net` | Condicional | Lista separada por comas de servidores *upstream* DoT cuando `UNBOUND_MODE=dot`. |
| `UNBOUND_UPSTREAM_PORT` | integer | `5335` | No | Puerto loopback al que se migra Unbound cuando se activa AdGuard Home. |
| `ADGUARD_PANEL_PORT` | integer | `3000` | No | Puerto del panel web de AdGuard Home (enlazado solo a `WG_SERVER_IPV4`). |
| `CERTBOT_EMAIL` | string | `admin@tudominio.com` | Condicional | Correo para certificados ACME de Let's Encrypt vía Certbot `--webroot` (si se usa módulo 05 o 06 con TLS). |
| `NGINX_TUNNEL_DOMAIN` | string | `dev.tudominio.com` | Condicional | Dominio base de ejemplo para túnel inverso HTTPS hacia peers. |
| `NGINX_TUNNEL_UPSTREAM` | string | `10.8.0.2:3000` | Condicional | Dirección `IP:puerto` del peer WireGuard destino del túnel inverso en Nginx. |
| `WSTUNNEL_DOMAIN` | string | `vpn.tudominio.com` | Condicional | Dominio TLS usado por `wstunnel` sobre TCP 443. |
| `WSTUNNEL_LOCAL_PORT` | integer | `8080` | No | Puerto local en loopback donde escucha `wstunnel server` detrás de Nginx. |
| `WSTUNNEL_PATH_PREFIX` | string | *(autogenerado 32 hex)* | No | Ruta secreta de upgrade WebSocket para evitar escaneos casuales. |

---

## 5. Política de `.gitignore` Obligatoria

Antes de cualquier despliegue o prueba local, `.gitignore` debe bloquear explícitamente:

```gitignore
# Secretos y configuraciones locales
.env
.env.*
!.env.example

# Claves y perfiles criptográficos
*.key
*.pub
*.psk
*.conf
!templates/**/*.conf
!templates/**/*.conf.tpl

# Archivos temporales y backups
*.bak
*.bak.*
*.log
tmp/
```

---

## Navegación

* Anterior: [02-homelab-cgnat-y-movilidad.md](../04-casos-de-uso/02-homelab-cgnat-y-movilidad.md)
* Siguiente: [02-guia-oracle-cloud-vcn.md](./02-guia-oracle-cloud-vcn.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
