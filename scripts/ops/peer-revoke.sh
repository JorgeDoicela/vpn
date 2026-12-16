#!/usr/bin/env bash
# Descripcion: Revoca un peer de WireGuard inmediatamente en memoria y limpia wg0.conf sin cortar otros clientes.
# Uso: sudo ./scripts/ops/peer-revoke.sh <nombre-peer|clave-publica>
# Requiere: WireGuard configurado y privilegios root.

set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

usage() {
    cat <<EOF
Uso: sudo $0 <nombre-peer|clave-publica>

Revoca el peer en caliente en el kernel (wg set ... remove), elimina su bloque
[Peer] en /etc/wireguard/<iface>.conf y sincroniza sin desconectar otros peers.
EOF
}

main() {
    if [[ $# -ne 1 ]] || [[ "$1" == "-h" ]] || [[ "$1" == "--help" ]]; then
        usage
        [[ $# -eq 1 ]] && exit 0 || exit 1
    fi

    local target="$1"
    require_root
    load_env
    require_cmd wg
    require_cmd wg-quick

    local wg_conf="/etc/wireguard/${WG_INTERFACE}.conf"
    [[ -f "${wg_conf}" ]] || die "No existe ${wg_conf}."

    # Localizar la clave publica asociada al nombre o validar si el argumento es ya una clave publica
    local pubkey=""
    pubkey="$(TARGET="${target}" awk '
        BEGIN { tgt = ENVIRON["TARGET"]; in_peer = 0; matched = 0; pk = "" }
        /^\[Peer\]/ {
            if (in_peer && matched && pk != "") { print pk; exit }
            in_peer = 1; matched = 0; pk = ""
            next
        }
        in_peer {
            if ($0 == "# peer: " tgt) { matched = 1 }
            if ($0 ~ /^PublicKey[[:space:]]*=/) {
                val = $0
                sub(/^PublicKey[[:space:]]*=[[:space:]]*/, "", val)
                gsub(/[[:space:]]+$/, "", val)
                pk = val
                if (pk == tgt) { matched = 1 }
            }
        }
        END {
            if (in_peer && matched && pk != "") { print pk }
        }
    ' "${wg_conf}")"

    if [[ -z "${pubkey}" ]]; then
        die "No se encontro ningun peer con nombre o PublicKey '${target}' en ${wg_conf}."
    fi

    # 1. Revocacion inmediata en kernel
    if ip link show "${WG_INTERFACE}" >/dev/null 2>&1; then
        wg set "${WG_INTERFACE}" peer "${pubkey}" remove || true
        log "Peer revocado inmediatamente en memoria del kernel (${pubkey})."
    fi

    # 2. Eliminacion limpia del bloque [Peer] en wg0.conf
    backup_file "${wg_conf}" >/dev/null || true

    TMP_WG_CONF="$(mktemp)"
    trap 'rm -f "${TMP_WG_CONF:-}"' EXIT
    chmod 0600 "${TMP_WG_CONF}"

    PUBKEY="${pubkey}" awk '
        BEGIN {
            target_pk = ENVIRON["PUBKEY"]
            in_peer = 0
            block = ""
            skip = 0
        }
        function flush_block() {
            if (in_peer && !skip) {
                printf "%s", block
            }
            in_peer = 0
            block = ""
            skip = 0
        }
        /^\[Peer\]/ {
            flush_block()
            in_peer = 1
            block = $0 "\n"
            next
        }
        in_peer {
            block = block $0 "\n"
            if ($0 ~ /^PublicKey[[:space:]]*=/) {
                val = $0
                sub(/^PublicKey[[:space:]]*=[[:space:]]*/, "", val)
                gsub(/[[:space:]]+$/, "", val)
                if (val == target_pk) { skip = 1 }
            }
            next
        }
        { print }
        END { flush_block() }
    ' "${wg_conf}" > "${TMP_WG_CONF}"

    # Limpiar lineas en blanco redundantes al final
    install -m 0600 -o root -g root "${TMP_WG_CONF}" "${wg_conf}"

    # 3. Sincronizacion en caliente sin cortes
    if ip link show "${WG_INTERFACE}" >/dev/null 2>&1; then
        wg syncconf "${WG_INTERFACE}" <(wg-quick strip "${WG_INTERFACE}")
    fi

    log "Peer '${target}' (${pubkey}) eliminado de ${wg_conf} y sincronizado sin cortes."
}

main "$@"
