# /etc/systemd/system/AdGuardHome.service
[Unit]
Description=AdGuard Home: Network-level blocker (VPN WireGuard)
After=network-online.target unbound.service wg-quick@__WG_INTERFACE__.service
Wants=network-online.target unbound.service wg-quick@__WG_INTERFACE__.service

[Service]
Type=simple
User=adguard
Group=adguard
WorkingDirectory=/opt/AdGuardHome
ExecStart=/opt/AdGuardHome/AdGuardHome -s run --no-check-update -c /opt/AdGuardHome/AdGuardHome.yaml -w /opt/AdGuardHome
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/opt/AdGuardHome
PrivateTmp=true
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
