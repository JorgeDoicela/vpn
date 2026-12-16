#!/usr/bin/env bash
# Descripcion: Instala AdGuard Home nativo (binario Go) encadenado a Unbound (127.0.0.1:5335) con hardening systemd y nftables.
# Uso: sudo ./scripts/modules/04-install-adguard.sh [--upgrade] [--force-config]
# Requiere: Nucleo VPN + Unbound instalados (01, 02, 03) y privilegios root.

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

UPGRADE_BIN=0
FORCE_CONFIG=0
AGH_TMP_DIR=""

cleanup_tmp() {
    if [[ -n "${AGH_TMP_DIR:-}" && -d "${AGH_TMP_DIR}" ]]; then
        rm -rf "${AGH_TMP_DIR}"
    fi
}
trap cleanup_tmp EXIT

usage() {
    cat <<EOF
Uso: sudo $0 [--upgrade] [--force-config]

Opciones:
  --upgrade       Descarga y actualiza el binario de AdGuard Home si ya esta instalado.
  --force-config  Sobrescribe /opt/AdGuardHome/AdGuardHome.yaml (creando respaldo previo).
  -h, --help      Muestra esta ayuda.
EOF
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64) printf 'amd64\n' ;;
        aarch64|arm64) printf 'arm64\n' ;;
        *) die "Arquitectura no soportada para AdGuard Home: $(uname -m)" ;;
    esac
}

install_adguard_binary() {
    local install_dir="/opt/AdGuardHome"
    local bin_path="${install_dir}/AdGuardHome"

    if ! id -u adguard >/dev/null 2>&1; then
        log "Creando usuario de sistema sin privilegios 'adguard'..."
        useradd --system --no-create-home --shell /usr/sbin/nologin adguard
    fi

    install -d -m 0750 -o adguard -g adguard "${install_dir}"

    if [[ -x "${bin_path}" && "${UPGRADE_BIN}" -eq 0 ]]; then
        log "Binario AdGuard Home ya instalado en ${bin_path} (usa --upgrade para actualizar)."
        return 0
    fi

    local arch url
    arch="$(detect_arch)"
    url="https://static.adtidy.org/adguardhome/release/AdGuardHome_linux_${arch}.tar.gz"

    AGH_TMP_DIR="$(mktemp -d)"
    log "Descargando AdGuard Home oficial (${arch})..."
    curl -fsSL "${url}" -o "${AGH_TMP_DIR}/adguard.tar.gz" || die "Error descargando ${url}"
    tar -xzf "${AGH_TMP_DIR}/adguard.tar.gz" -C "${AGH_TMP_DIR}"

    if systemctl is-active --quiet AdGuardHome.service 2>/dev/null; then
        systemctl stop AdGuardHome.service
    fi

    install -m 0750 -o adguard -g adguard "${AGH_TMP_DIR}/AdGuardHome/AdGuardHome" "${bin_path}"
    log "Binario AdGuard Home instalado en ${bin_path}."
}

build_dot_forward_zone() {
    local zone=""
    local entry
    local IFS=','
    for entry in ${UNBOUND_DOT_UPSTREAMS}; do
        entry="$(printf '%s' "${entry}" | tr -d '[:space:]')"
        if [[ -n "${entry}" ]]; then
            zone="${zone}
    forward-addr: ${entry}"
        fi
    done

    if [[ -z "${zone}" ]]; then
        die "UNBOUND_MODE=dot requiere al menos un upstream valido en UNBOUND_DOT_UPSTREAMS."
    fi

    printf '\nforward-zone:\n    name: "."\n    forward-tls-upstream: yes%s\n' "${zone}"
}

migrate_unbound_to_upstream_port() {
    local target="/etc/unbound/unbound.conf.d/wireguard.conf"
    log "Migrando Unbound a loopback exclusivo 127.0.0.1:${UNBOUND_UPSTREAM_PORT}..."

    local do_ip6="no"
    if [[ "${WG_IPV6_MODE}" == "dual-stack" ]]; then
        do_ip6="yes"
    fi

    local dot_tls_bundle="" dot_forward_zone=""
    if [[ "${UNBOUND_MODE}" == "dot" ]]; then
        dot_tls_bundle='    tls-cert-bundle: "/etc/ssl/certs/ca-certificates.crt"'
        dot_forward_zone="$(build_dot_forward_zone)"
    fi

    local tmp_ub
    tmp_ub="$(mktemp)"
    trap 'rm -f "${tmp_ub:-}"; trap - RETURN' RETURN

    cat > "${tmp_ub}" <<EOF
# /etc/unbound/unbound.conf.d/wireguard.conf (modo encadenado con AdGuard Home)
server:
    interface: 127.0.0.1
    port: ${UNBOUND_UPSTREAM_PORT}
    do-ip4: yes
    do-ip6: ${do_ip6}
    do-udp: yes
    do-tcp: yes

    access-control: 127.0.0.0/8 allow
    access-control: ::1/128 allow
    access-control: 0.0.0.0/0 refuse
    access-control: ::/0 refuse

    root-hints: "/usr/share/dns/root.hints"
    qname-minimisation: yes
    hide-identity: yes
    hide-version: yes
    harden-glue: yes
    harden-dnssec-stripped: yes
    harden-below-nxdomain: yes
    use-caps-for-id: no
    prefetch: yes
${dot_tls_bundle}

    private-address: 10.0.0.0/8
    private-address: 172.16.0.0/12
    private-address: 192.168.0.0/16
    private-address: 169.254.0.0/16
    private-address: fd00::/8
    private-address: fe80::/10

    num-threads: 1
    msg-cache-size: 8m
    rrset-cache-size: 16m
    so-rcvbuf: 1m
${dot_forward_zone}
EOF

    local backup_path=""
    backup_path="$(backup_file "${target}" || true)"
    install -m 0644 -o root -g root "${tmp_ub}" "${target}"

    if ! unbound-checkconf >/dev/null; then
        if [[ -n "${backup_path}" && -f "${backup_path}" ]]; then
            cp -a "${backup_path}" "${target}"
        fi
        die "unbound-checkconf fallo tras migrar a puerto ${UNBOUND_UPSTREAM_PORT}."
    fi

    systemctl restart unbound.service
    log "Unbound reiniciado correctamente en 127.0.0.1:${UNBOUND_UPSTREAM_PORT}."
}

configure_adguard() {
    local yaml_path="/opt/AdGuardHome/AdGuardHome.yaml"
    local svc_path="/etc/systemd/system/AdGuardHome.service"

    if [[ ! -f "${yaml_path}" || "${FORCE_CONFIG}" -eq 1 ]]; then
        local tmp_yaml
        tmp_yaml="$(mktemp)"
        trap 'rm -f "${tmp_yaml:-}"; trap - RETURN' RETURN

        cp "${PROJECT_ROOT}/templates/adguard/adguard-home.yaml.tpl" "${tmp_yaml}"
        local ipv6_bind=""
        if [[ "${WG_IPV6_MODE}" == "dual-stack" ]]; then
            ipv6_bind="    - ${WG_SERVER_IPV6}"
        fi

        replace_token_in_file "${tmp_yaml}" "__WG_SERVER_IPV4__" "${WG_SERVER_IPV4}"
        replace_token_in_file "${tmp_yaml}" "__ADGUARD_PANEL_PORT__" "${ADGUARD_PANEL_PORT}"
        replace_token_in_file "${tmp_yaml}" "__ADGUARD_IPV6_BIND__" "${ipv6_bind}"
        replace_token_in_file "${tmp_yaml}" "__UNBOUND_UPSTREAM_PORT__" "${UNBOUND_UPSTREAM_PORT}"

        backup_file "${yaml_path}" >/dev/null || true
        install -m 0640 -o adguard -g adguard "${tmp_yaml}" "${yaml_path}"
        log "Configuracion inicial escrita en ${yaml_path}."
    else
        log "Se preserva ${yaml_path} existente (usa --force-config para regenerar)."
    fi

    local tmp_svc
    tmp_svc="$(mktemp)"
    trap 'rm -f "${tmp_svc:-}"; trap - RETURN' RETURN
    cp "${PROJECT_ROOT}/templates/adguard/adguard-home.service.tpl" "${tmp_svc}"
    replace_token_in_file "${tmp_svc}" "__WG_INTERFACE__" "${WG_INTERFACE}"

    backup_file "${svc_path}" >/dev/null || true
    install -m 0644 -o root -g root "${tmp_svc}" "${svc_path}"

    systemctl daemon-reload
    systemctl enable --now AdGuardHome.service
    systemctl restart AdGuardHome.service
}

configure_nftables_dropin() {
    local dropin="/etc/nftables.d/input-20-adguard.nft"
    local tmp_nft
    tmp_nft="$(mktemp)"
    trap 'rm -f "${tmp_nft:-}"; trap - RETURN' RETURN

    cat > "${tmp_nft}" <<EOF
# Panel web administrativo de AdGuard Home accesible solo desde wg0
iifname \$WG_IF ip daddr \$WG_SRV_V4 tcp dport ${ADGUARD_PANEL_PORT} accept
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
        die "nft -c -f fallo al agregar ${dropin}."
    fi

    nft -f /etc/nftables.conf
    log "Regla modular nftables aplicada: panel AdGuard solo en ${WG_SERVER_IPV4}:${ADGUARD_PANEL_PORT}."
}

verify_adguard() {
    sleep 2
    if ! systemctl is-active --quiet AdGuardHome.service; then
        die "AdGuardHome.service no quedo activo. Revisa: journalctl -u AdGuardHome -n 30 --no-pager"
    fi

    if ss -tulnp | grep -Eq '0\.0\.0\.0:53\b|\[::\]:53\b|\*:53\b'; then
        die "ALERTA DE SEGURIDAD: puerto 53 escuchando en 0.0.0.0 o ::."
    fi

    if ss -tlnp | grep -Eq "0\.0\.0\.0:${ADGUARD_PANEL_PORT}\b|\[::\]:${ADGUARD_PANEL_PORT}\b|\*:${ADGUARD_PANEL_PORT}\b"; then
        die "ALERTA DE SEGURIDAD: panel AdGuard escuchando en 0.0.0.0:${ADGUARD_PANEL_PORT}."
    fi

    log "AdGuard Home verificado: DNS en ${WG_SERVER_IPV4}:53 -> Unbound 127.0.0.1:${UNBOUND_UPSTREAM_PORT}."
    log "Panel administrativo disponible solo con VPN activa en: http://${WG_SERVER_IPV4}:${ADGUARD_PANEL_PORT}"
}

main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --upgrade) UPGRADE_BIN=1; shift ;;
            --force-config) FORCE_CONFIG=1; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "Opcion desconocida: $1" ;;
        esac
    done

    require_root
    detect_os
    load_env
    apt_install_if_missing curl tar

    install_adguard_binary
    migrate_unbound_to_upstream_port
    configure_adguard
    configure_nftables_dropin
    verify_adguard

    log "Modulo 04 completado: AdGuard Home nativo encadenado a Unbound."
}

main "$@"
