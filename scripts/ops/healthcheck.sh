#!/usr/bin/env bash
# Descripcion: Auditoria de solo lectura de seguridad, red, nftables, WireGuard, Unbound/DNSSEC y memoria.
# Uso: sudo ./scripts/ops/healthcheck.sh
# Salida: Exit code 0 si todos los controles criticos pasan; 1 si alguno falla.

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

PASS_COUNT=0
FAIL_COUNT=0
WARN_COUNT=0

check_pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '[PASS] %s\n' "$*"
}

check_fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf '[FAIL] %s\n' "$*" >&2
}

check_warn() {
    WARN_COUNT=$((WARN_COUNT + 1))
    printf '[WARN] %s\n' "$*"
}

check_perm() {
    local path="$1"
    local expected="$2"
    if [[ ! -e "${path}" ]]; then
        check_fail "No existe ${path}"
        return
    fi
    local actual
    actual="$(stat -c '%a' "${path}")"
    if [[ "${actual}" == "${expected}" ]]; then
        check_pass "Permisos ${expected} correctos en ${path}"
    else
        check_fail "Permisos incorrectos en ${path}: actual=${actual}, esperado=${expected}"
    fi
}

main() {
    require_root
    load_env

    printf '=== Auditoria de Seguridad y Operacion VPN (%s) ===\n\n' "$(date '+%Y-%m-%d %H:%M:%S')"

    # 1. Permisos y ausencia de claves privadas de clientes
    check_perm "/etc/wireguard/keys" "700"
    check_perm "/etc/wireguard/keys/server.key" "600"
    check_perm "/etc/wireguard/${WG_INTERFACE}.conf" "600"

    local extra_keys
    extra_keys="$(find /etc/wireguard -type f -name '*.key' ! -name 'server.key' 2>/dev/null || true)"
    if [[ -z "${extra_keys}" ]]; then
        check_pass "Cero claves privadas de clientes almacenadas en /etc/wireguard"
    else
        check_fail "Se detectaron claves privadas adicionales en /etc/wireguard: ${extra_keys}"
    fi

    # 2. Parametros de kernel (sysctl)
    if [[ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null || echo 0)" == "1" ]]; then
        check_pass "net.ipv4.ip_forward = 1"
    else
        check_fail "net.ipv4.ip_forward no esta habilitado"
    fi

    if [[ "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo '')" == "bbr" ]]; then
        check_pass "Control de congestion TCP BBR activo"
    else
        check_warn "Control de congestion TCP no es BBR ($(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo 'desconocido'))"
    fi

    local rmem wmem
    rmem="$(sysctl -n net.core.rmem_max 2>/dev/null || echo 0)"
    wmem="$(sysctl -n net.core.wmem_max 2>/dev/null || echo 0)"
    if (( rmem >= 4194304 && wmem >= 4194304 )); then
        check_pass "Buffers UDP >= 4 MB (rmem_max=${rmem}, wmem_max=${wmem})"
    else
        check_fail "Buffers UDP por debajo de 4 MB (rmem_max=${rmem}, wmem_max=${wmem})"
    fi

    # 3. Limpieza de OCI y nftables puro
    if systemctl is-active --quiet netfilter-persistent.service 2>/dev/null; then
        check_fail "netfilter-persistent.service sigue activo (conflicto potencial con nftables)"
    else
        check_pass "netfilter-persistent deshabilitado/inactivo"
    fi

    if systemctl is-active --quiet nftables.service; then
        check_pass "nftables.service activo"
    else
        check_fail "nftables.service no esta activo"
    fi

    if nft -c -f /etc/nftables.conf >/dev/null 2>&1; then
        check_pass "Sintaxis de /etc/nftables.conf valida (nft -c -f)"
    else
        check_fail "Sintaxis invalida en /etc/nftables.conf"
    fi

    local ruleset
    ruleset="$(nft list ruleset 2>/dev/null || true)"

    if printf '%s\n' "${ruleset}" | grep -q "icmp-host-prohibited"; then
        check_fail "Se detectaron reglas REJECT icmp-host-prohibited heredadas de OCI"
    else
        check_pass "Sin reglas REJECT icmp-host-prohibited de OCI"
    fi

    if printf '%s\n' "${ruleset}" | grep -Eq "hook input priority (filter|0); policy drop;" && \
       printf '%s\n' "${ruleset}" | grep -Eq "hook forward priority (filter|0); policy drop;"; then
        check_pass "Politica por defecto DROP en cadenas input y forward de nftables"
    else
        check_fail "Politica DROP no verificada en input y/o forward de nftables"
    fi

    if printf '%s\n' "${ruleset}" | grep -q "masquerade" && \
       printf '%s\n' "${ruleset}" | grep -q "maxseg size set rt mtu"; then
        check_pass "Reglas NAT masquerade y ajuste TCP MSS presentes en nftables"
    else
        check_fail "Falta masquerade o ajuste TCP MSS (rt mtu) en nftables"
    fi

    if [[ "${WG_IPV6_MODE}" == "dual-stack" ]]; then
        if printf '%s\n' "${ruleset}" | grep -q "table ip6 nat"; then
            check_pass "Tabla ip6 nat activa para modo dual-stack"
        else
            check_fail "WG_IPV6_MODE=dual-stack pero falta table ip6 nat en nftables"
        fi
    fi

    # 4. Interfaz WireGuard
    if systemctl is-active --quiet "wg-quick@${WG_INTERFACE}.service" && ip link show "${WG_INTERFACE}" >/dev/null 2>&1; then
        local peer_count
        peer_count="$(wg show "${WG_INTERFACE}" peers 2>/dev/null | wc -l | tr -d '[:space:]')"
        check_pass "Interfaz ${WG_INTERFACE} activa (peers registrados: ${peer_count})"
    else
        check_fail "Interfaz ${WG_INTERFACE} o servicio wg-quick@${WG_INTERFACE} inactivo"
    fi

    # 5. Sockets DNS y seguridad puerto 53
    local dns_sockets
    dns_sockets="$(ss -tulnp 2>/dev/null | grep -E ':53\b' || true)"
    if printf '%s\n' "${dns_sockets}" | grep -Eq '0\.0\.0\.0:53\b|\[::\]:53\b|\*:53\b'; then
        check_fail "CRITICO: Puerto 53 expuesto en todas las interfaces (0.0.0.0 o ::)"
    else
        check_pass "Puerto 53 no expuesto en 0.0.0.0 ni [::]"
    fi

    if printf '%s\n' "${dns_sockets}" | grep -q "${WG_SERVER_IPV4}:53"; then
        check_pass "Resolver DNS escuchando en ${WG_SERVER_IPV4}:53"
    else
        check_fail "No se detecta resolver DNS escuchando en ${WG_SERVER_IPV4}:53"
    fi

    # 5b. Modulo opcional AdGuard Home (si esta activo)
    if systemctl is-active --quiet AdGuardHome.service 2>/dev/null; then
        local agh_sockets
        agh_sockets="$(ss -tlnp 2>/dev/null | grep -E ":${ADGUARD_PANEL_PORT}\b" || true)"
        if printf '%s\n' "${agh_sockets}" | grep -Eq "0\.0\.0\.0:${ADGUARD_PANEL_PORT}\b|\[::\]:${ADGUARD_PANEL_PORT}\b|\*:${ADGUARD_PANEL_PORT}\b"; then
            check_fail "CRITICO: Panel AdGuard Home expuesto en todas las interfaces (0.0.0.0:${ADGUARD_PANEL_PORT})"
        elif printf '%s\n' "${agh_sockets}" | grep -q "${WG_SERVER_IPV4}:${ADGUARD_PANEL_PORT}"; then
            check_pass "Panel AdGuard Home restringido a ${WG_SERVER_IPV4}:${ADGUARD_PANEL_PORT}"
        else
            check_warn "AdGuardHome activo pero no se detecto panel en ${WG_SERVER_IPV4}:${ADGUARD_PANEL_PORT}"
        fi
    fi

    # 6. Resolucion DNS y validacion DNSSEC
    if command -v dig >/dev/null 2>&1; then
        if dig +time=3 +tries=1 +dnssec +short example.com "@${WG_SERVER_IPV4}" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
            check_pass "Resolucion DNS funcional via ${WG_SERVER_IPV4} (example.com)"
        else
            check_fail "Fallo la resolucion DNS de example.com via ${WG_SERVER_IPV4}"
        fi

        if dig +time=3 +tries=1 sigfail.verteiltesysteme.net "@${WG_SERVER_IPV4}" | grep -q "status: SERVFAIL"; then
            check_pass "Validacion DNSSEC operativa (sigfail.verteiltesysteme.net -> SERVFAIL)"
        else
            check_fail "Validacion DNSSEC no rechazo sigfail.verteiltesysteme.net con SERVFAIL"
        fi
    else
        check_warn "Comando dig no instalado; se omitio prueba activa de DNSSEC"
    fi

    # 7. Memoria RAM y Zram
    local mem_total_kb mem_avail_kb mem_used_mb
    mem_total_kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
    mem_avail_kb="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)"
    mem_used_mb="$(( (mem_total_kb - mem_avail_kb) / 1024 ))"

    if (( mem_total_kb <= 2097152 )); then
        if swapon --show 2>/dev/null | grep -q "zram"; then
            check_pass "Zram activo en instancia <= 2 GB RAM"
        else
            check_warn "Zram no detectado en instancia <= 2 GB RAM"
        fi
    fi

    if (( mem_used_mb < 350 )); then
        check_pass "Consumo de memoria dentro del presupuesto: ${mem_used_mb} MB usados (< 350 MB)"
    else
        check_warn "Consumo de memoria elevado: ${mem_used_mb} MB usados (presupuesto objetivo < 350 MB)"
    fi

    printf '\n=== Resumen: PASS=%d | WARN=%d | FAIL=%d ===\n' "${PASS_COUNT}" "${WARN_COUNT}" "${FAIL_COUNT}"

    if (( FAIL_COUNT > 0 )); then
        exit 1
    fi
    exit 0
}

main "$@"
