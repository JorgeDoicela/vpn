# Hoja de Ruta, Matriz de Diagnóstico y Auditoría Final

[Volver al Índice General](../00-indice-general.md)

Este documento establece el plan de ejecución por fases para implementar el repositorio, probarlo en la microinstancia de Oracle Cloud y verificar su estado en producción.

---

## 1. Hoja de Ruta de Implementación por Fases

```mermaid
flowchart LR
    F0["Fase 0: Documentacion y Especificacion (Completada)"]
    F1["Fase 1: Nucleo VPN + Unbound + Peer Manager (Completada)"]
    F2["Fase 2: Validacion Real en OCI Micro #1 (Completada)"]
    F3["Fase 3: Modulos Opcionales (AdGuard, Nginx, TCP 443) (Completada)"]
    F4["Fase 4: Integracion Nodo ARM, Homelab y Publicacion"]

    F0 --> F1 --> F2 --> F3 --> F4
```

### Fase 0 — Documentación y Especificación Técnica (Estado actual)
* [x] Definir arquitectura nativa sin Docker y presupuesto de RAM para OCI `E2.1.Micro`.
* [x] Definir stack de producción (`nftables` puro declarativo, WireGuard limpio sin `PostUp`/`PostDown`, Unbound `recursive`/`dot`, endpoint dinámico IP/dominio, Nginx + Certbot `webroot`, condición de carrera Unbound/systemd y `wg syncconf` sin doble `sudo`).
* [x] Documentar la biblioteca completa en `docs/` bajo taxonomía numérica y actualizar `README.md`.

### Fase 1 — Implementación del Núcleo en el Repositorio (Completada)
* [x] Crear `.gitignore`, `.gitattributes` (LF estricto) y `.env.example`.
* [x] Crear librería compartida `scripts/lib/common.sh` (Ubuntu 24.04 + Debian 12/13, OCI, logging, backups).
* [x] Crear plantillas organizadas por subsistema en `templates/{system,wireguard,unbound}/`.
* [x] Implementar y validar sintaxis (`bash -n`; ejecutar `shellcheck` en host Linux/OCI en Fase 2) de:
  * `scripts/core/01-system-hardening.sh`
  * `scripts/core/02-install-wireguard.sh`
  * `scripts/core/03-install-unbound.sh`
  * `scripts/ops/peer-add.sh` y `scripts/ops/peer-revoke.sh`
  * `scripts/ops/healthcheck.sh`

### Fase 2 — Pruebas Reales en Oracle Cloud (Micro #1) — *Completada*
* [x] Abrir `51820/udp` en el Network Security Group (`nsg-vpn`) asignado únicamente a la VNIC de Micro #1 y apuntar el dominio VPN en modo `DNS only`.
* [x] Ejecutar `scripts/core/01-system-hardening.sh`, `scripts/core/02-install-wireguard.sh` y `scripts/core/03-install-unbound.sh` en `VM.Standard.E2.1.Micro` (Ubuntu 24.04.5 LTS).
* [x] Reiniciar el servidor (`sudo reboot`) y verificar con `scripts/ops/healthcheck.sh` (`PASS=20 | WARN=0 | FAIL=0`, `246 MB` RAM usados, Zram activo, DNSSEC operativo y sin ciclo `systemd`).
* [x] Provisionar cliente móvil 4G (QR efímero), verificar salida por la IP pública del Gateway (`<IP_PUBLICA_SERVIDOR>`) y validar revocación en caliente (`peer-add` + `peer-revoke`) sin cortar peers activos.

### Fase 3 — Módulos Opcionales Nativos (`scripts/modules/` y `templates/{adguard,nginx,fallback}/`) — *Completada*
* [x] Implementar y validar `scripts/modules/04-install-adguard.sh` y plantillas `templates/adguard/` (encadenado a Unbound `127.0.0.1:5335` + `http://vpn.internal:3000` + drop-in `nftables`).
* [x] Implementar y validar `scripts/modules/05-install-nginx-tunnel.sh` y plantilla `templates/nginx/nginx-tunnel.conf.tpl` (Nginx + Certbot `--webroot` + `certbot.timer` hacia `10.8.0.x`).
* [x] Implementar y validar `scripts/modules/06-install-tcp443-fallback.sh` y plantillas `templates/nginx/nginx-wstunnel.conf.tpl` + `templates/fallback/wstunnel-server.service.tpl` (`wstunnel` detrás de Nginx sobre TCP 443 y opción `--ssh-443`).
* [x] Validar en producción los 6 servicios simultáneos (`active`), `shellcheck` limpio, TLS 1.3 (`HTTP/2 404` en dominio VPN) y RAM total medida de `296 MiB` usados (`655 MiB` disponibles).

### Fase 4 — Integración de Infraestructura Completa y Divulgación
* [x] Agregar archivo `LICENSE` (MIT) y actualizar referencias en `README.md`.
* [ ] Conectar estación de trabajo (laptop personal) con perfil `--full` (y opcional `--split`) y validar acceso privado a Micro #1 y al Nodo ARM.
* [ ] *(Opcional)* Cerrar puerto `22/tcp` público en el Nodo ARM (24 GB) si se desea acceso SSH exclusivo vía VPN, manteniendo siempre respaldo previo validado.
* [ ] *(Opcional)* Conectar equipo doméstico/homelab detrás de CGNAT y probar túnel inverso `https://preview.tudominio.com`.
* [ ] Enlazar repositorio desde el artículo en `DoicelaDev`.

---

## 2. Matriz de Diagnóstico de Casos Límite en Producción

| Síntoma observado | Causa raíz probable | Verificación y corrección |
| :--- | :--- | :--- |
| Handshake exitoso pero sin salida a Internet | `ip_forward = 0`, regla `REJECT` de OCI activa, interfaz incorrecta en `WAN_IF` de `/etc/nftables.conf` o cadena `forward` bloqueando `wg0`. | Ejecutar `sysctl net.ipv4.ip_forward`, `sudo nft list ruleset` y verificar `WAN_IF` en `/etc/nftables.conf`. |
| Handshake nunca ocurre (`latest handshake` vacío) | Puerto `51820/udp` cerrado en OCI Security List, clave pública desalineada o red local bloqueando UDP saliente. | Revisar Security List en OCI; capturar en servidor con `sudo tcpdump -ni <WAN_IFACE> udp port 51820 -nn`. Si el cliente está en red que bloquea UDP, usar módulo `wstunnel` (TCP 443). |
| Sitios cargan a medias o SSH se congela al listar archivos | *Path MTU Blackhole* por MTU excedido en redes móviles CGNAT o PPPoE. | Confirmar regla `tcp option maxseg size set rt mtu` en `nftables` y bajar `MTU = 1280` en el perfil del cliente. |
| Unbound falla tras `reboot` con `cannot bind 10.8.0.1` o `wg-quick@wg0` queda inactivo | Falta `ip-freebind: yes` en Unbound, o existe un ciclo circular en `systemd` por declarar `After=wg-quick@wg0.service` en el *drop-in* de Unbound. | Confirmar `ip-freebind: yes` en `wireguard.conf` y que `/etc/systemd/system/unbound.service.d/wireguard.conf` solo declare `After=network-online.target` (nunca `wg-quick@wg0.service`). |
| Navegación lenta al inicio de conexiones en VPS solo-IPv4 | `WG_IPV6_MODE=dual-stack` configurado sin IPv6 real en el VPS, o `do-ip6: yes` en Unbound sin ruta IPv6. | Cambiar a `WG_IPV6_MODE=block-leaks` con `do-ip6: no` en Unbound, o habilitar IPv6 real en la VCN de OCI. |
| Fuga DNS o país real visible con VPN activa | Cliente usando DNS del router local o tráfico IPv6 saliendo fuera del túnel. | Confirmar `DNS = 10.8.0.1` y `AllowedIPs = 0.0.0.0/0, ::/0`; probar `dig +short example.com @10.8.0.1`. |
| La conexión móvil o del homelab muere tras ~3 min de inactividad | El router CGNAT elimina el mapeo UDP por inactividad. | Confirmar `PersistentKeepalive = 25` en el bloque `[Peer]` del cliente. |
| Conflicto en puerto `443/tcp` al activar `06-install-tcp443-fallback.sh` | Nginx y `sshd` intentando escuchar simultáneamente en `443/tcp`. | Usar `wstunnel` detrás de Nginx en `443/tcp`, multiplexar HTTPS + SSH con `nginx stream` (`ssl_preread`), o usar `--ssh-443` únicamente si Nginx no está instalado. |

---

## 3. Checklist de Auditoría de Seguridad (`healthcheck.sh`)

Criterios que debe validar automáticamente `scripts/ops/healthcheck.sh` antes de considerar el despliegue apto para producción:

* [ ] Permisos `0700` en `/etc/wireguard/keys` y `0600` en `/etc/wireguard/wg0.conf` y `/etc/wireguard/keys/server.key`.
* [ ] Cero claves privadas de clientes (`*.key` distintas de `server.key`) almacenadas en el servidor.
* [ ] `net.ipv4.ip_forward = 1`, `net.ipv4.tcp_congestion_control = bbr` y buffers UDP de 4 MB activos y persistentes en `/etc/sysctl.d/99-wireguard.conf`.
* [ ] Ausencia de reglas `REJECT --reject-with icmp-host-prohibited` heredadas de OCI y `netfilter-persistent` deshabilitado.
* [ ] `nftables.service` activo, `/etc/nftables.conf` validado con `nft -c -f`, política `drop` en `input` y `forward`, permitiendo únicamente `51820/udp` (y `22/tcp` / `80,443/tcp` si aplica) hacia el exterior.
* [ ] Reglas `masquerade` y `tcp option maxseg size set rt mtu` presentes en `nft list ruleset` (incluyendo `table ip6 nat` si `WG_IPV6_MODE=dual-stack`).
* [ ] Puerto `53` (Unbound o AdGuard Home) escuchando exclusivamente en `127.0.0.1` / `10.8.0.1` (y `fd42:42:42::1`), **nunca** en `0.0.0.0:53` ni `[::]:53`.
* [ ] Validación DNSSEC operativa (`dig +dnssec example.com @10.8.0.1` exitoso y `sigfail.verteiltesysteme.net` devolviendo `SERVFAIL`).
* [ ] Si AdGuard Home está instalado: panel web enlazado solo a `10.8.0.1:3000` (inaccesible desde IP pública) y *upstream* apuntando a `127.0.0.1:5335`.
* [ ] Zram activo en instancias con `<= 2 GB` RAM y consumo total de memoria dentro del presupuesto (`< 350 MB` con stack completo; medido real: `~296 MiB` con `655 MiB` disponibles).
* [ ] Revocación y sincronización en caliente verificadas con `sudo bash -c 'wg syncconf wg0 <(wg-quick strip wg0)'`.

---

## Navegación

* Anterior: [02-guia-oracle-cloud-vcn.md](./02-guia-oracle-cloud-vcn.md)
* Siguiente: [04-guia-despliegue-paso-a-paso.md](./04-guia-despliegue-paso-a-paso.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
