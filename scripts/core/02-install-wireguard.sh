#!/usr/bin/env bash
# Descripcion: Instalacion y configuracion idempotente de WireGuard en espacio de kernel Linux.
# Uso: sudo ./scripts/core/02-install-wireguard.sh
# Requiere: Ubuntu 24.04 LTS o Debian 12/13, privilegios root y 01-system-hardening.sh aplicado.

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

generate_server_keys() {
    local keys_dir="/etc/wireguard/keys"
    local priv_key="${keys_dir}/server.key"
    local pub_key="${keys_dir}/server.pub"

    install -d -m 0700 -o root -g root /etc/wireguard
    install -d -m 0700 -o root -g root "${keys_dir}"

    if [[ -f "${priv_key}" && -f "${pub_key}" ]]; then
        chmod 0600 "${priv_key}"
        chmod 0644 "${pub_key}"
        log "Claves del servidor existentes detectadas en ${keys_dir}; se preservan sin regenerar."
        return 0
    fi

    log "Generando par de claves Curve25519 del servidor bajo umask 077..."
    (
        umask 077
        wg genkey | tee "${priv_key}" | wg pubkey > "${pub_key}"
    )
    chmod 0600 "${priv_key}"
    chmod 0644 "${pub_key}"
    log "Claves del servidor generadas correctamente."
}

render_wg_config() {
    local wg_conf="/etc/wireguard/${WG_INTERFACE}.conf"
    local priv_key_content
    priv_key_content="$(tr -d '[:space:]' < /etc/wireguard/keys/server.key)"

    local ipv4_mask="${WG_IPV4_CIDR#*/}"
    local server_address="${WG_SERVER_IPV4}/${ipv4_mask}"
    if [[ "${WG_IPV6_MODE}" != "disabled" ]]; then
        local ipv6_mask="${WG_IPV6_CIDR#*/}"
        server_address="${server_address}, ${WG_SERVER_IPV6}/${ipv6_mask}"
    fi

    local existing_peers=""
    if [[ -f "${wg_conf}" ]] && grep -q '^\[Peer\]' "${wg_conf}"; then
        log "Preservando bloques [Peer] existentes en ${wg_conf}..."
        existing_peers="$(awk '/^\[Peer\]/ {found=1} found {print}' "${wg_conf}")"
    fi

    local tmp_conf
    tmp_conf="$(mktemp)"
    trap 'rm -f "${tmp_conf:-}"; trap - RETURN' RETURN
    chmod 0600 "${tmp_conf}"

    cp "${PROJECT_ROOT}/templates/wireguard/wg0.conf.tpl" "${tmp_conf}"
    replace_token_in_file "${tmp_conf}" "__WG_INTERFACE__" "${WG_INTERFACE}"
    replace_token_in_file "${tmp_conf}" "__WG_SERVER_ADDRESS__" "${server_address}"
    replace_token_in_file "${tmp_conf}" "__WG_PORT__" "${WG_PORT}"
    replace_token_in_file "${tmp_conf}" "__WG_SERVER_PRIVATE_KEY__" "${priv_key_content}"
    replace_token_in_file "${tmp_conf}" "__WG_MTU__" "${WG_MTU}"

    if [[ -n "${existing_peers}" ]]; then
        printf '\n%s\n' "${existing_peers}" >> "${tmp_conf}"
    fi

    backup_file "${wg_conf}" >/dev/null || true
    install -m 0600 -o root -g root "${tmp_conf}" "${wg_conf}"
    log "Configuracion ${wg_conf} escrita con permisos 0600 (modo IPv6: ${WG_IPV6_MODE})."
}

enable_wireguard_service() {
    local unit="wg-quick@${WG_INTERFACE}.service"
    systemctl enable "${unit}" >/dev/null

    if systemctl is-active --quiet "${unit}"; then
        log "Interfaz ${WG_INTERFACE} ya activa; sincronizando configuracion en caliente sin cortes..."
        wg syncconf "${WG_INTERFACE}" <(wg-quick strip "${WG_INTERFACE}")
    else
        log "Iniciando ${unit}..."
        systemctl start "${unit}"
    fi

    if ! ip link show "${WG_INTERFACE}" >/dev/null 2>&1; then
        die "La interfaz ${WG_INTERFACE} no esta activa tras iniciar ${unit}."
    fi
    log "WireGuard operativo en interfaz ${WG_INTERFACE} (puerto ${WG_PORT}/udp)."
}

main() {
    require_root
    detect_os
    load_env

    apt_install_if_missing wireguard wireguard-tools qrencode
    generate_server_keys
    render_wg_config
    enable_wireguard_service

    log "Paso 02 completado: WireGuard en kernel activo."
}

main "$@"
