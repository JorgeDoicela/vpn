#!/usr/bin/env bash
# Descripcion: Endurecimiento base del host, limpieza segura de OCI, Zram, sysctl y nftables puro.
# Uso: sudo ./scripts/core/01-system-hardening.sh
# Requiere: Ubuntu 24.04 LTS o Debian 12/13, privilegios root y archivo .env configurado.

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

disable_legacy_firewalls() {
    if is_oci_host; then
        log "Entorno Oracle Cloud (OCI) o reglas REJECT detectadas. Respaldando reglas iptables previas..."
        backup_file "/etc/iptables/rules.v4" >/dev/null || true
        backup_file "/etc/iptables/rules.v6" >/dev/null || true
    fi

    if systemctl list-unit-files netfilter-persistent.service >/dev/null 2>&1; then
        if systemctl is-enabled --quiet netfilter-persistent.service 2>/dev/null || systemctl is-active --quiet netfilter-persistent.service 2>/dev/null; then
            log "Deshabilitando netfilter-persistent para ceder control exclusivo a nftables..."
            systemctl disable --now netfilter-persistent.service || true
        fi
    fi

    if systemctl list-unit-files ufw.service >/dev/null 2>&1; then
        if systemctl is-enabled --quiet ufw.service 2>/dev/null || systemctl is-active --quiet ufw.service 2>/dev/null; then
            log "Deshabilitando UFW para evitar conflictos con nftables puro..."
            systemctl disable --now ufw.service || true
        fi
    fi
}

configure_zram() {
    local mem_total_kb
    mem_total_kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"

    if (( mem_total_kb > 2097152 )); then
        log "RAM fisica > 2 GB ($(( mem_total_kb / 1024 )) MB). Se omite instalacion automatica de Zram."
        return 0
    fi

    log "RAM fisica <= 2 GB ($(( mem_total_kb / 1024 )) MB). Configurando Zram (512 MB, zstd)..."
    apt_install_if_missing systemd-zram-generator

    local target="/etc/systemd/zram-generator.conf"
    backup_file "${target}" >/dev/null || true
    install -m 0644 -o root -g root "${PROJECT_ROOT}/templates/system/zram-generator.conf" "${target}"

    systemctl daemon-reload
    systemctl start systemd-zram-setup@zram0.service
    log "Zram activado correctamente."
}

configure_sysctl() {
    log "Aplicando parametros de red del kernel (/etc/sysctl.d/99-wireguard.conf)..."
    modprobe tcp_bbr 2>/dev/null || warn "Modulo tcp_bbr no cargado dinamicamente (puede estar compilado en kernel)."

    local target="/etc/sysctl.d/99-wireguard.conf"
    backup_file "${target}" >/dev/null || true
    install -m 0644 -o root -g root "${PROJECT_ROOT}/templates/system/sysctl-wireguard.conf" "${target}"

    sysctl --system >/dev/null
    log "Parametros sysctl aplicados (ip_forward=$(sysctl -n net.ipv4.ip_forward), cc=$(sysctl -n net.ipv4.tcp_congestion_control))."
}

configure_nftables() {
    local wan_if="$1"
    log "Configurando firewall declarativo nftables en /etc/nftables.conf (WAN=${wan_if}, SSH=${SSH_PORT}, WG=${WG_PORT}/udp, IPv6=${WG_IPV6_MODE})..."

    install -d -m 0750 -o root -g root /etc/nftables.d
    if [[ ! -f /etc/nftables.d/input-00-base.nft ]]; then
        printf '# Placeholder para inclusiones modulares de modulos opcionales (Fase 3)\n' > /etc/nftables.d/input-00-base.nft
        chmod 0640 /etc/nftables.d/input-00-base.nft
    fi

    local tmp_nft
    tmp_nft="$(mktemp)"
    trap 'rm -f "${tmp_nft:-}"; trap - RETURN' RETURN
    cp "${PROJECT_ROOT}/templates/system/nftables.conf.tpl" "${tmp_nft}"

    local v6_defines="" dns_v6_rules="" fwd_v6_rule="" p2p_rules="" nat_v6_table=""

    if [[ "${WG_IPV6_MODE}" != "disabled" ]]; then
        v6_defines="define WG_NET_V6 = ${WG_IPV6_CIDR}
define WG_SRV_V6 = ${WG_SERVER_IPV6}"
        dns_v6_rules="        iifname \$WG_IF ip6 daddr \$WG_SRV_V6 udp dport 53 accept
        iifname \$WG_IF ip6 daddr \$WG_SRV_V6 tcp dport 53 accept"
    fi

    if [[ "${WG_IPV6_MODE}" == "dual-stack" ]]; then
        fwd_v6_rule="        # Reenvio IPv6 desde wg0 hacia WAN (modo dual-stack)
        iifname \$WG_IF oifname \$WAN_IF ip6 saddr \$WG_NET_V6 accept"
        nat_v6_table="
table ip6 nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        ip6 saddr \$WG_NET_V6 oifname \$WAN_IF masquerade
    }
}"
    fi

    if [[ "${WG_ALLOW_PEER_TO_PEER}" == "true" ]]; then
        p2p_rules="        # Comunicacion peer-to-peer dentro del tunel (WG_ALLOW_PEER_TO_PEER=true)
        iifname \$WG_IF oifname \$WG_IF ip saddr \$WG_NET_V4 ip daddr \$WG_NET_V4 accept"
        if [[ "${WG_IPV6_MODE}" != "disabled" ]]; then
            p2p_rules="${p2p_rules}
        iifname \$WG_IF oifname \$WG_IF ip6 saddr \$WG_NET_V6 ip6 daddr \$WG_NET_V6 accept"
        fi
    fi

    replace_token_in_file "${tmp_nft}" "__WAN_INTERFACE__" "${wan_if}"
    replace_token_in_file "${tmp_nft}" "__WG_INTERFACE__" "${WG_INTERFACE}"
    replace_token_in_file "${tmp_nft}" "__WG_PORT__" "${WG_PORT}"
    replace_token_in_file "${tmp_nft}" "__SSH_PORT__" "${SSH_PORT}"
    replace_token_in_file "${tmp_nft}" "__WG_IPV4_CIDR__" "${WG_IPV4_CIDR}"
    replace_token_in_file "${tmp_nft}" "__WG_SERVER_IPV4__" "${WG_SERVER_IPV4}"
    replace_token_in_file "${tmp_nft}" "__NFT_V6_DEFINES__" "${v6_defines}"
    replace_token_in_file "${tmp_nft}" "__NFT_DNS_V6_RULES__" "${dns_v6_rules}"
    replace_token_in_file "${tmp_nft}" "__NFT_FWD_V6_RULE__" "${fwd_v6_rule}"
    replace_token_in_file "${tmp_nft}" "__NFT_P2P_RULES__" "${p2p_rules}"
    replace_token_in_file "${tmp_nft}" "__NFT_NAT_V6_TABLE__" "${nat_v6_table}"

    log "Validando sintaxis en seco con nft -c -f..."
    nft -c -f "${tmp_nft}" || die "Validacion de nftables fallida. No se modifico /etc/nftables.conf."

    backup_file "/etc/nftables.conf" >/dev/null || true
    install -m 0600 -o root -g root "${tmp_nft}" /etc/nftables.conf

    nft -f /etc/nftables.conf
    systemctl enable --now nftables.service
    log "nftables aplicado y habilitado correctamente (SSH ${SSH_PORT}/tcp preservado)."
}

main() {
    require_root
    detect_os
    load_env

    local wan_if
    wan_if="$(detect_wan_interface)"
    log "Interfaz WAN seleccionada: ${wan_if}"

    apt_install_if_missing nftables curl iproute2
    disable_legacy_firewalls
    configure_zram
    configure_sysctl
    configure_nftables "${wan_if}"

    log "Paso 01 completado: host endurecido y nftables operativo."
}

main "$@"
