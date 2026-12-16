# /etc/nginx/sites-available/tunnel-dev.conf — Tunel inverso HTTPS hacia peer WireGuard
server {
    listen 80;
    listen [::]:80;
    server_name __NGINX_TUNNEL_DOMAIN__;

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
    server_name __NGINX_TUNNEL_DOMAIN__;

    ssl_certificate     /etc/letsencrypt/live/__NGINX_TUNNEL_DOMAIN__/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/__NGINX_TUNNEL_DOMAIN__/privkey.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    ssl_session_cache   shared:SSL:10m;
    ssl_session_timeout 1d;

    location / {
        proxy_pass http://__NGINX_TUNNEL_UPSTREAM__;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
