# Visión General, Modelo de Amenazas y Alcance

[Volver al Índice General](../00-indice-general.md)

---

## 1. Problema Técnico

Al operar desde redes no confiables (Wi-Fi públicas en aeropuertos, hoteles, cafeterías) o redes con políticas restrictivas (universidades, oficinas corporativas, operadores móviles bajo CGNAT), los dispositivos cliente enfrentan tres limitaciones operativas:

1. **Exposición de metadatos de red:** Incluso bajo HTTPS, el punto de acceso local y el operador observan consultas DNS en texto claro, el campo SNI de la negociación TLS tradicional, direcciones IP de destino, volúmenes de tráfico y horarios de conexión.
2. **Restricciones de puertos y filtrado local:** Redes institucionales o corporativas bloquean puertos de administración estándar (como `22/tcp` para SSH), puertos de bases de datos o determinados dominios mediante filtrado DNS/HTTP.
3. **Exposición innecesaria de infraestructura propia:** Administrar servidores en la nube (VPS) o equipos domésticos (homelab) sin una red privada obliga a exponer puertos críticos (`22/tcp`, `5432/tcp`, paneles administrativos) a Internet público o a depender de servicios de terceros para sortear el CGNAT.

Contratar una VPN comercial no resuelve la confianza de fondo ni provee una red privada controlable para infraestructura propia: únicamente desplaza el punto de observación desde el ISP hacia un tercero cuya infraestructura no es auditable.

---

## 2. Propósito del Proyecto

Este proyecto especifica e implementa una **infraestructura de VPN privada autoalojada, modular y 100% nativa en espacio de kernel Linux**, diseñada para ejecutarse con un presupuesto mínimo de memoria (`~90–130 MB` de RAM en servicios con todos los módulos activos; `~20–30 MB` solo con el núcleo, para un total de `~200–265 MB` incluyendo el sistema operativo base) sobre una microinstancia Always Free de Oracle Cloud Infrastructure (`VM.Standard.E2.1.Micro`, 1 GB RAM) o cualquier VPS Linux equivalente.

El diseño se divide en dos capas desacopladas:

* **Núcleo obligatorio:** WireGuard en kernel Linux (`wg0`) + resolución DNS con Unbound (modo `recursive` con DNSSEC por defecto o `dot` configurable) + firewall, NAT y MSS unificados en **`nftables` puro (`/etc/nftables.conf`)** + ajuste de parámetros de kernel (`sysctl` + Zram).
* **Módulos opcionales nativos (sin Docker):**
  1. **AdGuard Home (binario Go):** Bloqueo global de anuncios/rastreadores y resolución de dominios internos privados (ej. `db.prod.internal`, `panel.internal`), encadenado a Unbound como *upstream*.
  2. **Nginx + Certbot (`--webroot`):** Proxy inverso nativo con TLS 1.3 apuntando a peers dentro de la VPN (alternativa autoalojada a ngrok).
  3. **Fallback TCP 443 (`wstunnel` detrás de Nginx / SSH-443):** Encapsulación de tráfico para atravesar redes estrictas que bloquean tráfico UDP saliente.

---

## 3. Modelo de Amenazas y Límites Reales

Definir con precisión qué protege y qué **no** protege esta arquitectura evita falsas expectativas operacionales.

### Lo que el sistema SÍ resuelve

| Vector / Necesidad | Mecanismo de mitigación |
| :--- | :--- |
| Interceptación en Wi-Fi públicos | Cifrado autenticado ChaCha20-Poly1305 de extremo a extremo desde el cliente hasta el VPS. |
| Registro de consultas DNS por el ISP o router local | Resolución DNS forzada exclusivamente a través del túnel hacia Unbound (`10.8.0.1:53`), sin terceros comerciales. |
| Escaneo activo y enumeración de puertos del servidor VPN | Comportamiento silencioso (*stealth*) de WireGuard: `DROP` sin respuesta ante paquetes UDP sin firma válida de un peer registrado. |
| Ataques de fuerza bruta sobre SSH en servidores de producción | Cierre del puerto `22/tcp` público en servidores de aplicación (ej. instancia ARM 24 GB), permitiendo SSH únicamente desde la subred privada de la VPN o VCN. |
| Exposición pública de bases de datos y paneles internos | Acceso a PostgreSQL, MySQL, Redis, Grafana o Uptime Kuma exclusivamente sobre direccionamiento privado (`10.8.0.0/24` o VCN). |
| Bloqueo de puerto 22 y filtros de red local | Encapsulación del tráfico en UDP 51820 (redes estándar) o encapsulación sobre TCP 443 vía `wstunnel` / SSH-443 (redes estrictas). |
| Acceso remoto a equipos de casa bajo CGNAT | El equipo doméstico inicia la conexión saliente hacia el VPS como peer WireGuard con `PersistentKeepalive = 25`, eliminando la necesidad de abrir puertos en el router. |
| Necesidad de IP fija para listas blancas (whitelisting) | Salida unificada por la IPv4 pública estática de la instancia de Oracle Cloud. |

### Lo que el sistema NO resuelve (expectativas explícitas)

* **No proporciona anonimato frente a autoridades o frente al proveedor cloud:** La dirección IP pública de salida pertenece a Oracle Cloud (o al proveedor VPS elegido) y está asociada a la cuenta del titular.
* **No está diseñado para evadir geobloqueos de plataformas de streaming:** Las direcciones IP de centros de datos (OCI, AWS, GCP) suelen estar clasificadas como tráfico de datacenter por servicios como Netflix, Disney+ o ciertas reglas estrictas de Cloudflare.
* **No sustituye la seguridad de capa de aplicación:** Si un cliente comprometido tiene acceso al túnel, las políticas de mínimo privilegio (claves SSH, autenticación de bases de datos, segmentación por firewall en los servidores destino) siguen siendo obligatorias.

---

## 4. Principios de Ingeniería del Repositorio

1. **Nativo sobre contenedores en hardware restringido:** En una instancia de 1 GB de RAM y 1/8 de OCPU, todos los componentes se despliegan como módulos del kernel o binarios nativos compilados (C, Go, Rust), evitando la sobrecarga de memoria y los conflictos de `iptables` del demonio Docker.
2. **Cero claves privadas de clientes en reposo en el servidor:** Tras generar el perfil y mostrar el código QR efímero en terminal, el script de provisión elimina la clave privada del cliente del servidor. El VPS conserva únicamente `PublicKey` y `PresharedKey`.
3. **Operación sin cortes:** La incorporación y revocación de peers se ejecuta en caliente mediante `wg syncconf` y `wg set`, sin reiniciar `wg-quick@wg0` ni desconectar clientes activos.
4. **Idempotencia y auditabilidad:** Cada script debe ser seguro de re-ejecutar, operar en modo estricto (`set -euo pipefail`) y verificarse mediante una auditoría automatizada (`healthcheck.sh`).

---

## Navegación

* Siguiente: [02-topologia-oci-y-red.md](./02-topologia-oci-y-red.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
