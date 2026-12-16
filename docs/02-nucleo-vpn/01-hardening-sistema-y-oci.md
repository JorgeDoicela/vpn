# Endurecimiento del Sistema Operativo, Kernel y Oracle Cloud (OCI)

[Volver al Índice General](../00-indice-general.md)

Este documento especifica los requisitos de preparación del host Linux antes de instalar WireGuard y Unbound. Corresponde al comportamiento objetivo del script `scripts/core/01-system-hardening.sh`.

---

## 1. Tratamiento Seguro de Reglas `iptables` por Defecto en OCI

Las imágenes oficiales de Ubuntu 24.04 LTS y Debian 12/13 en Oracle Cloud Infrastructure incluyen por defecto el paquete `netfilter-persistent` con reglas precargadas en `/etc/iptables/rules.v4` (y `/etc/iptables/rules.v6`). En particular, inyectan una regla final en `INPUT` y `FORWARD`:

```text
-A INPUT -j REJECT --reject-with icmp-host-prohibited
-A FORWARD -j REJECT --reject-with icmp-host-prohibited
```

> [!CAUTION]
> **Riesgo de bloqueo en OCI:** Si se habilita `nftables` sin deshabilitar `netfilter-persistent` ni limpiar `/etc/iptables/rules.v4`, dos gestores de firewall compiten al reiniciar y las reglas `REJECT` heredadas de OCI pueden bloquear el reenvío de paquetes de `wg0` aunque las Security Lists de la VCN estén abiertas. Tampoco se debe aplicar un `flush ruleset` sin haber validado previamente la sintaxis con `nft -c -f` y garantizado la regla de `SSH_PORT`.

### Procedimiento seguro que debe implementar `01-system-hardening.sh`

1. Detectar distribución (Ubuntu 24.04 / Debian 12-13) y si el host corre sobre Oracle Cloud (verificando `/sys/class/dmi/id/chassis_asset_tag` con valor `OracleCloud.com` o la existencia de reglas `icmp-host-prohibited` en `/etc/iptables/rules.v4`).
2. Crear respaldo con marca de tiempo antes de modificar reglas existentes:
   ```bash
   cp /etc/iptables/rules.v4 "/etc/iptables/rules.v4.bak.$(date +%Y%m%d_%H%M%S)"
   ```
3. Deshabilitar `netfilter-persistent` y `ufw` (si estuviera instalado) para ceder el control exclusivo y atómico del firewall al servicio `nftables.service`.
4. Renderizar `/etc/nftables.conf` incluyendo explícitamente `tcp dport <SSH_PORT> accept`, validar sintaxis en seco con `nft -c -f /etc/nftables.conf` y solo si la validación retorna `0`, aplicar con `nft -f /etc/nftables.conf` y habilitar `systemctl enable --now nftables`.

---

## 2. Gestión de Memoria: Zram en Instancias de 1 GB

En instancias con memoria física `<= 2 GB` (como `VM.Standard.E2.1.Micro`), se configura Zram en lugar de un archivo Swap tradicional en el Boot Volume.

### Especificación con `systemd-zram-generator`

Archivo objetivo: `/etc/systemd/zram-generator.conf`

```ini
[zram0]
zram-size = min(ram / 2, 1024)
compression-algorithm = zstd
swap-priority = 100
fs-type = swap
```

| Parámetro | Valor | Justificación |
| :--- | :--- | :--- |
| `zram-size` | `min(ram / 2, 1024)` | Asigna 512 MB en un nodo de 1 GB RAM sin agotar memoria física. |
| `compression-algorithm` | `zstd` | Mejor ratio de compresión en texto/listas DNS con baja penalización de CPU. |
| `swap-priority` | `100` | Prioridad máxima frente a cualquier swap en disco. |

Verificación esperada tras activar:

```bash
zramctl
swapon --show
```

---

## 3. Parámetros de Red del Kernel (`sysctl`)

Archivo objetivo: `/etc/sysctl.d/99-wireguard.conf`

```ini
# Habilitar reenvío de paquetes IPv4 e IPv6 entre wg0 y la interfaz de salida
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1

# Control de congestión BBR para enlaces móviles o con pérdida intermitente
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

# Ampliar buffers UDP para evitar descartes en ráfagas cifradas
net.core.rmem_max = 4194304
net.core.wmem_max = 4194304

# Endurecimiento básico de red
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
```

| Parámetro | Efecto técnico |
| :--- | :--- |
| `net.ipv4.ip_forward = 1` | Obligatorio para enrutar paquetes recibidos en `wg0` hacia la interfaz pública (`eth0`/`ens3`). |
| `net.ipv6.conf.all.forwarding = 1` | Obligatorio para enrutar prefijos IPv6 (`fd42:42:42::/64`) cuando el modo Dual-Stack está activo. |
| `fq` + `bbr` | Reduce *bufferbloat* y mejora el rendimiento TCP dentro y fuera del túnel en redes móviles 4G/5G. |
| `rmem_max` / `wmem_max` (4 MB) | Absorbe micro-ráfagas UDP de WireGuard sin descartes en el socket del kernel. |
| `accept_redirects = 0` | Impide inyección de rutas ICMP maliciosas en la tabla de enrutamiento del host. |

> [!NOTE]
> Si el nodo tiene múltiples interfaces con enrutamiento asimétrico avanzado, `rp_filter = 2` (*loose mode*) debe preferirse sobre `1` (*strict mode*). En un VPS de una sola interfaz física más `wg0`, `rp_filter = 1` funciona correctamente.

---

## 4. Firewall, NAT y MSS Unificados con `nftables` Puro

Toda la política perimetral (`input`, `forward`), el ajuste de MSS (`TCPMSS`) y el NAT (`masquerade`) se declaran en un único archivo atómico: `/etc/nftables.conf`, con soporte para extensiones modulares en `/etc/nftables.d/*.nft` (utilizadas por los módulos opcionales de Fase 3).

### Principios de diseño de `/etc/nftables.conf`

* **Política por defecto restrictiva:** `policy drop` tanto en `input` como en `forward`; `policy accept` en `output`.
* **Coincidencia por nombre de interfaz (`iifname` / `oifname`):** Evita errores en el arranque si `nftables.service` inicia antes de que `wg-quick@wg0.service` cree la interfaz `wg0`.
* **Validación atómica obligatoria:** Todo cambio se verifica primero con `nft -c -f /etc/nftables.conf` antes de aplicarse.

### Especificación base de `/etc/nftables.conf`

Reemplazar `<WAN_IFACE>` por la interfaz detectada mediante `ip -br route show default` (ej. `ens3`, `enp0s3`, `eth0`):

```nft
#!/usr/sbin/nft -f

flush ruleset

define WAN_IF = "<WAN_IFACE>"
define WG_IF = "wg0"
define WG_PORT = 51820
define SSH_PORT = 22
define WG_NET_V4 = 10.8.0.0/24
define WG_SRV_V4 = 10.8.0.1
define WG_NET_V6 = fd42:42:42::/64
define WG_SRV_V6 = fd42:42:42::1

table inet filter {
    chain input {
        type filter hook input priority 0; policy drop;

        # Tráfico local y conexiones ya establecidas
        iif "lo" accept
        ct state established,related accept
        ct state invalid drop

        # ICMP esencial (PMTU discovery y NDP IPv6)
        ip protocol icmp icmp type { echo-request, destination-unreachable, time-exceeded, parameter-problem } accept
        ip6 nexthdr icmpv6 icmpv6 type { echo-request, destination-unreachable, packet-too-big, time-exceeded, parameter-problem, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept

        # Acceso administrativo SSH y puerto UDP de WireGuard
        tcp dport $SSH_PORT accept
        udp dport $WG_PORT accept

        # Acceso al resolver DNS local exclusivamente desde peers de wg0
        iifname $WG_IF ip daddr $WG_SRV_V4 udp dport 53 accept
        iifname $WG_IF ip daddr $WG_SRV_V4 tcp dport 53 accept
        iifname $WG_IF ip6 daddr $WG_SRV_V6 udp dport 53 accept
        iifname $WG_IF ip6 daddr $WG_SRV_V6 tcp dport 53 accept

        # Reglas adicionales de módulos opcionales (AdGuard :3000, Nginx :80/:443, SSH-443)
        include "/etc/nftables.d/input-*.nft"
    }

    chain forward {
        type filter hook forward priority 0; policy drop;

        ct state established,related accept
        ct state invalid drop

        # Ajuste automático de MSS para prevenir Path MTU Blackholes (IPv4 e IPv6)
        iifname $WG_IF tcp flags syn tcp option maxseg size set rt mtu
        oifname $WG_IF tcp flags syn tcp option maxseg size set rt mtu

        # Reenvío IPv4 desde wg0 hacia la interfaz pública y la VCN de OCI
        iifname $WG_IF oifname $WAN_IF ip saddr $WG_NET_V4 accept

        # Reenvío IPv6 (incluido solo cuando WG_IPV6_MODE=dual-stack; omitido en block-leaks)
        # iifname $WG_IF oifname $WAN_IF ip6 saddr $WG_NET_V6 accept

        # Comunicación peer-to-peer dentro del túnel (incluida cuando WG_ALLOW_PEER_TO_PEER=true)
        iifname $WG_IF oifname $WG_IF ip saddr $WG_NET_V4 ip daddr $WG_NET_V4 accept
        # iifname $WG_IF oifname $WG_IF ip6 saddr $WG_NET_V6 ip6 daddr $WG_NET_V6 accept
    }

    chain output {
        type filter hook output priority 0; policy accept;
    }
}

table ip nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        ip saddr $WG_NET_V4 oifname $WAN_IF masquerade
    }
}

# Tabla NAT IPv6 (incluida únicamente cuando WG_IPV6_MODE=dual-stack)
# table ip6 nat {
#     chain postrouting {
#         type nat hook postrouting priority srcnat; policy accept;
#         ip6 saddr $WG_NET_V6 oifname $WAN_IF masquerade
#     }
# }
```

> [!IMPORTANT]
> **Ventaja frente a UFW + `iptables`:** Al gestionar `filter`, `masquerade` y `maxseg size set rt mtu` dentro de `/etc/nftables.conf`, `/etc/wireguard/wg0.conf` no necesita directivas `PostUp` ni `PostDown`. Si los peers necesitan acceder a la red privada de la VCN de OCI (`10.0.0.0/16`) por la misma interfaz `$WAN_IF`, la regla de `forward` y `masquerade` anteriores ya cubren tanto la salida a Internet como el acceso a la VCN.

---

## Navegación

* Anterior: [03-decisiones-arquitectonicas.md](../01-arquitectura/03-decisiones-arquitectonicas.md)
* Siguiente: [02-wireguard-kernel.md](./02-wireguard-kernel.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
