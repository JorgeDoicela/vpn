#!/usr/bin/env bash
# Descripcion: Instala Nginx + Certbot (--webroot) como tunel inverso HTTPS hacia un peer WireGuard.
# Uso: sudo ./scripts/modules/05-install-nginx-tunnel.sh
# Requiere: Nucleo VPN activo, puertos 80/443 abiertos en firewall del proveedor y registro DNS A apuntando al servidor.

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

validate_tunnel_vars() {
    if [[ -z "${NGINX_TUNNEL_DOMAIN:-}" || "${NGINX_TUNNEL_DOMAIN}" == *"tudominio.com"* ]]; then
        die "Define un dominio real en NGINX_TUNNEL_DOMAIN dentro de .env (ej. preview.ejemplo.com)."
    fi
    if [[ -z "${CERTBOT_EMAIL:-}" || "${CERTBOT_EMAIL}" == *"tudominio.com"* ]]; then
        die "Define un correo valido en CERTBOT_EMAIL dentro de .env para Let's Encrypt."
    fi
    if [[ -z "${NGINX_TUNNEL_UPSTREAM:-}" ]]; then
        die "Define NGINX_TUNNEL_UPSTREAM en .env (ej. 10.8.0.2:3000)."
    fi
}

verify_dns_points_here() {
    local domain="$1"
    local my_ip resolved_ip
    my_ip="$(curl -4fsS --max-time 5 https://api.ipify.org 2>/dev/null | tr -d '[:space:]' || true)"
    resolved_ip="$(dig +short A "${domain}" @1.1.1.1 | tail -n 1 | tr -d '[:space:]' || true)"

    if [[ -z "${resolved_ip}" ]]; then
        die "El dominio '${domain}' no resuelve a ninguna IPv4 (registro A faltante)."
    fi
    if [[ -n "${my_ip}" && "${resolved_ip}" != "${my_ip}" ]]; then
        die "El dominio '${domain}' resuelve a '${resolved_ip}', pero la IPv4 publica de este servidor es '${my_ip}'. Verifica el registro A (y en Cloudflare usa DNS only)."
    fi
    log "Resolucion DNS verificada: ${domain} -> ${resolved_ip}"
}

configure_nftables_nginx() {
    local dropin="/etc/nftables.d/input-30-nginx.nft"
    local tmp_nft
    tmp_nft="$(mktemp)"
    trap 'rm -f "${tmp_nft:-}"; trap - RETURN' RETURN

    cat > "${tmp_nft}" <<EOF
# Trafico HTTP (ACME webroot) y HTTPS para Nginx
tcp dport { 80, 443 } accept
EOF

    local backup_path=""
    backup_path="$(backup_file "${dropin}" || true)"
    install -m 0640 -o root -g root "${tmp_nft}" "${dropin}"

    if ! nft -c -f /etc/nftables.conf; then
        if [[ -n "${backup_path}" && -f "${backup_path}" ]]; then
            cp -a "${backup_path}" "${dropin}"
        else
            rm -f "${dropin}"
        fi
        die "nft -c -f fallo al aplicar ${dropin}."
    fi

    nft -f /etc/nftables.conf
    log "Regla modular nftables aplicada: puertos 80/tcp y 443/tcp abiertos para Nginx."
}

issue_cert_if_needed() {
    local domain="$1"
    local cert_path="/etc/letsencrypt/live/${domain}/fullchain.pem"
    install -d -m 0755 -o root -g root /var/www/certbot

    if [[ -f "${cert_path}" ]]; then
        log "Certificado TLS existente detectado en ${cert_path}; se omite emision inicial."
        return 0
    fi

    local site_avail="/etc/nginx/sites-available/tunnel-dev.conf"
    local site_en="/etc/nginx/sites-enabled/tunnel-dev.conf"

    log "Creando bloque HTTP temporal para desafio ACME --webroot en ${domain}..."
    cat > "${site_avail}" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${domain};

    location ^~ /.well-known/acme-challenge/ {
        root /var/www/certbot;
        default_type "text/plain";
        try_files \$uri =404;
    }

    location / {
        return 404;
    }
}
EOF
    ln -sfn "${site_avail}" "${site_en}"
    nginx -t || die "nginx -t fallo en bloque HTTP temporal."
    systemctl enable --now nginx.service
    systemctl reload nginx.service

    log "Solicitando certificado Let's Encrypt via Certbot --webroot..."
    certbot certonly --webroot \
        -w /var/www/certbot \
        -d "${domain}" \
        --email "${CERTBOT_EMAIL}" \
        --agree-tos \
        --non-interactive \
        --deploy-hook "systemctl reload nginx"
}

deploy_https_site() {
    local site_avail="/etc/nginx/sites-available/tunnel-dev.conf"
    local site_en="/etc/nginx/sites-enabled/tunnel-dev.conf"

    local tmp_conf
    tmp_conf="$(mktemp)"
    trap 'rm -f "${tmp_conf:-}"; trap - RETURN' RETURN

    cp "${PROJECT_ROOT}/templates/nginx/nginx-tunnel.conf.tpl" "${tmp_conf}"
    replace_token_in_file "${tmp_conf}" "__NGINX_TUNNEL_DOMAIN__" "${NGINX_TUNNEL_DOMAIN}"
    replace_token_in_file "${tmp_conf}" "__NGINX_TUNNEL_UPSTREAM__" "${NGINX_TUNNEL_UPSTREAM}"

    backup_file "${site_avail}" >/dev/null || true
    install -m 0644 -o root -g root "${tmp_conf}" "${site_avail}"
    ln -sfn "${site_avail}" "${site_en}"

    nginx -t || die "nginx -t fallo con la plantilla HTTPS ${site_avail}."
    systemctl enable --now nginx.service
    systemctl reload nginx.service

    if systemctl list-timers --all 2>/dev/null | grep -q "certbot"; then
        log "Renovacion automatica confirmada via certbot.timer."
    fi
}

main() {
    require_root
    detect_os
    load_env
    validate_tunnel_vars

    apt_install_if_missing nginx certbot dnsutils curl
    verify_dns_points_here "${NGINX_TUNNEL_DOMAIN}"
    configure_nftables_nginx
    issue_cert_if_needed "${NGINX_TUNNEL_DOMAIN}"
    deploy_https_site

    log "Modulo 05 completado: https://${NGINX_TUNNEL_DOMAIN} -> http://${NGINX_TUNNEL_UPSTREAM} (via ${WG_INTERFACE})."
}

main "$@"
