# /etc/systemd/system/wstunnel-server.service
[Unit]
Description=wstunnel server for WireGuard TCP 443 fallback
After=network-online.target wg-quick@__WG_INTERFACE__.service
Wants=network-online.target

[Service]
Type=simple
User=wstunnel
Group=wstunnel
ExecStart=/usr/local/bin/wstunnel server --restrict-to 127.0.0.1:__WG_PORT__ --restrict-to 127.0.0.1:__SSH_PORT__ --restrict-http-upgrade-path-prefix __WSTUNNEL_PATH_PREFIX__ ws://127.0.0.1:__WSTUNNEL_LOCAL_PORT__
NoNewPrivileges=true
ProtectSystem=strict
PrivateTmp=true
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
