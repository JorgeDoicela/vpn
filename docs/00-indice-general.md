# Índice General de Documentación Técnica

Catálogo maestro de la documentación técnica del proyecto **VPN Privada Autoalojada (Kernel Linux + OCI)**. Toda la documentación sigue el estándar Docs-as-Code con taxonomía jerárquica numérica y rutas relativas portables.

> [!IMPORTANT]
> **Estado actual del repositorio:** **Fases 0, 1, 2 y 3 completadas y validadas en producción** (6 servicios nativos activos simultáneamente: `nftables`, `wg-quick@wg0`, `unbound`, `AdGuardHome`, `nginx` y `wstunnel-server`, consumiendo `296 MiB` de RAM de `952 MiB`). Próxima etapa: **Fase 4** (cierre de SSH público en Nodo ARM 24 GB e integración de homelab).

[Volver al README del repositorio](../README.md)

---

## Mapa de Módulos Documentales

### 01. Arquitectura y Decisiones de Diseño

| Documento | Propósito técnico |
| :--- | :--- |
| [01-vision-y-objetivos.md](./01-arquitectura/01-vision-y-objetivos.md) | Problema técnico, modelo de amenazas, alcance funcional, beneficios verificables y limitaciones explícitas. |
| [02-topologia-oci-y-red.md](./01-arquitectura/02-topologia-oci-y-red.md) | Distribución de instancias Always Free en Oracle Cloud (ARM 24 GB + 2 Micro AMD 1 GB), topología VCN, esquema CIDR Dual-Stack y presupuesto de memoria. |
| [03-decisiones-arquitectonicas.md](./01-arquitectura/03-decisiones-arquitectonicas.md) | Registro de decisiones de arquitectura (ADR): stack nativo vs Docker/`wg-easy`, Zram vs Swap en disco, encadenamiento DNS, política Dual-Stack y estrategia anti-bloqueo. |

### 02. Núcleo VPN y Resolución DNS

| Documento | Propósito técnico |
| :--- | :--- |
| [01-hardening-sistema-y-oci.md](./02-nucleo-vpn/01-hardening-sistema-y-oci.md) | Preparación del host Linux (Ubuntu/Debian), tratamiento seguro de reglas `iptables` por defecto en OCI, ajuste de `sysctl` (forwarding, BBR, buffers UDP), `nftables` puro (`/etc/nftables.conf` + `/etc/nftables.d/`) y Zram. |
| [02-wireguard-kernel.md](./02-nucleo-vpn/02-wireguard-kernel.md) | Especificación de `wg0.conf` Dual-Stack limpio (sin `PostUp`/`PostDown`), criptografía Noise_IKpsk2, endpoint dinámico (IP o dominio), MTU/MSS, provisión segura de peers y revocación sin cortes (`wg syncconf`). |
| [03-resolucion-dns-unbound.md](./02-nucleo-vpn/03-resolucion-dns-unbound.md) | Configuración de Unbound en modo `recursive` (DNSSEC) o `dot` (DNS-over-TLS configurable), prevención de condición de carrera en arranque (`ip-freebind` / `systemd` endurecido), soporte IPv6 y defensa ante DNS Rebinding. |

### 03. Módulos Opcionales Nativos

| Documento | Propósito técnico |
| :--- | :--- |
| [01-adguard-home-y-dns-interno.md](./03-modulos-opcionales/01-adguard-home-y-dns-interno.md) | Instalación nativa de AdGuard Home (binario Go) encadenado a Unbound (`10.8.0.1:53 -> 127.0.0.1:5335`), bloqueo global de anuncios/trackers y zonas DNS internas. |
| [02-nginx-tunel-inverso.md](./03-modulos-opcionales/02-nginx-tunel-inverso.md) | Uso de Nginx + Certbot (`--webroot`) nativos como proxy inverso con TLS 1.3 hacia peers de WireGuard (alternativa autoalojada a ngrok). |
| [03-fallback-redes-estrictas.md](./03-modulos-opcionales/03-fallback-redes-estrictas.md) | Contingencia cuando la red local bloquea UDP 51820 y puerto 22: `wstunnel` detrás de Nginx en TCP 443 (WireGuard y SSH portable), respaldo `--ssh-443` y multiplexación HTTPS + SSH con `nginx stream`. |

### 04. Casos de Uso Operativos

| Documento | Propósito técnico |
| :--- | :--- |
| [01-acceso-servidores-y-cierre-ssh.md](./04-casos-de-uso/01-acceso-servidores-y-cierre-ssh.md) | Cierre del puerto 22 público en servidores de producción (ARM 24 GB y otros VPS), acceso privado a bases de datos (PostgreSQL, MySQL, Redis) y paneles internos. |
| [02-homelab-cgnat-y-movilidad.md](./04-casos-de-uso/02-homelab-cgnat-y-movilidad.md) | Acceso remoto a equipos domésticos detrás de CGNAT sin abrir puertos en el router, uso de IP fija OCI para whitelisting, Wake-on-LAN y perfiles Full vs Split Tunnel. |

### 05. Plan de Implementación, OCI y Operación

| Documento | Propósito técnico |
| :--- | :--- |
| [01-especificacion-scripts-y-variables.md](./05-plan-implementacion-y-operacion/01-especificacion-scripts-y-variables.md) | Contrato técnico y arquitectura modular de `scripts/{lib,core,ops,modules}`, `templates/` por subsistema y diccionario de variables `.env`. |
| [02-guia-oracle-cloud-vcn.md](./05-plan-implementacion-y-operacion/02-guia-oracle-cloud-vcn.md) | Matriz exacta de reglas Ingress/Egress en Security Lists y NSGs de Oracle Cloud Infrastructure (OCI) y validación de conectividad de red. |
| [03-hoja-de-ruta-y-auditoria.md](./05-plan-implementacion-y-operacion/03-hoja-de-ruta-y-auditoria.md) | Hoja de ruta por fases, criterios de aceptación, matriz de diagnóstico en producción y checklist de auditoría de seguridad. |
| [04-guia-despliegue-paso-a-paso.md](./05-plan-implementacion-y-operacion/04-guia-despliegue-paso-a-paso.md) | Guía reproducible paso a paso para AWS, GCP, OCI, VPS y servidor propio: firewall/NSG, endpoint por IP o dominio (`DNS only`), SSH/Cloud Shell, `shellcheck`, `.env`, pasos `01`–`03`, reinicio + `healthcheck.sh` (20/20 PASS), provisión/revocación de clientes y errores reales resueltos. |

---

## Convenciones de Esta Documentación

* **Sistemas operativos objetivo:** Ubuntu 24.04 LTS (Noble Numbat) y Debian 12 (Bookworm) / Debian 13 (Trixie), con soporte específico para imágenes de Oracle Cloud Infrastructure (OCI) y compatibilidad con cualquier VPS Linux estándar con kernel >= 5.6.
* **Subred IPv4 de referencia:** `10.8.0.0/24` (servidor `10.8.0.1/24`).
* **Subred IPv6 ULA de referencia:** `fd42:42:42::/64` (servidor `fd42:42:42::1/64`).
* **Puerto primario de túnel:** `51820/udp` (configurable vía `.env`).
* **Puerto de contingencia (módulo opcional):** `443/tcp`.
