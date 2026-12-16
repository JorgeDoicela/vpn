# /etc/unbound/unbound.conf.d/wireguard.conf
# Resolver DNS privado para WireGuard (modo: __UNBOUND_MODE__)
server:
    interface: 127.0.0.1
    interface: __WG_SERVER_IPV4__
__UNBOUND_IPV6_INTERFACE__
    port: 53

    # Evitar fallo de arranque si unbound inicia antes de que wg0 levante su IP
    ip-freebind: yes

    do-ip4: yes
    do-ip6: __UNBOUND_DO_IP6__
    do-udp: yes
    do-tcp: yes

    # Control de acceso estricto: rechazar consultas externas al host y al tunel
    access-control: 127.0.0.0/8 allow
    access-control: ::1/128 allow
    access-control: __WG_IPV4_CIDR__ allow
__UNBOUND_IPV6_ACCESS__
    access-control: 0.0.0.0/0 refuse
    access-control: ::/0 refuse

    # Privacidad, minimizacion de consultas y endurecimiento DNSSEC
    root-hints: "/usr/share/dns/root.hints"
    qname-minimisation: yes
    hide-identity: yes
    hide-version: yes
    harden-glue: yes
    harden-dnssec-stripped: yes
    harden-below-nxdomain: yes
    use-caps-for-id: no
    prefetch: yes
__UNBOUND_DOT_TLS_BUNDLE__

    # Defensa contra DNS Rebinding
    private-address: 10.0.0.0/8
    private-address: 172.16.0.0/12
    private-address: 192.168.0.0/16
    private-address: 169.254.0.0/16
    private-address: fd00::/8
    private-address: fe80::/10

    # Presupuesto acotado de memoria para instancias de 1 GB RAM
    num-threads: 1
    msg-cache-size: 8m
    rrset-cache-size: 16m
    so-rcvbuf: 1m
__UNBOUND_DOT_FORWARD_ZONE__
