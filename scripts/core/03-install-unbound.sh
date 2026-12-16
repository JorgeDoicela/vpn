#!/usr/bin/env bash
# Descripcion: Instalacion y configuracion endurecida de Unbound (modo recursive o dot) con DNSSEC.
# Uso: sudo ./scripts/core/03-install-unbound.sh
# Requiere: Ubuntu 24.04 LTS o Debian 12/13, privilegios root y 02-install-wireguard.sh aplicado.

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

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

configure_unbound() {
    local target="/etc/unbound/unbound.conf.d/wireguard.conf"
    install -d -m 0755 -o root -g root /etc/unbound/unbound.conf.d

    local tmp_conf
    tmp_conf="$(mktemp)"
    trap 'rm -f "${tmp_conf:-}"; trap - RETURN' RETURN
    cp "${PROJECT_ROOT}/templates/unbound/unbound-wireguard.conf.tpl" "${tmp_conf}"

    local ipv6_iface="" ipv6_access="" do_ip6="no"
    if [[ "${WG_IPV6_MODE}" == "dual-stack" ]]; then
        ipv6_iface="    interface: ${WG_SERVER_IPV6}"
        ipv6_access="    access-control: ${WG_IPV6_CIDR} allow"
        do_ip6="yes"
    fi

    local dot_tls_bundle="" dot_forward_zone=""
    if [[ "${UNBOUND_MODE}" == "dot" ]]; then
        dot_tls_bundle='    tls-cert-bundle: "/etc/ssl/certs/ca-certificates.crt"'
        dot_forward_zone="$(build_dot_forward_zone)"
    fi

    replace_token_in_file "${tmp_conf}" "__UNBOUND_MODE__" "${UNBOUND_MODE}"
    replace_token_in_file "${tmp_conf}" "__WG_SERVER_IPV4__" "${WG_SERVER_IPV4}"
    replace_token_in_file "${tmp_conf}" "__WG_IPV4_CIDR__" "${WG_IPV4_CIDR}"
    replace_token_in_file "${tmp_conf}" "__UNBOUND_IPV6_INTERFACE__" "${ipv6_iface}"
    replace_token_in_file "${tmp_conf}" "__UNBOUND_IPV6_ACCESS__" "${ipv6_access}"
    replace_token_in_file "${tmp_conf}" "__UNBOUND_DO_IP6__" "${do_ip6}"
    replace_token_in_file "${tmp_conf}" "__UNBOUND_DOT_TLS_BUNDLE__" "${dot_tls_bundle}"
    replace_token_in_file "${tmp_conf}" "__UNBOUND_DOT_FORWARD_ZONE__" "${dot_forward_zone}"

    local backup_path=""
    backup_path="$(backup_file "${target}" || true)"
    install -m 0644 -o root -g root "${tmp_conf}" "${target}"

    log "Validando sintaxis con unbound-checkconf..."
    if ! unbound-checkconf >/dev/null; then
        if [[ -n "${backup_path}" && -f "${backup_path}" ]]; then
            cp -a "${backup_path}" "${target}"
            warn "Configuracion anterior restaurada desde ${backup_path}."
        fi
        die "unbound-checkconf fallo; revisa ${target}."
    fi
}

configure_systemd_override() {
    local override_dir="/etc/systemd/system/unbound.service.d"
    local target="${override_dir}/wireguard.conf"
    install -d -m 0755 -o root -g root "${override_dir}"

    local tmp_unit
    tmp_unit="$(mktemp)"
    trap 'rm -f "${tmp_unit:-}"; trap - RETURN' RETURN
    cp "${PROJECT_ROOT}/templates/unbound/unbound-systemd-override.conf" "${tmp_unit}"
    replace_token_in_file "${tmp_unit}" "__WG_INTERFACE__" "${WG_INTERFACE}"

    backup_file "${target}" >/dev/null || true
    install -m 0644 -o root -g root "${tmp_unit}" "${target}"

    systemctl daemon-reload
    systemctl enable unbound.service >/dev/null
    systemctl restart unbound.service
}

verify_unbound_sockets() {
    if ss -ulnp | grep -Eq '0\.0\.0\.0:53\b|\[::\]:53\b|\*:53\b'; then
        die "ALERTA DE SEGURIDAD: el puerto 53 esta escuchando en todas las interfaces (0.0.0.0 o ::). Revisa /etc/unbound/unbound.conf.d/."
    fi
    log "Sockets verificados: Unbound escucha exclusivamente en loopback y ${WG_SERVER_IPV4}:53."
}

main() {
    require_root
    detect_os
    load_env

    apt_install_if_missing unbound dns-root-data ca-certificates dnsutils

    if [[ ! -r /usr/share/dns/root.hints ]]; then
        die "No se encontro /usr/share/dns/root.hints tras instalar dns-root-data."
    fi

    configure_unbound
    configure_systemd_override
    verify_unbound_sockets

    log "Paso 03 completado: Unbound activo en modo ${UNBOUND_MODE} con DNSSEC."
}

main "$@"
