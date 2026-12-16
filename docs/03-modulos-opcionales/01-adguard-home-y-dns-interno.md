# Módulo Opcional 1: AdGuard Home Nativo y Dominios Internos

[Volver al Índice General](../00-indice-general.md)

Este documento especifica el despliegue nativo de AdGuard Home (binario compilado en Go, sin Docker) encadenado a Unbound para proveer bloqueo global de anuncios/rastreadores y resolución de dominios internos privados a todos los peers de la VPN. Corresponde al script `scripts/modules/04-install-adguard.sh`.

---

## 1. Arquitectura Encadenada (`AdGuard Home -> Unbound`)

En lugar de reemplazar Unbound por un DNS público comercial (Cloudflare/Google), ambos servicios se encadenan localmente dentro del mismo host:

```mermaid
flowchart LR
    Peer["Peer WireGuard (Laptop / Movil 4G/5G)"]
    AGH["AdGuard Home (10.8.0.1:53)"]
    Local["Reglas DNS Internas (db.prod.internal, panel.internal)"]
    Block["Listas de Bloqueo (Anuncios / Trackers)"]
    Unbound["Unbound Recursivo (127.0.0.1:5335)"]
    Root["Servidores Raiz IANA (DNSSEC)"]

    Peer -- "Consulta DNS por wg0" --> AGH
    AGH --> Local
    AGH --> Block
    AGH -- "Dominio legitimo externo" --> Unbound
    Unbound -- "Resolucion recursiva directa" --> Root
```

### Ventajas técnicas de este encadenamiento

* **Bloqueo global en cualquier red:** Elimina publicidad, telemetría y dominios maliciosos en laptops y teléfonos móviles (incluso bajo datos móviles 4G/5G).
* **Dominios privados internos:** Permite asignar nombres legibles (`db.prod.internal`, `panel.internal`, `casa.internal`, `uptime.internal`) que resuelven exclusivamente dentro de la VPN hacia IPs privadas (`10.0.0.x` en la VCN o `10.8.0.x` en el túnel).
* **Privacidad recursiva intacta:** Las consultas que superan el filtro de AdGuard se resuelven mediante Unbound contra los servidores raíz, sin terceros intermediarios.
* **Cero exposición pública:** Tanto el servicio DNS (`10.8.0.1:53`) como el panel web administrativo (`10.8.0.1:3000`) escuchan exclusivamente en la interfaz `wg0`.

---

## 2. Reconfiguración de Unbound al Activar AdGuard Home

Cuando se ejecuta `04-install-adguard.sh`, el script debe migrar Unbound del puerto `53` al puerto `5335` en loopback:

```yaml
# /etc/unbound/unbound.conf.d/wireguard.conf (modo encadenado con AdGuard Home)
server:
    interface: 127.0.0.1
    port: 5335
    do-ip4: yes
    do-ip6: yes
    do-udp: yes
    do-tcp: yes

    access-control: 127.0.0.0/8 allow
    access-control: 0.0.0.0/0 refuse
    access-control: ::/0 refuse

    root-hints: "/usr/share/dns/root.hints"
    qname-minimisation: yes
    hide-identity: yes
    hide-version: yes
    harden-glue: yes
    harden-dnssec-stripped: yes
    harden-below-nxdomain: yes
    use-caps-for-id: no
    prefetch: yes

    private-address: 10.0.0.0/8
    private-address: 172.16.0.0/12
    private-address: 192.168.0.0/16
    private-address: 169.254.0.0/16
    private-address: fd00::/8
    private-address: fe80::/10

    num-threads: 1
    msg-cache-size: 8m
    rrset-cache-size: 16m
    so-rcvbuf: 1m
```

---

## 3. Especificación de Instalación Nativa de AdGuard Home

* **Ubicación de binario y datos:** `/opt/AdGuardHome/`
* **Usuario de sistema dedicado y hardening `systemd`:** `adguard` (sin shell de login), con `AmbientCapabilities=CAP_NET_BIND_SERVICE`, `CapabilityBoundingSet=CAP_NET_BIND_SERVICE`, `NoNewPrivileges=true`, `ProtectSystem=strict`, `ReadWritePaths=/opt/AdGuardHome` y `PrivateTmp=true` en la unidad `AdGuardHome.service`.
* **Dependencia `systemd`:** `After=wg-quick@wg0.service unbound.service` y `Wants=wg-quick@wg0.service unbound.service`.

### Parámetros obligatorios en `/opt/AdGuardHome/AdGuardHome.yaml`

| Sección | Parámetro | Valor objetivo | Motivo |
| :--- | :--- | :--- | :--- |
| `http` | `address` | `10.8.0.1:3000` | Panel web accesible solo desde dentro de la VPN (nunca `0.0.0.0`). |
| `dns` | `bind_hosts` | `["10.8.0.1"]` (y `"fd42:42:42::1"` en Dual-Stack) | Impide exposición en la IP pública del VPS. |
| `dns` | `port` | `53` | Puerto estándar DNS para los peers (sin cambios en `laptop.conf`). |
| `dns` | `upstream_dns` | `["127.0.0.1:5335"]` | Redirige toda resolución externa a Unbound local. |
| `dns` | `bootstrap_dns` | `["127.0.0.1:5335"]` | Evita consultas de arranque hacia terceros. |
| `dns` | `enable_dnssec` | `false` (delegado a Unbound) | Evita doble validación redundante; Unbound ya valida DNSSEC. |
| `dns` | `ratelimit` | `30` | Previene saturación de CPU en la microinstancia ante clientes mal configurados. |

### Regla modular en `nftables` para el panel web

Archivo *drop-in* objetivo: `/etc/nftables.d/input-20-adguard.nft` (incluido automáticamente desde `/etc/nftables.conf`):

```nft
# Permitir acceso al panel administrativo de AdGuard Home únicamente desde wg0
iifname $WG_IF ip daddr $WG_SRV_V4 tcp dport 3000 accept
```

Validación y recarga atómica:

```bash
sudo nft -c -f /etc/nftables.conf && sudo nft -f /etc/nftables.conf
```

---

## 4. Ejemplo de Reescrituras DNS Internas

Dentro del panel de AdGuard Home (`Filtros -> Reescrituras de DNS`) o directamente en `AdGuardHome.yaml`:

| Dominio interno | Dirección destino | Recurso al que apunta |
| :--- | :--- | :--- |
| `vpn.internal` | `10.8.0.1` | Panel de AdGuard Home / Micro #1. |
| `db.prod.internal` | `10.0.0.10` | Base de datos privada en el nodo ARM 24 GB (IP VCN). |
| `uptime.internal` | `10.0.0.12` | Instancia de Uptime Kuma / Beszel en Micro #2 (IP VCN). |
| `casa.internal` | `10.8.0.10` | Equipo o servidor doméstico conectado vía WireGuard (CGNAT). |

> [!NOTE]
> Se recomienda utilizar el TLD reservado `.internal` (estandarizado por ICANN en 2024 para redes privadas) o `.home.arpa` (RFC 8375) en lugar de `.local` (reservado para mDNS/Bonjour) para evitar conflictos de resolución en macOS, iOS y Linux con Avahi.

---

## Navegación

* Anterior: [03-resolucion-dns-unbound.md](../02-nucleo-vpn/03-resolucion-dns-unbound.md)
* Siguiente: [02-nginx-tunel-inverso.md](./02-nginx-tunel-inverso.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
