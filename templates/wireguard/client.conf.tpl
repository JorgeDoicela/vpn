[Interface]
PrivateKey = __CLIENT_PRIVATE_KEY__
Address = __CLIENT_ADDRESS__
DNS = __CLIENT_DNS__
MTU = __WG_MTU__

[Peer]
PublicKey = __SERVER_PUBLIC_KEY__
PresharedKey = __CLIENT_PSK__
Endpoint = __WG_ENDPOINT__:__WG_PORT__
AllowedIPs = __CLIENT_ALLOWED_IPS__
PersistentKeepalive = 25
