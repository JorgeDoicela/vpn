#!/usr/bin/env bash
# Descripcion: Libreria compartida para scripts de infraestructura VPN (Ubuntu 24.04 / Debian 12-13)
# Uso: source "${SCRIPT_DIR}/lib/common.sh"

if [[ -n "${VPN_COMMON_LOADED:-}" ]]; then
    return 0
fi
readonly VPN_COMMON_LOADED=1

COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${COMMON_DIR}/../.." && pwd)"
readonly COMMON_DIR
readonly PROJECT_ROOT
readonly LOG_FILE="/var/log/vpn-infra.log"

APT_UPDATED=0

log() {
    local msg
    msg="[$(date '+%Y-%m-%d %H:%M:%S')] [INFO] $*"
    printf '%s\n' "${msg}"
    if [[ -w "$(dirname "${LOG_FILE}")" ]] || [[ -w "${LOG_FILE}" ]]; then
        printf '%s\n' "${msg}" >> "${LOG_FILE}"
    fi
}

warn() {
    local msg
    msg="[$(date '+%Y-%m-%d %H:%M:%S')] [WARN] $*"
    printf '%s\n' "${msg}" >&2
    if [[ -w "$(dirname "${LOG_FILE}")" ]] || [[ -w "${LOG_FILE}" ]]; then
        printf '%s\n' "${msg}" >> "${LOG_FILE}"
    fi
}

die() {
    local msg
    msg="[$(date '+%Y-%m-%d %H:%M:%S')] [ERROR] $*"
    printf '%s\n' "${msg}" >&2
    if [[ -w "$(dirname "${LOG_FILE}")" ]] || [[ -w "${LOG_FILE}" ]]; then
        printf '%s\n' "${msg}" >> "${LOG_FILE}"
    fi
    exit 1
}

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        die "Este script debe ejecutarse como root (usa sudo)."
    fi
}

require_cmd() {
    local cmd="$1"
    command -v "${cmd}" >/dev/null 2>&1 || die "Dependencia requerida no encontrada: ${cmd}"
}

detect_os() {
    if [[ ! -r /etc/os-release ]]; then
        die "No se puede leer /etc/os-release para detectar la distribucion."
    fi

    # shellcheck source=/dev/null
    source /etc/os-release
    OS_ID="${ID:-unknown}"
    OS_VERSION_ID="${VERSION_ID:-unknown}"
    export OS_ID OS_VERSION_ID

    case "${OS_ID}" in
        ubuntu|debian)
            log "Distribucion detectada: ${OS_ID} ${OS_VERSION_ID}"
            ;;
        *)
            warn "Distribucion no probada oficialmente (${OS_ID} ${OS_VERSION_ID}). Se continuara asumiendo compatibilidad Debian/apt."
            ;;
    esac
}

is_oci_host() {
    if [[ -r /sys/class/dmi/id/chassis_asset_tag ]]; then
        if grep -qi "OracleCloud" /sys/class/dmi/id/chassis_asset_tag; then
            return 0
        fi
    fi
    if [[ -r /etc/iptables/rules.v4 ]]; then
        if grep -q "icmp-host-prohibited" /etc/iptables/rules.v4; then
            return 0
        fi
    fi
    return 1
}

backup_file() {
    local target="$1"
    if [[ -f "${target}" ]]; then
        local backup_path
        backup_path="${target}.bak.$(date '+%Y%m%d_%H%M%S')"
        cp -a "${target}" "${backup_path}"
        log "Respaldo creado: ${backup_path}"
        printf '%s\n' "${backup_path}"
    fi
}

apt_install_if_missing() {
    local missing=()
    local pkg
    for pkg in "$@"; do
        if ! dpkg-query -W -f='${Status}' "${pkg}" 2>/dev/null | grep -q "install ok installed"; then
            missing+=("${pkg}")
        fi
    done

    if [[ "${#missing[@]}" -eq 0 ]]; then
        return 0
    fi

    if [[ "${APT_UPDATED}" -eq 0 ]]; then
        log "Actualizando indice de paquetes apt..."
        DEBIAN_FRONTEND=noninteractive apt-get update -qq
        APT_UPDATED=1
    fi

    log "Instalando paquetes: ${missing[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}"
}

validate_port() {
    local name="$1"
    local val="$2"
    if [[ ! "${val}" =~ ^[0-9]+$ ]] || (( val < 1 || val > 65535 )); then
        die "Puerto invalido en ${name}: '${val}' (debe ser 1-65535)."
    fi
}

load_env() {
    local env_file="${PROJECT_ROOT}/.env"
    if [[ ! -f "${env_file}" ]]; then
        die "No existe ${env_file}. Crea tu configuracion con: cp ${PROJECT_ROOT}/.env.example ${env_file}"
    fi

    # shellcheck source=/dev/null
    source "${env_file}"

    # Valores por defecto seguros
    WAN_INTERFACE="${WAN_INTERFACE:-}"
    SSH_PORT="${SSH_PORT:-22}"
    WG_INTERFACE="${WG_INTERFACE:-wg0}"
    WG_PORT="${WG_PORT:-51820}"
    WG_ENDPOINT="${WG_ENDPOINT:-auto}"
    WG_IPV4_CIDR="${WG_IPV4_CIDR:-10.8.0.0/24}"
    WG_SERVER_IPV4="${WG_SERVER_IPV4:-10.8.0.1}"
    WG_IPV6_MODE="${WG_IPV6_MODE:-block-leaks}"
    WG_IPV6_CIDR="${WG_IPV6_CIDR:-fd42:42:42::/64}"
    WG_SERVER_IPV6="${WG_SERVER_IPV6:-fd42:42:42::1}"
    WG_MTU="${WG_MTU:-1420}"
    WG_ALLOW_PEER_TO_PEER="${WG_ALLOW_PEER_TO_PEER:-true}"
    OCI_VCN_CIDR="${OCI_VCN_CIDR:-10.0.0.0/16}"
    UNBOUND_MODE="${UNBOUND_MODE:-recursive}"
    UNBOUND_DOT_UPSTREAMS="${UNBOUND_DOT_UPSTREAMS:-9.9.9.9@853#dns.quad9.net,149.112.112.112@853#dns.quad9.net}"
    UNBOUND_UPSTREAM_PORT="${UNBOUND_UPSTREAM_PORT:-5335}"
    ADGUARD_PANEL_PORT="${ADGUARD_PANEL_PORT:-3000}"
    CERTBOT_EMAIL="${CERTBOT_EMAIL:-}"
    NGINX_TUNNEL_DOMAIN="${NGINX_TUNNEL_DOMAIN:-}"
    NGINX_TUNNEL_UPSTREAM="${NGINX_TUNNEL_UPSTREAM:-10.8.0.2:3000}"
    WSTUNNEL_DOMAIN="${WSTUNNEL_DOMAIN:-}"
    WSTUNNEL_LOCAL_PORT="${WSTUNNEL_LOCAL_PORT:-8080}"
    WSTUNNEL_PATH_PREFIX="${WSTUNNEL_PATH_PREFIX:-}"

    validate_port "SSH_PORT" "${SSH_PORT}"
    validate_port "WG_PORT" "${WG_PORT}"
    validate_port "UNBOUND_UPSTREAM_PORT" "${UNBOUND_UPSTREAM_PORT}"
    validate_port "ADGUARD_PANEL_PORT" "${ADGUARD_PANEL_PORT}"
    validate_port "WSTUNNEL_LOCAL_PORT" "${WSTUNNEL_LOCAL_PORT}"

    if [[ ! "${WG_MTU}" =~ ^[0-9]+$ ]] || (( WG_MTU < 1280 || WG_MTU > 1500 )); then
        die "WG_MTU invalido: '${WG_MTU}' (rango permitido: 1280-1500)."
    fi

    case "${WG_IPV6_MODE}" in
        block-leaks|dual-stack|disabled) ;;
        *) die "WG_IPV6_MODE invalido: '${WG_IPV6_MODE}' (valores validos: block-leaks, dual-stack, disabled)." ;;
    esac

    case "${WG_ALLOW_PEER_TO_PEER}" in
        true|false) ;;
        *) die "WG_ALLOW_PEER_TO_PEER invalido: '${WG_ALLOW_PEER_TO_PEER}' (valores validos: true, false)." ;;
    esac

    case "${UNBOUND_MODE}" in
        recursive|dot) ;;
        *) die "UNBOUND_MODE invalido: '${UNBOUND_MODE}' (valores validos: recursive, dot)." ;;
    esac
}

detect_wan_interface() {
    if [[ -n "${WAN_INTERFACE:-}" ]]; then
        if ! ip link show "${WAN_INTERFACE}" >/dev/null 2>&1; then
            die "La interfaz WAN_INTERFACE='${WAN_INTERFACE}' definida en .env no existe."
        fi
        printf '%s\n' "${WAN_INTERFACE}"
        return 0
    fi

    local detected
    detected="$(ip -4 route show default | awk '/^default/ {for (i=1; i<=NF; i++) if ($i=="dev") {print $(i+1); exit}}')"
    if [[ -z "${detected}" ]]; then
        die "No se pudo autodetectar WAN_INTERFACE. Define WAN_INTERFACE manualmente en .env."
    fi
    printf '%s\n' "${detected}"
}

resolve_endpoint() {
    if [[ -n "${WG_ENDPOINT:-}" ]] && [[ "${WG_ENDPOINT}" != "auto" ]]; then
        printf '%s\n' "${WG_ENDPOINT}"
        return 0
    fi

    require_cmd curl
    local provider ip_pub=""
    for provider in "https://api.ipify.org" "https://ifconfig.me/ip" "https://icanhazip.com"; do
        ip_pub="$(curl -4fsS --max-time 5 "${provider}" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "${ip_pub}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            printf '%s\n' "${ip_pub}"
            return 0
        fi
    done

    die "No se pudo detectar la IPv4 publica automaticamente. Define WG_ENDPOINT en .env."
}

# Sustitucion literal segura de tokens en archivos (soporta multilinea, '/', '&', '+', '=')
replace_token_in_file() {
    local file="$1"
    local token="$2"
    local value="$3"
    local tmp_out
    tmp_out="$(mktemp)"

    TOKEN="${token}" VALUE="${value}" awk '
        BEGIN {
            tok = ENVIRON["TOKEN"]
            val = ENVIRON["VALUE"]
            tok_len = length(tok)
        }
        {
            line = $0
            out = ""
            while ((pos = index(line, tok)) > 0) {
                out = out substr(line, 1, pos - 1) val
                line = substr(line, pos + tok_len)
            }
            print out line
        }
    ' "${file}" > "${tmp_out}"

    mv "${tmp_out}" "${file}"
}

extract_ipv4_prefix() {
    local cidr="$1"
    local ip_part="${cidr%%/*}"
    printf '%s\n' "${ip_part%.*}"
}

extract_ipv6_prefix() {
    local cidr="$1"
    printf '%s\n' "${cidr%%::*}"
}
