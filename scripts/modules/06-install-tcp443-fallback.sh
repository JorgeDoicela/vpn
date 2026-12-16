#!/usr/bin/env bash
# Descripcion: Instala contingencia sobre TCP 443: wstunnel (--wstunnel), multiplexor HTTPS+SSH (--nginx-stream) o sshd directo (--ssh-443).
# Uso: sudo ./scripts/modules/06-install-tcp443-fallback.sh [--wstunnel|--nginx-stream|--ssh-443]
# Requiere: Nucleo VPN activo y privilegios root.

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

FALLBACK_MODE="wstunnel"
WS_TMP_DIR=""

cleanup_tmp() {
    if [[ -n "${WS_TMP_DIR:-}" && -d "${WS_TMP_DIR}" ]]; then
        rm -rf "${WS_TMP_DIR}"
    fi
}
trap cleanup_tmp EXIT

usage() {
    cat <<EOF
Uso: sudo $0 [--wstunnel|--nginx-stream|--ssh-443]

Opciones:
  --wstunnel      Instala wstunnel server en loopback detras de Nginx TLS 443 (WireGuard + SSH portable).
  --nginx-stream  Multiplexa HTTPS (127.0.0.1:8443) y SSH (127.0.0.1:22) en el mismo puerto 443/tcp
                  mediante ngx_stream_ssl_preread (0 descargas y 0 alertas AV en clientes Windows).
  --ssh-443       Habilita sshd directo en puerto 443/tcp (solo si Nginx NO ocupa el puerto 443).
  -h, --help      Muestra esta ayuda.
EOF
}

detect_ws_arch() {
    case "$(uname -m)" in
        x86_64|amd64) printf 'amd64\n' ;;
        aarch64|arm64) printf 'arm64\n' ;;
        *) die "Arquitectura no soportada para wstunnel: $(uname -m)" ;;
    esac
}

install_wstunnel_binary() {
    local bin_path="/usr/local/bin/wstunnel"
    if [[ -x "${bin_path}" ]]; then
        log "Binario wstunnel ya instalado en ${bin_path}."
        return 0
    fi

    local arch api_url dl_url
    arch="$(detect_ws_arch)"
    api_url="https://api.github.com/repos/erebe/wstunnel/releases/latest"

    log "Consultando ultima version oficial de wstunnel (${arch})..."
    dl_url="$(curl -fsSL "${api_url}" | grep -Eo "https://[^\"]+linux_${arch}\.tar\.gz" | head -n 1 || true)"
    if [[ -z "${dl_url}" ]]; then
        die "No se pudo obtener la URL de descarga de wstunnel para linux_${arch}."
    fi

    WS_TMP_DIR="$(mktemp -d)"
    log "Descargando ${dl_url}..."
    curl -fsSL "${dl_url}" -o "${WS_TMP_DIR}/wstunnel.tar.gz"
    tar -xzf "${WS_TMP_DIR}/wstunnel.tar.gz" -C "${WS_TMP_DIR}"

    install -m 0755 -o root -g root "${WS_TMP_DIR}/wstunnel" "${bin_path}"
    log "wstunnel instalado en ${bin_path}."
}

configure_wstunnel_service() {
    local path_prefix="$1"

    if ! id -u wstunnel >/dev/null 2>&1; then
        log "Creando usuario de sistema sin privilegios 'wstunnel'..."
        useradd --system --no-create-home --shell /usr/sbin/nologin wstunnel
    fi

    local svc_path="/etc/systemd/system/wstunnel-server.service"
    local tmp_svc
    tmp_svc="$(mktemp)"
    trap 'rm -f "${tmp_svc:-}"; trap - RETURN' RETURN

    cp "${PROJECT_ROOT}/templates/fallback/wstunnel-server.service.tpl" "${tmp_svc}"
    replace_token_in_file "${tmp_svc}" "__WG_INTERFACE__" "${WG_INTERFACE}"
    replace_token_in_file "${tmp_svc}" "__WG_PORT__" "${WG_PORT}"
    replace_token_in_file "${tmp_svc}" "__SSH_PORT__" "${SSH_PORT}"
    replace_token_in_file "${tmp_svc}" "__WSTUNNEL_PATH_PREFIX__" "${path_prefix}"
    replace_token_in_file "${tmp_svc}" "__WSTUNNEL_LOCAL_PORT__" "${WSTUNNEL_LOCAL_PORT}"

    backup_file "${svc_path}" >/dev/null || true
    install -m 0644 -o root -g root "${tmp_svc}" "${svc_path}"

    systemctl daemon-reload
    systemctl enable --now wstunnel-server.service
    systemctl restart wstunnel-server.service
    log "wstunnel-server.service activo en 127.0.0.1:${WSTUNNEL_LOCAL_PORT} -> 127.0.0.1:${WG_PORT} (WG) y 127.0.0.1:${SSH_PORT} (SSH)."
}

configure_nginx_for_wstunnel() {
    local domain="$1"
    local path_prefix="$2"

    if [[ -z "${domain}" || "${domain}" == *"tudominio.com"* ]]; then
        die "Define un dominio real en WSTUNNEL_DOMAIN dentro de .env (ej. vpn.ejemplo.com)."
    fi
    if [[ -z "${CERTBOT_EMAIL:-}" || "${CERTBOT_EMAIL}" == *"tudominio.com"* ]]; then
        die "Define un correo valido en CERTBOT_EMAIL dentro de .env para Let's Encrypt."
    fi

    apt_install_if_missing nginx certbot dnsutils

    # Asegurar puertos 80 y 443 abiertos en nftables
    local dropin="/etc/nftables.d/input-30-nginx.nft"
    if [[ ! -f "${dropin}" ]]; then
        printf '# Trafico HTTP (ACME webroot) y HTTPS para Nginx\ntcp dport { 80, 443 } accept\n' > "${dropin}"
        chmod 0640 "${dropin}"
        nft -c -f /etc/nftables.conf || die "nft -c -f fallo al aplicar ${dropin}."
        nft -f /etc/nftables.conf
    fi

    install -d -m 0755 -o root -g root /var/www/certbot
    local site_avail="/etc/nginx/sites-available/wstunnel.conf"
    local site_en="/etc/nginx/sites-enabled/wstunnel.conf"
    local cert_path="/etc/letsencrypt/live/${domain}/fullchain.pem"

    if [[ ! -f "${cert_path}" ]]; then
        log "Emitiendo certificado TLS para ${domain} via Certbot --webroot..."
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
        nginx -t || die "nginx -t fallo en bloque HTTP temporal para wstunnel."
        systemctl enable --now nginx.service
        systemctl reload nginx.service

        certbot certonly --webroot \
            -w /var/www/certbot \
            -d "${domain}" \
            --email "${CERTBOT_EMAIL}" \
            --agree-tos \
            --non-interactive \
            --deploy-hook "systemctl reload nginx"
    fi

    local tmp_conf
    tmp_conf="$(mktemp)"
    trap 'rm -f "${tmp_conf:-}"; trap - RETURN' RETURN

    cp "${PROJECT_ROOT}/templates/nginx/nginx-wstunnel.conf.tpl" "${tmp_conf}"
    replace_token_in_file "${tmp_conf}" "__WSTUNNEL_DOMAIN__" "${domain}"
    replace_token_in_file "${tmp_conf}" "__WSTUNNEL_PATH_PREFIX__" "${path_prefix}"
    replace_token_in_file "${tmp_conf}" "__WSTUNNEL_LOCAL_PORT__" "${WSTUNNEL_LOCAL_PORT}"

    backup_file "${site_avail}" >/dev/null || true
    install -m 0644 -o root -g root "${tmp_conf}" "${site_avail}"
    ln -sfn "${site_avail}" "${site_en}"

    nginx -t || die "nginx -t fallo con ${site_avail}."
    systemctl enable --now nginx.service
    systemctl reload nginx.service
    log "Nginx configurado en https://${domain}/${path_prefix}/ -> 127.0.0.1:${WSTUNNEL_LOCAL_PORT}."
}

configure_ssh_443() {
    if systemctl is-active --quiet nginx.service 2>/dev/null; then
        die "nginx.service esta activo ocupando 443/tcp. Usa --wstunnel detras de Nginx o detiene Nginx antes de usar --ssh-443."
    fi

    local ssh_conf="/etc/ssh/sshd_config.d/99-port443.conf"
    backup_file "${ssh_conf}" >/dev/null || true
    cat > "${ssh_conf}" <<EOF
# Respaldo SSH en puerto 443/tcp para redes que bloquean puerto 22
Port ${SSH_PORT}
Port 443
PasswordAuthentication no
PermitRootLogin no
KbdInteractiveAuthentication no
EOF
    chmod 0644 "${ssh_conf}"

    sshd -t || die "sshd -t fallo al validar ${ssh_conf}."

    local dropin="/etc/nftables.d/input-40-ssh443.nft"
    printf '# Acceso SSH de contingencia en puerto 443/tcp\ntcp dport 443 accept\n' > "${dropin}"
    chmod 0640 "${dropin}"
    nft -c -f /etc/nftables.conf || die "nft -c -f fallo al aplicar ${dropin}."
    nft -f /etc/nftables.conf

    if systemctl list-unit-files ssh.service >/dev/null 2>&1; then
        systemctl reload ssh.service
    else
        systemctl reload sshd.service
    fi
    log "Modo emergencia --ssh-443 activo. Conecta con: ssh -p 443 usuario@<IP_O_DOMINIO>"
}

configure_nginx_stream() {
    if ! command -v nginx >/dev/null 2>&1; then
        die "Nginx no esta instalado. Ejecuta primero 05-install-nginx-tunnel.sh o 06-install-tcp443-fallback.sh --wstunnel."
    fi

    apt_install_if_missing libnginx-mod-stream

    local nginx_main="/etc/nginx/nginx.conf"
    local nginx_bak=""
    nginx_bak="$(backup_file "${nginx_main}" || true)"

    local site
    for site in /etc/nginx/sites-available/tunnel-dev.conf /etc/nginx/sites-available/wstunnel.conf; do
        if [[ -f "${site}" ]]; then
            backup_file "${site}" >/dev/null || true
            sed -i 's/listen 443 ssl http2;/listen 127.0.0.1:8443 ssl http2;/g' "${site}"
            sed -i '/listen \[::\]:443 ssl http2;/d' "${site}"
        fi
    done

    if ! grep -q "ssl_preread on;" "${nginx_main}"; then
        cat >> "${nginx_main}" <<EOF

# Multiplexor capa 4: TLS -> 127.0.0.1:8443 (HTTPS) | no-TLS -> 127.0.0.1:${SSH_PORT} (SSH)
stream {
    map \$ssl_preread_protocol \$upstream_443 {
        ""        127.0.0.1:${SSH_PORT};
        default   127.0.0.1:8443;
    }

    server {
        listen 443;
        listen [::]:443;
        ssl_preread on;
        proxy_pass \$upstream_443;
    }
}
EOF
    else
        log "Bloque stream (ssl_preread) ya presente en ${nginx_main}; se conserva."
    fi

    if ! nginx -t; then
        if [[ -n "${nginx_bak}" && -f "${nginx_bak}" ]]; then
            cp -a "${nginx_bak}" "${nginx_main}"
            warn "Restaurado ${nginx_main} desde ${nginx_bak}."
        fi
        die "nginx -t fallo al configurar ngx_stream_ssl_preread."
    fi

    systemctl enable --now nginx.service
    systemctl reload nginx.service

    printf '\n==============================================================================\n'
    printf 'MULTIPLEXACION HTTPS + SSH EN 443/tcp ACTIVA (0 descargas en el cliente):\n'
    printf '  ssh -p 443 -i <ruta_clave> <usuario>@%s\n' "${WSTUNNEL_DOMAIN:-<IP_O_DOMINIO>}"
    printf '==============================================================================\n\n'
}

main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --wstunnel) FALLBACK_MODE="wstunnel"; shift ;;
            --nginx-stream) FALLBACK_MODE="nginx-stream"; shift ;;
            --ssh-443) FALLBACK_MODE="ssh-443"; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "Opcion desconocida: $1" ;;
        esac
    done

    require_root
    detect_os
    load_env

    if [[ "${FALLBACK_MODE}" == "ssh-443" ]]; then
        configure_ssh_443
        log "Modulo 06 completado (modo --ssh-443)."
        return 0
    fi

    if [[ "${FALLBACK_MODE}" == "nginx-stream" ]]; then
        configure_nginx_stream
        log "Modulo 06 completado (modo --nginx-stream: HTTPS + SSH en 443/tcp)."
        return 0
    fi

    apt_install_if_missing curl tar openssl
    local prefix="${WSTUNNEL_PATH_PREFIX:-}"
    if [[ -z "${prefix}" ]]; then
        prefix="$(openssl rand -hex 16)"
        log "WSTUNNEL_PATH_PREFIX autogenerado (guardalo para tu cliente): ${prefix}"
    fi

    install_wstunnel_binary
    configure_wstunnel_service "${prefix}"
    configure_nginx_for_wstunnel "${WSTUNNEL_DOMAIN}" "${prefix}"

    printf '\n==============================================================================\n'
    printf 'COMANDO CLIENTE 1 — WireGuard sobre TCP 443 (usar con perfil MTU = 1280):\n'
    printf '  wstunnel client -L "udp://127.0.0.1:%s:127.0.0.1:%s?timeout_sec=0" \\\n' "${WG_PORT}" "${WG_PORT}"
    printf '    --http-upgrade-path-prefix %s \\\n' "${prefix}"
    printf '    wss://%s:443\n\n' "${WSTUNNEL_DOMAIN}"
    printf 'COMANDO CLIENTE 2 — SSH directo sin permisos de Admin ni WireGuard:\n'
    printf '  ssh -o "ProxyCommand=wstunnel client --http-upgrade-path-prefix %s -L stdio://127.0.0.1:%s wss://%s:443" usuario@127.0.0.1\n' "${prefix}" "${SSH_PORT}" "${WSTUNNEL_DOMAIN}"
    printf '==============================================================================\n\n'

    log "Modulo 06 completado (modo --wstunnel detras de Nginx)."
}

main "$@"
