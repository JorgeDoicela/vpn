# Resolución DNS Privada con Unbound (Recursivo / DoT)

[Volver al Índice General](../00-indice-general.md)

Este documento especifica la configuración de Unbound como resolver DNS privado con validación DNSSEC y soporte configurable entre modo **recursivo puro** (`UNBOUND_MODE=recursive`, por defecto) y modo **DNS-over-TLS** (`UNBOUND_MODE=dot`), diseñado para erradicar fugas DNS hacia el ISP y operar sin condiciones de carrera durante el arranque del servidor. Corresponde al script `scripts/core/03-install-unbound.sh`.

---

## 1. Rol Arquitectónico y Modos de Unbound

Unbound soporta dos modos de resolución upstream configurables desde `.env`:

| Variable `UNBOUND_MODE` | Comportamiento | Cuándo usarlo |
| :--- | :--- | :--- |
| **`recursive`** *(por defecto)* | Consulta de forma iterativa directamente a los servidores raíz de IANA (`root-hints`), TLD y autoritativos con `qname-minimisation` y DNSSEC. | Máxima soberanía y privacidad: cero dependencias de proveedores DNS externos. |
| **`dot`** *(DNS-over-TLS)* | Reenvía consultas cifradas sobre TLS (puerto `853`) verificando certificado contra `/etc/ssl/certs/ca-certificates.crt` hacia los *upstreams* definidos en `UNBOUND_DOT_UPSTREAMS` (ej. Quad9 o Cloudflare). | Menor latencia en consultas no cacheadas si el operador acepta delegar la resolución a un proveedor DoT. |

Adicionalmente, el puerto de escucha se adapta según si se instala el módulo opcional de AdGuard Home:

| Topología | Escucha de Unbound | Consumidor directo |
| :--- | :--- | :--- |
| **Núcleo (sin AdGuard)** | `127.0.0.1:53`, `10.8.0.1:53` (y `fd42:42:42::1:53` en Dual-Stack) | Peers de WireGuard directamente. |
| **Encadenado (con AdGuard)** | `127.0.0.1:5335` únicamente | AdGuard Home (`10.8.0.1:53`) como único *upstream*. |

---

## 2. Configuración Endurecida (`/etc/unbound/unbound.conf.d/wireguard.conf`)

Paquetes requeridos en Ubuntu 24.04 LTS y Debian 12/13: `unbound`, `dns-root-data`, `ca-certificates`.

```yaml
# /etc/unbound/unbound.conf.d/wireguard.conf
server:
    # Escuchar únicamente en loopback y en la interfaz interna del túnel VPN
    interface: 127.0.0.1
    interface: 10.8.0.1
    interface: fd42:42:42::1
    port: 53

    # Evitar fallo de arranque si unbound inicia antes de que wg0 levante su IP
    ip-freebind: yes

    do-ip4: yes
    do-ip6: yes
    do-udp: yes
    do-tcp: yes

    # Control de acceso estricto: rechazar cualquier consulta externa al host y al túnel
    access-control: 127.0.0.0/8 allow
    access-control: ::1/128 allow
    access-control: 10.8.0.0/24 allow
    access-control: fd42:42:42::/64 allow
    access-control: 0.0.0.0/0 refuse
    access-control: ::/0 refuse

    # Privacidad, minimización de consultas y endurecimiento DNSSEC
    root-hints: "/usr/share/dns/root.hints"
    qname-minimisation: yes
    hide-identity: yes
    hide-version: yes
    harden-glue: yes
    harden-dnssec-stripped: yes
    harden-below-nxdomain: yes
    use-caps-for-id: no
    prefetch: yes

    # Defensa contra DNS Rebinding (impedir que dominios públicos resuelvan a IPs privadas)
    private-address: 10.0.0.0/8
    private-address: 172.16.0.0/12
    private-address: 192.168.0.0/16
    private-address: 169.254.0.0/16
    private-address: fd00::/8
    private-address: fe80::/10

    # Presupuesto acotado de memoria para instancias de 1 GB RAM
    num-threads: 1
    msg-cache-size: 8m
    rrset-cache-size: 16m
    so-rcvbuf: 1m
```

### Bloque adicional cuando `UNBOUND_MODE=dot`

Cuando se selecciona `UNBOUND_MODE=dot` en `.env`, el script añade dentro de `server:` el almacén de certificados TLS (`tls-cert-bundle: "/etc/ssl/certs/ca-certificates.crt"`) y la zona de reenvío cifrado al final de `wireguard.conf`:

```yaml
forward-zone:
    name: "."
    forward-tls-upstream: yes
    forward-addr: 9.9.9.9@853#dns.quad9.net
    forward-addr: 149.112.112.112@853#dns.quad9.net
```

> [!NOTE]
> **VPS solo-IPv4 (`WG_IPV6_MODE=block-leaks` o `disabled`):** Si la instancia no tiene conectividad IPv6 pública saliente hacia Internet, establecer `do-ip6: no` en `wireguard.conf` para evitar que Unbound intente consultas recursivas salientes sobre IPv6 sin ruta (lo que introduciría latencia adicional antes de hacer fallback a IPv4).

---

## 3. Prevención de Condición de Carrera, Ciclo `systemd` y Hardening

Para evitar que Unbound falle en el arranque si `wg0` aún no ha levantado `10.8.0.1`, se utiliza **`ip-freebind: yes`** en `wireguard.conf` (permite hacer `bind` a una IP que aún no existe en la interfaz).

> [!CAUTION]
> **Por qué NO usar `After=wg-quick@wg0.service` en `unbound.service`:** En Ubuntu/Debian, `wg-quick@.service` ordena `After=nss-lookup.target`, mientras que `unbound.service` ordena `Before=nss-lookup.target`. Si se añade `After=wg-quick@wg0.service` en el *drop-in* de Unbound, `systemd` detecta un ciclo circular (`nss-lookup.target -> unbound -> wg-quick@wg0 -> nss-lookup.target`) y elimina el arranque de `wg-quick@wg0`. La solución correcta es depender únicamente de `ip-freebind: yes`.

Archivo objetivo: `/etc/systemd/system/unbound.service.d/wireguard.conf`

```ini
[Unit]
After=network-online.target

[Service]
NoNewPrivileges=true
PrivateTmp=true
```

Aplicación:

```bash
sudo systemctl daemon-reload
sudo unbound-checkconf
sudo systemctl enable --now unbound
```

---

## 4. Compatibilidad con `systemd-resolved` en Ubuntu 24.04 LTS

En Ubuntu 24.04 LTS, `systemd-resolved` escucha por defecto en `127.0.0.53:53` (stub listener). Esto **no** colisiona con `127.0.0.1:53` ni con `10.8.0.1:53`, siempre y cuando ningún otro archivo en `/etc/unbound/unbound.conf.d/` declare `interface: 0.0.0.0` o `interface: ::0`.

> [!WARNING]
> **Verificación obligatoria de socket:** Si Unbound llegase a enlazarse en `0.0.0.0:53`, además de chocar con `systemd-resolved`, expondría un resolver recursivo abierto hacia Internet (vector de ataques de amplificación DNS). La validación en `healthcheck.sh` debe verificar explícitamente la salida de `ss -ulnp` y fallar si detecta `0.0.0.0:53` o `[::]:53`.

---

## 5. Verificación Operativa

```bash
# 1. Validar sintaxis de configuración
sudo unbound-checkconf

# 2. Confirmar que el puerto 53 solo escucha en loopback y en la IP de wg0 (nunca 0.0.0.0)
sudo ss -ulnp | grep ':53'
sudo ss -tlnp | grep ':53'

# 3. Probar resolución y validación DNSSEC desde el propio servidor
dig +dnssec example.com @10.8.0.1

# 4. Probar rechazo de firmas DNSSEC inválidas (debe devolver SERVFAIL)
dig sigfail.verteiltesysteme.net @10.8.0.1
```

---

## Navegación

* Anterior: [02-wireguard-kernel.md](./02-wireguard-kernel.md)
* Siguiente: [01-adguard-home-y-dns-interno.md](../03-modulos-opcionales/01-adguard-home-y-dns-interno.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
