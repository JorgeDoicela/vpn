# Topología de Red y Distribución de Recursos en Oracle Cloud (OCI)

[Volver al Índice General](../00-indice-general.md)

---

## 1. Inventario de Infraestructura Always Free (Cuenta PAYG en OCI)

En una cuenta Pay As You Go (PAYG) de Oracle Cloud Infrastructure, los recursos dentro de los límites *Always Free* mantienen costo cero sin sufrir reclamación automática por inactividad en instancias ARM, siempre que no se superen los topes de OCPU, RAM y los 200 GB totales de almacenamiento en bloque en la región principal.

| Instancia | Shape OCI | Arquitectura | Cómputo | RAM | Disco (Boot Volume) | Red externa / VCN | Rol asignado |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Nodo Producción** | `VM.Standard.A1.Flex` | ARM64 (Ampere Altra) | 4 OCPUs | 24 GB | 100 GB (ej. 50 + 50 GB) | Hasta 4 Gbps | Aplicaciones, APIs, bases de datos y cargas pesadas. Puerto 22 cerrado a Internet. |
| **Micro #1 (Gateway VPN)** | `VM.Standard.E2.1.Micro` | AMD64 (`x86_64`) | 1/8 OCPU | 1 GB | 50 GB (~47 GB útiles) | 50 Mbps ext. / 480 Mbps VCN | **Foco de este repositorio:** WireGuard + `nftables` + Unbound + módulos opcionales (AdGuard, Nginx + Certbot, fallback TCP 443). |
| **Micro #2 (Ops y Backups)** | `VM.Standard.E2.1.Micro` | AMD64 (`x86_64`) | 1/8 OCPU | 1 GB | 50 GB (~47 GB útiles) | 50 Mbps ext. / 480 Mbps VCN | Observabilidad externa (Uptime Kuma / Beszel) y repositorio de backups cifrados (Restic / Borg) vía red privada VCN. |

> [!NOTE]
> Oracle incluye 10 TB mensuales de transferencia de salida (*egress*) sin costo. El techo de 50 Mbps (~6.25 MB/s) de la instancia `E2.1.Micro` es suficiente para SSH, administración, desarrollo, navegación web, videollamadas y acceso a bases de datos. El tráfico interno entre instancias dentro de la misma VCN alcanza hasta 480 Mbps sin consumir cuota de egress.

---

## 2. Diagrama de Topología Completa

```mermaid
flowchart LR
    subgraph Clientes["Dispositivos Cliente y Homelab"]
        Laptop["Laptop (10.8.0.2/32)"]
        Movil["Movil 4G/5G (10.8.0.3/32)"]
        Homelab["PC / Homelab CGNAT (10.8.0.10/32)"]
    end

    subgraph RedPublica["Red No Confiable (Wi-Fi / ISP / Firewall Local)"]
        UDP["UDP :51820 (WireGuard ChaCha20-Poly1305)"]
        TCP443["TCP :443 (Fallback opcional wstunnel / SSH)"]
    end

    subgraph OCI["Oracle Cloud VCN (Red Privada Interna 480 Mbps)"]
        subgraph Micro1["Micro #1: Gateway VPN (1 GB RAM)"]
            NFT["nftables (/etc/nftables.conf: Filter + NAT + MSS)"]
            WG["Interfaz wg0 (10.8.0.1/24)"]
            DNS["DNS Interno (AdGuard :53 -> Unbound :5335)"]
            Nginx["Nginx + Certbot TLS (Opcional :80/:443)"]
        end

        subgraph ARM["Nodo Produccion ARM (24 GB RAM)"]
            Apps["Backends / Frontends"]
            DB["PostgreSQL / Redis (Solo red privada)"]
            SSHProd["SSH :22 (Solo desde Micro #1 / VPN)"]
        end

        subgraph Micro2["Micro #2: Ops y Backups (1 GB RAM)"]
            Mon["Uptime Kuma / Beszel"]
            Backup["Repo Restic / Borg (45 GB libres)"]
        end
    end

    Internet["Internet Publico"]

    Laptop --> UDP
    Movil --> UDP
    Homelab --> UDP
    Laptop -. "Si UDP esta bloqueado" .-> TCP443

    UDP --> NFT
    TCP443 --> NFT
    NFT --> WG
    NFT -. "HTTPS :443" .-> Nginx
    WG --> DNS
    WG --> NFT
    NFT --> Internet
    WG -- "Acceso privado VCN" --> SSHProd
    WG -- "Acceso privado VCN" --> DB
    Nginx -. "Tunel inverso HTTPS" .-> Homelab
    ARM -- "Backups nocturnos internos" --> Backup
    Mon -- "Healthchecks internos" --> Apps
```

---

## 3. Esquema de Direccionamiento CIDR (Dual-Stack IPv4/IPv6)

Se selecciona la subred `10.8.0.0/24` para IPv4 y el prefijo ULA (Unique Local Address, RFC 4193) `fd42:42:42::/64` para IPv6, evitando colisiones con redes domésticas habituales (`192.168.0.0/24`, `192.168.1.0/24`), redes corporativas (`10.0.0.0/24`) y puentes de Docker (`172.17.0.0/16`).

| Entidad | IPv4 del túnel | IPv6 ULA del túnel | Rango / Uso asignado |
| :--- | :--- | :--- | :--- |
| **Red completa del túnel** | `10.8.0.0/24` | `fd42:42:42::/64` | Espacio privado aislado para hasta 253 peers simultáneos. |
| **Servidor Gateway (`wg0`)** | `10.8.0.1/24` | `fd42:42:42::1/64` | Gateway del túnel y dirección de escucha exclusiva de DNS local. |
| **Dispositivos personales** | `10.8.0.2/32` – `10.8.0.9/32` | `fd42:42:42::2/128` – `fd42:42:42::9/128` | Laptop principal, móvil, tablet y equipos de respaldo. |
| **Equipos Homelab / Casa** | `10.8.0.10/32` – `10.8.0.19/32` | `fd42:42:42::10/128` – `fd42:42:42::19/128` | Servidores locales detrás de CGNAT, nodo Wake-on-LAN, estaciones de desarrollo. |
| **Servidores remotos / otros VPS** | `10.8.0.20/32` – `10.8.0.49/32` | `fd42:42:42::20/128` – `fd42:42:42::49/128` | Nodos en otros proveedores cloud (AWS, Hetzner, DigitalOcean) integrados a la malla. |
| **Peers temporales / invitados** | `10.8.0.50/32` – `10.8.0.99/32` | `fd42:42:42::50/128` – `fd42:42:42::99/128` | Accesos auditables de corta duración revocables individualmente. |

> [!WARNING]
> **Regla de coexistencia con la VCN de Oracle Cloud:** La VCN por defecto de OCI utiliza el rango `10.0.0.0/16` (subredes `10.0.0.0/24`, `10.0.1.0/24`). Mantener el túnel WireGuard en `10.8.0.0/24` garantiza cero solapamiento con las subredes internas de la VCN, permitiendo enrutar directamente desde un cliente VPN hacia la IP privada del nodo ARM (`10.0.0.x`) sin NAT innecesario ni conflictos de rutas.

---

## 4. Presupuesto de Memoria RAM en la Microinstancia (1 GB)

El diseño nativo mantiene holgura superior al 75% de RAM libre incluso con todos los módulos opcionales activos.

| Componente | Modo de ejecución | RAM residente estimada | Obligatorio |
| :--- | :--- | :--- | :--- |
| Sistema base (Ubuntu 24.04 / Debian 12-13 minimal + systemd) | Kernel / Servicios base | ~110 – 135 MB | Sí |
| WireGuard (`wg0`) + `nftables` | Módulos de kernel Linux | < 5 MB | Sí |
| Unbound DNS (`msg-cache 8m`, `rrset-cache 16m`) | Binario nativo en C | ~15 – 25 MB | Sí |
| AdGuard Home | Binario único en Go | ~50 – 70 MB | Opcional |
| Nginx (túnel inverso HTTPS + Certbot timer) | Binario nativo en C | ~10 – 15 MB | Opcional |
| `wstunnel` (fallback TCP 443) | Binario único en Rust | ~10 – 15 MB | Opcional |
| **Total solo Núcleo** | **Nativo** | **~130 – 165 MB** *(medido real en Ubuntu 24.04: `246 MiB`)* | — |
| **Total Stack Completo (todos los módulos)** | **Nativo** | **~200 – 265 MB** *(medido real con 6 servicios activos: `296 MiB`)* | — |
| Margen libre + caché de páginas Linux | RAM física restante | **> 650 MiB disponibles** *(medido real: `655 MiB` de `952 MiB`)* | — |

Adicionalmente se habilita **Zram** (512 MB comprimidos en memoria con algoritmo `zstd` o `lz4`) como colchón frente a picos transitorios (por ejemplo, recarga de listas de bloqueo en AdGuard Home o actualizaciones de paquetes `apt`), evitando paginación sobre el volumen de disco.

---

## Navegación

* Anterior: [01-vision-y-objetivos.md](./01-vision-y-objetivos.md)
* Siguiente: [03-decisiones-arquitectonicas.md](./03-decisiones-arquitectonicas.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
