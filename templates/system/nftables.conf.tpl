#!/usr/sbin/nft -f
# /etc/nftables.conf — Firewall, NAT y ajuste MSS unificados para Gateway VPN WireGuard
# Validacion previa obligatoria: nft -c -f /etc/nftables.conf

flush ruleset

define WAN_IF = "__WAN_INTERFACE__"
define WG_IF = "__WG_INTERFACE__"
define WG_PORT = __WG_PORT__
define SSH_PORT = __SSH_PORT__
define WG_NET_V4 = __WG_IPV4_CIDR__
define WG_SRV_V4 = __WG_SERVER_IPV4__
__NFT_V6_DEFINES__

table inet filter {
    chain input {
        type filter hook input priority 0; policy drop;

        # Trafico local y conexiones ya establecidas
        iif "lo" accept
        ct state established,related accept
        ct state invalid drop

        # ICMP esencial (PMTU discovery y NDP IPv6)
        ip protocol icmp icmp type { echo-request, destination-unreachable, time-exceeded, parameter-problem } accept
        ip6 nexthdr icmpv6 icmpv6 type { echo-request, destination-unreachable, packet-too-big, time-exceeded, parameter-problem, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept

        # Acceso administrativo SSH y puerto UDP del tunel WireGuard
        tcp dport $SSH_PORT accept
        udp dport $WG_PORT accept

        # Acceso al resolver DNS local exclusivamente desde peers de wg0
        iifname $WG_IF ip daddr $WG_SRV_V4 udp dport 53 accept
        iifname $WG_IF ip daddr $WG_SRV_V4 tcp dport 53 accept
__NFT_DNS_V6_RULES__

        # Reglas adicionales de modulos opcionales (AdGuard :3000, Nginx :80/:443, SSH-443)
        include "/etc/nftables.d/input-*.nft"
    }

    chain forward {
        type filter hook forward priority 0; policy drop;

        ct state established,related accept
        ct state invalid drop

        # Ajuste automatico de MSS para prevenir Path MTU Blackholes
        iifname $WG_IF tcp flags syn tcp option maxseg size set rt mtu
        oifname $WG_IF tcp flags syn tcp option maxseg size set rt mtu

        # Reenvio IPv4 desde wg0 hacia la interfaz publica y la VCN de OCI
        iifname $WG_IF oifname $WAN_IF ip saddr $WG_NET_V4 accept
__NFT_FWD_V6_RULE__
__NFT_P2P_RULES__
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
__NFT_NAT_V6_TABLE__
