# VPN Privada Autoalojada (Kernel Linux + OCI)

Infraestructura modular y 100% nativa en Linux para desplegar una VPN privada basada en **WireGuard en espacio de kernel**, resolución DNS con **Unbound (recursivo con DNSSEC o DNS-over-TLS configurable)** y firewall perimetral unificado con **`nftables` puro (`/etc/nftables.conf`)**, diseñada para operar en cualquier VPS Ubuntu/Debian (AWS EC2, Google Cloud, Hetzner, DigitalOcean, Vultr), servidores propios o una microinstancia Always Free de Oracle Cloud Infrastructure (`VM.Standard.E2.1.Micro`, 1 GB RAM).

El diseño incorpora tres módulos opcionales nativos sin Docker: bloqueo global de anuncios y dominios internos (**AdGuard Home** encadenado a Unbound), túnel inverso HTTPS hacia peers locales (**Nginx + Certbot `webroot`**, alternativa autoalojada a ngrok) y contingencia sobre `TCP 443` (**`wstunnel`** detrás de Nginx o **SSH-443**) para redes restrictivas que bloquean UDP y puerto 22.

> [!IMPORTANT]
> **Estado actual del repositorio:** **Fases 0, 1, 2 y 3 completadas y validadas en producción** (`nftables`, `wg-quick@wg0`, `unbound`, `AdGuardHome`, `nginx` + Certbot `--webroot` y `wstunnel-server` operando simultáneamente con `296 MiB` usados / `655 MiB` disponibles). Próxima etapa: **Fase 4** (cierre de SSH público en Nodo ARM 24 GB e integración de homelab).

---

## Requisitos Previos y Compatibilidad

* **Sistema operativo objetivo:** Ubuntu 24.04 LTS (Noble Numbat) y Debian 12 (Bookworm) / Debian 13 (Trixie) con kernel Linux >= 5.6.
* **Hardware mínimo:** 1 vCPU (1/8 OCPU en OCI `VM.Standard.E2.1.Micro`), 1 GB RAM, 5 GB de disco libre.
* **Red:** Dirección IPv4 pública estática (con o sin dominio personalizado) y acceso a la configuración de firewall perimetral del proveedor (en OCI: Security Lists / Network Security Groups de la VCN).
* **Herramientas en el host destino (instaladas por los scripts de Fase 1):** `nftables`, `wireguard`, `wireguard-tools`, `qrencode`, `unbound`, `dns-root-data`, `ca-certificates`, `systemd-zram-generator`.

---

## Inicio Rápido (Quickstart — Núcleo Fase 1)

El despliegue del núcleo VPN en el servidor destino (cualquier VPS Ubuntu 24.04 / Debian 12-13 u Oracle Cloud) sigue tres pasos reproducibles. Para instrucciones detalladas desde cero (firewall/NSG, dominio o IP directa, contingencia si bloquean puerto 22 y `shellcheck`), consulta la **[Guía de Despliegue Paso a Paso](docs/05-plan-implementacion-y-operacion/04-guia-despliegue-paso-a-paso.md)**.

```bash
# 1. Clonar el repositorio
git clone <URL_DEL_REPOSITORIO> vpn
cd vpn

# 2. Crear configuración local a partir de la plantilla (nunca versionar .env)
cp .env.example .env
nano .env

# 3. Ejecutar núcleo obligatorio (orden secuencial)
sudo ./scripts/core/01-system-hardening.sh
sudo ./scripts/core/02-install-wireguard.sh
sudo ./scripts/core/03-install-unbound.sh
sudo ./scripts/ops/healthcheck.sh
```

---

## Comandos Principales del Ciclo de Vida

| Operación | Comando | Propósito |
| :--- | :--- | :--- |
| Preparar host y OCI | `sudo ./scripts/core/01-system-hardening.sh` | Limpia `REJECT` de OCI, activa Zram, `sysctl` (BBR/forwarding) y `nftables` (filter + NAT + MSS). |
| Instalar WireGuard | `sudo ./scripts/core/02-install-wireguard.sh` | Genera llaves bajo `umask 077`, crea `wg0.conf` Dual-Stack limpio y levanta `wg-quick@wg0`. |
| Instalar Unbound DNS | `sudo ./scripts/core/03-install-unbound.sh` | Configura resolver en modo `recursive` (DNSSEC) o `dot` (DNS-over-TLS) con `ip-freebind: yes`. |
| Agregar peer (QR efímero) | `sudo ./scripts/ops/peer-add.sh <nombre> --full` | Crea perfil (IP automática o dominio), muestra QR, aplica `wg syncconf` sin cortes y borra clave privada del cliente. |
| Revocar peer en caliente | `sudo ./scripts/ops/peer-revoke.sh <nombre>` | Revoca peer en kernel y limpia `wg0.conf` sin desconectar otros clientes. |
| Auditar seguridad | `sudo ./scripts/ops/healthcheck.sh` | Verifica permisos `0600`, `nftables`, puertos abiertos, DNSSEC, NAT y consumo de RAM. |
| Módulos opcionales | `sudo ./scripts/modules/04-*.sh` / `05-*.sh` / `06-*.sh` | Activa AdGuard Home nativo, Nginx + Certbot (`webroot`) o fallback TCP 443 (`--wstunnel`, `--nginx-stream` o `--ssh-443`). |

---

## Estructura Macro del Repositorio

```text
vpn/
├── docs/                  # Documentación técnica modular Docs-as-Code (Fase 0 completada)
│   ├── 00-indice-general.md
│   ├── 01-arquitectura/
│   ├── 02-nucleo-vpn/
│   ├── 03-modulos-opcionales/
│   ├── 04-casos-de-uso/
│   └── 05-plan-implementacion-y-operacion/
├── scripts/               # Automatización modular separada por responsabilidad
│   ├── lib/               # Librería compartida (common.sh)
│   ├── core/              # Aprovisionamiento del núcleo obligatorio (01-03, Fase 1)
│   ├── ops/               # Operación diaria y auditoría (peer-add, peer-revoke, healthcheck, Fase 1)
│   └── modules/           # Módulos opcionales nativos (04-06, Fase 3)
├── templates/             # Plantillas declarativas organizadas por subsistema
│   ├── system/            # Kernel, Zram y nftables (Fase 1)
│   ├── wireguard/         # Servidor wg0 y perfiles cliente (Fase 1)
│   ├── unbound/           # Resolver DNS y override systemd (Fase 1)
│   ├── adguard/           # AdGuard Home nativo (Fase 3)
│   ├── nginx/             # Nginx túnel inverso y wstunnel (Fase 3)
│   └── fallback/          # Servicio wstunnel y contingencia (Fase 3)
├── .env.example           # Plantilla de variables de entorno (incluye WG_ENDPOINT=auto y UNBOUND_MODE)
├── .gitattributes         # Normalización estricta de saltos de línea LF para scripts y plantillas Linux
├── .gitignore             # Bloqueo de claves privadas, .env y backups
├── LICENSE                # Licencia MIT
└── README.md              # Visión operativa y acceso rápido
```

---

## Documentación Técnica Completa (Docs-as-Code)

Consulta el catálogo maestro en **[Documentación Técnica Completa](docs/00-indice-general.md)**:

* **01. Arquitectura:** [Visión y Modelo de Amenazas](docs/01-arquitectura/01-vision-y-objetivos.md), [Topología OCI y Red](docs/01-arquitectura/02-topologia-oci-y-red.md), [Decisiones Arquitectónicas (ADR)](docs/01-arquitectura/03-decisiones-arquitectonicas.md).
* **02. Núcleo VPN:** [Hardening y OCI](docs/02-nucleo-vpn/01-hardening-sistema-y-oci.md), [WireGuard en Kernel](docs/02-nucleo-vpn/02-wireguard-kernel.md), [Unbound DNS](docs/02-nucleo-vpn/03-resolucion-dns-unbound.md).
* **03. Módulos Opcionales:** [AdGuard Home Nativo](docs/03-modulos-opcionales/01-adguard-home-y-dns-interno.md), [Nginx + Certbot Túnel Inverso](docs/03-modulos-opcionales/02-nginx-tunel-inverso.md), [Fallback TCP 443](docs/03-modulos-opcionales/03-fallback-redes-estrictas.md).
* **04. Casos de Uso:** [Cierre de SSH Público y BD Privadas](docs/04-casos-de-uso/01-acceso-servidores-y-cierre-ssh.md), [Homelab CGNAT y Movilidad](docs/04-casos-de-uso/02-homelab-cgnat-y-movilidad.md).
* **05. Plan y Operación:** [Especificación de Scripts y `.env`](docs/05-plan-implementacion-y-operacion/01-especificacion-scripts-y-variables.md), [Guía Oracle Cloud VCN](docs/05-plan-implementacion-y-operacion/02-guia-oracle-cloud-vcn.md), [Hoja de Ruta y Auditoría](docs/05-plan-implementacion-y-operacion/03-hoja-de-ruta-y-auditoria.md), [Bitácora Paso a Paso en OCI](docs/05-plan-implementacion-y-operacion/04-guia-despliegue-paso-a-paso.md).

---

## Seguridad de Secretos y Licencia

* **Manejo de credenciales:** Nunca versionar archivos `.env`, claves privadas (`*.key`), claves precompartidas (`*.psk`) ni archivos `wg0.conf` reales. Toda provisión de clientes debe eliminar la clave privada del cliente en el servidor inmediatamente después de generar el código QR.
* **Licencia:** Distribuido bajo licencia **MIT** — ver [LICENSE](LICENSE). Proyecto técnico mantenido por Jorge Doicela (`DoicelaDev`).
