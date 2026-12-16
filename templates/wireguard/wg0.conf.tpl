# /etc/wireguard/__WG_INTERFACE__.conf — Permisos obligatorios: 0600 (root:root)
# NAT (masquerade) y TCP MSS clamping gestionados declarativamente en /etc/nftables.conf

[Interface]
Address = __WG_SERVER_ADDRESS__
ListenPort = __WG_PORT__
PrivateKey = __WG_SERVER_PRIVATE_KEY__
MTU = __WG_MTU__
SaveConfig = false
