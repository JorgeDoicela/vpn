#!/usr/bin/env bash
# Descripcion: Provisiona un nuevo peer WireGuard en caliente, muestra QR efimero y borra la clave privada del cliente.
# Uso: sudo ./scripts/ops/peer-add.sh <nombre> [--full|--split] [--ip <ultimo-octeto>]
# Requiere: WireGuard activo (02-install-wireguard.sh) y privilegios root.

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

usage() {
    cat <<EOF
Uso: sudo $0 <nombre-peer> [--full|--split] [--ip <2-254>]

Opciones:
  --full          Enruta todo el trafico por el tunel (por defecto).
  --split         Enruta solo la subred VPN y la VCN OCI definida en .env.
  --ip <octeto>   Ultimo octeto IPv4 deseado (2-254). Por defecto: siguiente libre.
  -h, --help      Muestra esta ayuda.
EOF
}

find_next_free_octet() {
    local wg_conf="$1"
    local ipv4_prefix="$2"
    local octet
    for octet in $(seq 2 254); do
        if ! grep -Eq "(^|[[:space:],])${ipv4_prefix}\.${octet}/32([[:space:],]|$)" "${wg_conf}"; then
            printf '%s\n' "${octet}"
            return 0
        fi
    done
    die "No quedan direcciones IPv4 disponibles en ${ipv4_prefix}.0/24."
}

main() {
    if [[ $# -lt 1 ]]; then
        usage
        exit 1
    fi

    local peer_name=""
    local tunnel_mode="full"
    local requested_octet=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                usage
                exit 0
                ;;
            --full)
                tunnel_mode="full"
                shift
                ;;
            --split)
                tunnel_mode="split"
                shift
                ;;
            --ip)
                [[ $# -ge 2 ]] || die "La opcion --ip requiere un valor numerico (2-254)."
                requested_octet="$2"
                shift 2
                ;;
            -*)
                die "Opcion desconocida: $1"
                ;;
            *)
                if [[ -z "${peer_name}" ]]; then
                    peer_name="$1"
                else
                    die "Argumento inesperado: $1"
                fi
                shift
                ;;
        esac
    done

    [[ -n "${peer_name}" ]] || die "Debes especificar un nombre para el peer."
    if [[ ! "${peer_name}" =~ ^[a-zA-Z0-9._-]+$ ]]; then
        die "Nombre de peer invalido: '${peer_name}'. Usa solo letras, numeros, '.', '_' o '-'."
    fi

    require_root
    load_env
    require_cmd wg
    require_cmd wg-quick
    require_cmd qrencode

    local wg_conf="/etc/wireguard/${WG_INTERFACE}.conf"
    local server_pub_file="/etc/wireguard/keys/server.pub"
    [[ -f "${wg_conf}" ]] || die "No existe ${wg_conf}. Ejecuta primero 02-install-wireguard.sh."
    [[ -r "${server_pub_file}" ]] || die "No existe ${server_pub_file}."

    if grep -Fxq "# peer: ${peer_name}" "${wg_conf}"; then
        die "Ya existe un peer registrado con el nombre '${peer_name}' en ${wg_conf}."
    fi

    local ipv4_prefix ipv6_prefix octet
    ipv4_prefix="$(extract_ipv4_prefix "${WG_IPV4_CIDR}")"
    ipv6_prefix="$(extract_ipv6_prefix "${WG_IPV6_CIDR}")"

    if [[ -n "${requested_octet}" ]]; then
        if [[ ! "${requested_octet}" =~ ^[0-9]+$ ]] || (( requested_octet < 2 || requested_octet > 254 )); then
            die "Octeto IPv4 invalido: '${requested_octet}' (debe estar entre 2 y 254)."
        fi
        if grep -Eq "(^|[[:space:],])${ipv4_prefix}\.${requested_octet}/32([[:space:],]|$)" "${wg_conf}"; then
            die "La IP ${ipv4_prefix}.${requested_octet}/32 ya esta asignada a otro peer."
        fi
        octet="${requested_octet}"
    else
        octet="$(find_next_free_octet "${wg_conf}" "${ipv4_prefix}")"
    fi

    local endpoint
    endpoint="$(resolve_endpoint)"

    local client_ipv4="${ipv4_prefix}.${octet}/32"
    local client_address="${client_ipv4}"
    local server_allowed_ips="${client_ipv4}"
    local client_dns="${WG_SERVER_IPV4}"

    if [[ "${WG_IPV6_MODE}" != "disabled" ]]; then
        local client_ipv6="${ipv6_prefix}::${octet}/128"
        client_address="${client_ipv4}, ${client_ipv6}"
        server_allowed_ips="${client_ipv4}, ${client_ipv6}"
    fi

    local client_allowed_ips
    if [[ "${tunnel_mode}" == "full" ]]; then
        if [[ "${WG_IPV6_MODE}" != "disabled" ]]; then
            client_allowed_ips="0.0.0.0/0, ::/0"
        else
            client_allowed_ips="0.0.0.0/0"
        fi
    else
        client_allowed_ips="${WG_IPV4_CIDR}"
        if [[ -n "${OCI_VCN_CIDR:-}" ]]; then
            client_allowed_ips="${client_allowed_ips}, ${OCI_VCN_CIDR}"
        fi
        if [[ "${WG_IPV6_MODE}" != "disabled" ]]; then
            client_allowed_ips="${client_allowed_ips}, ${WG_IPV6_CIDR}"
        fi
    fi

    # Directorio efimero 0700 que se destruye automaticamente al salir (cero claves privadas en reposo)
    EPHEMERAL_DIR="$(mktemp -d)"
    chmod 0700 "${EPHEMERAL_DIR}"
    cleanup_ephemeral() {
        if [[ -n "${EPHEMERAL_DIR:-}" && -d "${EPHEMERAL_DIR}" ]]; then
            if command -v shred >/dev/null 2>&1; then
                find "${EPHEMERAL_DIR}" -type f -exec shred -u {} + 2>/dev/null || true
            fi
            rm -rf "${EPHEMERAL_DIR}"
        fi
    }
    trap cleanup_ephemeral EXIT

    local client_priv client_pub client_psk server_pub
    (
        umask 077
        wg genkey > "${EPHEMERAL_DIR}/client.key"
        wg pubkey < "${EPHEMERAL_DIR}/client.key" > "${EPHEMERAL_DIR}/client.pub"
        wg genpsk > "${EPHEMERAL_DIR}/client.psk"
    )

    client_priv="$(tr -d '[:space:]' < "${EPHEMERAL_DIR}/client.key")"
    client_pub="$(tr -d '[:space:]' < "${EPHEMERAL_DIR}/client.pub")"
    client_psk="$(tr -d '[:space:]' < "${EPHEMERAL_DIR}/client.psk")"
    server_pub="$(tr -d '[:space:]' < "${server_pub_file}")"

    local client_conf="${EPHEMERAL_DIR}/${peer_name}.conf"
    chmod 0600 "${EPHEMERAL_DIR}/client.key" "${EPHEMERAL_DIR}/client.psk"
    cp "${PROJECT_ROOT}/templates/wireguard/client.conf.tpl" "${client_conf}"
    chmod 0600 "${client_conf}"

    replace_token_in_file "${client_conf}" "__CLIENT_PRIVATE_KEY__" "${client_priv}"
    replace_token_in_file "${client_conf}" "__CLIENT_ADDRESS__" "${client_address}"
    replace_token_in_file "${client_conf}" "__CLIENT_DNS__" "${client_dns}"
    replace_token_in_file "${client_conf}" "__WG_MTU__" "${WG_MTU}"
    replace_token_in_file "${client_conf}" "__SERVER_PUBLIC_KEY__" "${server_pub}"
    replace_token_in_file "${client_conf}" "__CLIENT_PSK__" "${client_psk}"
    replace_token_in_file "${client_conf}" "__WG_ENDPOINT__" "${endpoint}"
    replace_token_in_file "${client_conf}" "__WG_PORT__" "${WG_PORT}"
    replace_token_in_file "${client_conf}" "__CLIENT_ALLOWED_IPS__" "${client_allowed_ips}"

    backup_file "${wg_conf}" >/dev/null || true
    cat >> "${wg_conf}" <<EOF

[Peer]
# peer: ${peer_name}
PublicKey = ${client_pub}
PresharedKey = ${client_psk}
AllowedIPs = ${server_allowed_ips}
EOF
    chmod 0600 "${wg_conf}"

    if ip link show "${WG_INTERFACE}" >/dev/null 2>&1; then
        wg syncconf "${WG_INTERFACE}" <(wg-quick strip "${WG_INTERFACE}")
        log "Peer '${peer_name}' (${client_address}) sincronizado en caliente sin cortes."
    else
        warn "Interfaz ${WG_INTERFACE} no activa; peer registrado en ${wg_conf} para el proximo inicio."
    fi

    printf '\n==============================================================================\n'
    printf 'PERFIL EFIMERO PARA PEER: %s (modo: %s | endpoint: %s:%s)\n' "${peer_name}" "${tunnel_mode}" "${endpoint}" "${WG_PORT}"
    printf 'La clave privada NO se almacena en el servidor y se destruira al terminar.\n'
    printf '==============================================================================\n\n'
    cat "${client_conf}"
    printf '\n--- Codigo QR (escanear desde app oficial de WireGuard) ---\n\n'
    qrencode -t ansiutf8 < "${client_conf}"
    printf '\n'
}

main "$@"
