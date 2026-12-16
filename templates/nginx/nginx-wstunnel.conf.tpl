# /etc/nginx/sites-available/wstunnel.conf — Contingencia WireGuard sobre WebSocket/TLS 443
server {
    listen 80;
    listen [::]:80;
    server_name __WSTUNNEL_DOMAIN__;

    location ^~ /.well-known/acme-challenge/ {
        root /var/www/certbot;
        default_type "text/plain";
        try_files $uri =404;
    }

    location / {
        return 301 https://$host$request_uri;
    }
}

server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name __WSTUNNEL_DOMAIN__;

    ssl_certificate     /etc/letsencrypt/live/__WSTUNNEL_DOMAIN__/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/__WSTUNNEL_DOMAIN__/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    ssl_session_cache   shared:SSL:10m;
    ssl_session_timeout 1d;

    location ^~ /__WSTUNNEL_PATH_PREFIX__/ {
        proxy_pass http://127.0.0.1:__WSTUNNEL_LOCAL_PORT__;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_buffering off;
    }

    location / {
        return 404;
    }
}
