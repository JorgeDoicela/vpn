# WireGuard en Espacio de Kernel Linux

[Volver al Índice General](../00-indice-general.md)

Este documento define la especificación técnica de la interfaz `wg0`, las propiedades criptográficas del túnel, el enrutamiento Dual-Stack IPv4/IPv6 y el ciclo de vida seguro de peers sin interrupciones. Corresponde a los scripts `scripts/core/02-install-wireguard.sh`, `scripts/ops/peer-add.sh` y `scripts/ops/peer-revoke.sh`.

---

## 1. Propiedades Criptográficas y Comportamiento Silencioso

WireGuard opera íntegramente en espacio de kernel Linux (integrado desde kernel 5.6) con primitivas criptográficas fijas y versionadas bajo el patrón **Noise_IKpsk2**:

| Función | Primitiva | Propósito técnico |
| :--- | :--- | :--- |
| Intercambio de claves | `Curve25519` (ECDH) | Autenticación mutua de peers en 1-RTT. |
| Resistencia post-cuántica adicional | `PresharedKey` (256 bits) | Secreto simétrico opcional por peer para mitigar ataques *harvest now, decrypt later*. |
| Cifrado autenticado (AEAD) | `ChaCha20-Poly1305` | Confidencialidad e integridad por paquete con alto rendimiento en CPU sin AES-NI (incluyendo ARM y microinstancias). |
| Hashing y derivación | `BLAKE2s` + `HKDF` | Derivación de claves efímeras de sesión con rotación automática cada 120 segundos (`REKEY_AFTER_TIME`) y rechazo a los 180 segundos (`REJECT_AFTER_TIME`). |
| Protección anti-replay | `TAI64N` | Marca temporal monotónica en el mensaje de inicio de handshake. |

### Flujo de Handshake y Comportamiento Stealth

```mermaid
sequenceDiagram
    participant Scan as Escaner Externo (No Autorizado)
    participant Peer as Peer Autorizado (Laptop / Movil)
    participant Kernel as Kernel Linux (WireGuard UDP :51820)

    Scan->>Kernel: Sonda UDP aleatoria al puerto 51820
    Note over Kernel: Firma invalida o clave desconocida -> DROP silencioso (0 bytes de respuesta)

    Peer->>Kernel: Handshake Initiation (Curve25519 + TAI64N + MAC)
    Note over Kernel: Verifica clave publica en Cryptokey Routing y timestamp anti-replay
    Kernel-->>Peer: Handshake Response (Claves efimeras de sesion)
    Peer->>Kernel: Paquetes IP encapsulados en ChaCha20-Poly1305
    Kernel-->>Peer: Respuestas cifradas (Rotacion automatica cada 120 s)
```

---

## 2. Generación de Claves y Permisos Estrictos

Todas las claves privadas se generan bajo una subshell con `umask 077` dentro de `/etc/wireguard/keys/` (directorio con permisos `0700`, propietario `root:root`), garantizando que ningún archivo nazca con permisos de lectura para otros usuarios (`0600` estricto desde su creación):

```bash
install -d -m 700 /etc/wireguard/keys
bash -c 'umask 077
  wg genkey | tee /etc/wireguard/keys/server.key | wg pubkey > /etc/wireguard/keys/server.pub
'
```

> [!CAUTION]
> **Política de no persistencia de claves privadas de clientes:** Cuando `peer-add.sh` genera un nuevo peer, crea la clave privada del cliente temporalmente en memoria o en un archivo `0600` en `/tmp` / `mktemp`, renderiza el perfil y el código QR efímero en consola (`qrencode -t ansiutf8`), y **elimina de inmediato la clave privada del cliente** (`shred -u` o `rm -f`). El servidor solo conserva `PublicKey` y `PresharedKey` en `/etc/wireguard/wg0.conf`.

---

## 3. Especificación de `/etc/wireguard/wg0.conf`

Se aplican dos principios de diseño respecto a configuraciones genéricas:
1. **Sin `PostUp` ni `PostDown` en `wg0.conf`:** El filtrado (`input`/`forward`), el enmascaramiento NAT (`masquerade`) y el ajuste de MSS (`tcp option maxseg size set rt mtu`) se declaran de forma atómica y persistente en `/etc/nftables.conf` (ver [01-hardening-sistema-y-oci.md](./01-hardening-sistema-y-oci.md)). Esto mantiene `wg0.conf` limpio, desacoplado del firewall y libre de reglas huérfanas.
2. **Soporte IPv6 explícito y coherente:** La dirección ULA `fd42:42:42::1/64` se mantiene en `dual-stack` y `block-leaks`, y las reglas de enrutamiento/NAT IPv6 en `nftables` se habilitan únicamente en modo `dual-stack`.

### Plantilla limpia de `/etc/wireguard/wg0.conf` (`dual-stack` o `block-leaks`)

```ini
# /etc/wireguard/wg0.conf — Permisos obligatorios: chmod 600
[Interface]
Address = 10.8.0.1/24, fd42:42:42::1/64
ListenPort = 51820
PrivateKey = <CONTENIDO_DE_server.key>
MTU = 1420
SaveConfig = false

# NAT (masquerade) y TCP MSS Clamping gestionados declarativamente en /etc/nftables.conf

# Ejemplo de Peer (gestionado por peer-add.sh / peer-revoke.sh)
# [Peer]
# # peer: laptop-principal
# PublicKey = <PUBLIC_KEY>
# PresharedKey = <PRESHARED_KEY>
# AllowedIPs = 10.8.0.2/32, fd42:42:42::2/128
```

### Variante para VPS solo-IPv4 con bloqueo de fugas IPv6 (`WG_IPV6_MODE=block-leaks`)

En instancias de OCI o VPS sin conectividad IPv6 pública asignada en la VCN:
* Se mantiene `Address = 10.8.0.1/24, fd42:42:42::1/64` en el servidor y `AllowedIPs = 0.0.0.0/0, ::/0` en los clientes Full Tunnel.
* `/etc/nftables.conf` omite la regla `forward` IPv6 y la tabla `ip6 nat`, descartando de forma controlada en `forward` (política `drop`) cualquier intento de tráfico IPv6 del cliente para evitar fugas hacia el ISP local, mientras el tráfico IPv4 sale normalmente por NAT.
* Si `WG_IPV6_MODE=disabled`, se omite `fd42:42:42::1/64` de `Address` y `::/0` de `AllowedIPs`.

### Justificación de `MTU = 1420` y `tcp option maxseg size set rt mtu`

* Sobrecarga de encabezados de WireGuard: 60 bytes sobre transporte IPv4 (20 IPv4 + 8 UDP + 32 WireGuard) y 80 bytes sobre transporte IPv6 (40 IPv6 + 8 UDP + 32 WireGuard).
* `1500 - 80 = 1420` bytes garantiza compatibilidad tanto sobre transporte IPv4 como IPv6 sin fragmentación.
* En redes móviles bajo CGNAT o enlaces PPPoE (MTU de enlace 1492 o menor), la regla `tcp flags syn tcp option maxseg size set rt mtu` en `nftables` ajusta el MSS en paquetes `SYN` para prevenir *Path MTU Blackholes* (conexiones HTTPS o SSH que se congelan al transferir bloques grandes). Si el cliente sigue presentando bloqueos en una red móvil específica, se reduce `MTU = 1280` en el perfil del cliente.

---

## 4. Perfiles de Cliente: Full Tunnel vs. Split Tunnel

El campo `Endpoint` se genera de forma dinámica mediante la variable `WG_ENDPOINT` de `.env`: si se configura un dominio personalizado (ej. `vpn.tudominio.com`), se escribe ese FQDN; si se deja en `auto` (o vacío), `peer-add.sh` resuelve automáticamente la IPv4 pública del servidor, permitiendo operar con o sin dominio.

### Perfil Full Tunnel (Privacidad total y bypass de bloqueos locales)

```ini
[Interface]
PrivateKey = <CLAVE_PRIVADA_CLIENTE>
Address = 10.8.0.2/32, fd42:42:42::2/128
DNS = 10.8.0.1
MTU = 1420

[Peer]
PublicKey = <CONTENIDO_DE_server.pub>
PresharedKey = <CLAVE_PSK_PEER>
Endpoint = <IP_O_DOMINIO_VPS>:51820
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
```

### Perfil Split Tunnel (Solo acceso a VPN + VCN de Oracle + DNS privado)

```ini
[Interface]
PrivateKey = <CLAVE_PRIVADA_CLIENTE>
Address = 10.8.0.2/32, fd42:42:42::2/128
DNS = 10.8.0.1
MTU = 1420

[Peer]
PublicKey = <CONTENIDO_DE_server.pub>
PresharedKey = <CLAVE_PSK_PEER>
Endpoint = <IP_O_DOMINIO_VPS>:51820
# Solo subred del túnel y subred interna de la VCN OCI (ajustar según CIDR real de la VCN)
AllowedIPs = 10.8.0.0/24, 10.0.0.0/16
PersistentKeepalive = 25
```

| Perfil | Cuándo utilizarlo |
| :--- | :--- |
| **Full Tunnel** (`0.0.0.0/0, ::/0`) | Wi-Fi públicos, redes con filtros/bloqueos locales, navegación con bloqueo global de anuncios (AdGuard), o cuando se requiere salir con la IP fija de OCI para whitelisting. |
| **Split Tunnel** (`10.8.0.0/24, 10.0.0.0/16`) | Administración diaria desde una red confiable cuando solo se necesita entrar por SSH al servidor ARM, consultar bases de datos internas o acceder al homelab sin desviar descargas pesadas ni videollamadas por el límite de 50 Mbps de la microinstancia. |

---

## 5. Operación en Caliente Sin Cortes

Para agregar o revocar un peer sin reiniciar `wg-quick@wg0` ni desconectar clientes activos:

```bash
# Revocar un peer comprometido inmediatamente en memoria del kernel
sudo wg set wg0 peer <CLAVE_PUBLICA_COMPROMETIDA> remove

# Sincronizar cambios persistentes de wg0.conf sin cortes (evitando doble sudo en subshell)
sudo bash -c 'wg syncconf wg0 <(wg-quick strip wg0)'
```

> [!NOTE]
> Se utiliza `sudo bash -c 'wg syncconf wg0 <(wg-quick strip wg0)'` en lugar de `sudo wg syncconf wg0 <(sudo wg-quick strip wg0)` para evitar fallos de sustitución de procesos cuando `sudo` exige contraseña o tiene habilitado `Defaults use_pty`.

---

## Navegación

* Anterior: [01-hardening-sistema-y-oci.md](./01-hardening-sistema-y-oci.md)
* Siguiente: [03-resolucion-dns-unbound.md](./03-resolucion-dns-unbound.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
