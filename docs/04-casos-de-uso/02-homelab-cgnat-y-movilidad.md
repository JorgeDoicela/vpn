# Caso de Uso 2: Acceso a Homelab tras CGNAT, IP Fija y Movilidad

[Volver al Índice General](../00-indice-general.md)

Este documento detalla cómo integrar equipos domésticos (homelab o PC personal) a la red privada sin abrir puertos en el router del ISP, cómo aprovechar la IP pública estática de Oracle Cloud para *whitelisting* y cómo operar con seguridad en movilidad.

---

## 1. Acceso Remoto a Equipos Domésticos tras CGNAT

La mayoría de los proveedores de Internet residencial colocan a los clientes detrás de CGNAT (Carrier-Grade NAT), impidiendo abrir puertos entrantes en el router doméstico.

### Cómo lo resuelve WireGuard sin tocar el router

1. El equipo en casa (ej. mini-PC Linux, Raspberry Pi o PC principal) se registra como un peer más en Micro #1 (ej. `10.8.0.10/32`, `fd42:42:42::10/128`).
2. En el perfil del equipo de casa se configura **Split Tunnel** hacia el túnel (`AllowedIPs = 10.8.0.0/24`) y obligatoriamente:
   ```ini
   PersistentKeepalive = 25
   ```
3. Cada 25 segundos, el equipo de casa envía un paquete *keepalive* saliente hacia `Micro #1:51820`, manteniendo abierto el mapeo UDP en el router doméstico y en el CGNAT del operador.
4. Desde cualquier lugar (laptop en viaje o teléfono en 4G/5G conectado a la VPN), se puede acceder al equipo de casa por su IP fija del túnel (`10.8.0.10`):
   * **SSH / SFTP:** `ssh usuario@10.8.0.10`
   * **Escritorio remoto cifrado (RDP / VNC):** Apuntando a `10.8.0.10:3389` o `10.8.0.10:5900` sin exponer jamás esos puertos a Internet.
   * **Sincronización de archivos:** Syncthing o Samba sobre `10.8.0.10`.

> [!IMPORTANT]
> **Comunicación peer-to-peer a través del servidor:** Para que `10.8.0.2` (laptop) pueda alcanzar a `10.8.0.10` (homelab) a través de Micro #1, la cadena `forward` de `/etc/nftables.conf` en Micro #1 debe permitir el reenvío entre peers en la misma interfaz `wg0`:
> ```nft
> iifname $WG_IF oifname $WG_IF ip saddr $WG_NET_V4 ip daddr $WG_NET_V4 accept
> ```
> Esta regla se controla mediante `.env` (`WG_ALLOW_PEER_TO_PEER=true|false`) para poder aislar clientes si se comparten perfiles con terceros.

---

## 2. Wake-on-LAN (WoL) Remoto

Si existe un dispositivo de bajo consumo encendido 24/7 en casa (ej. una Raspberry Pi o mini-PC en `10.8.0.10`) conectado a la VPN:
1. Conectas tu laptop o teléfono a la VPN.
2. Entras por SSH al nodo doméstico (`ssh pi@10.8.0.10`).
3. Envías el paquete mágico de encendido a la MAC de tu PC principal en la LAN doméstica:
   ```bash
   wakeonlan AA:BB:CC:DD:EE:FF
   ```
4. Una vez encendida, tu PC principal levanta automáticamente su servicio WireGuard (`10.8.0.11`) y queda accesible por SSH o RDP.

---

## 3. IP Pública Estática para Whitelisting (Listas Blancas)

Las conexiones residenciales y móviles cambian de dirección IP frecuentemente. La instancia `E2.1.Micro` de Oracle Cloud dispone de una IPv4 pública fija sin costo adicional.

* Al activar el perfil **Full Tunnel** (`AllowedIPs = 0.0.0.0/0, ::/0`), todo el tráfico saliente hacia Internet presenta la IPv4 fija de Micro #1.
* Esto permite registrar esa única IP en firewalls corporativos, paneles de clientes, servidores SSH externos o APIs que exigen listas blancas por IP, sin depender de desde qué red o ciudad te conectes.

---

## 4. Movilidad, Roaming Transparente y Selección de Perfil

WireGuard no asocia la sesión criptográfica a la IP de origen del cliente, sino a su clave pública Curve25519. Al cambiar de Wi-Fi a datos móviles 4G/5G (o entre celdas móviles), el siguiente datagrama autenticado actualiza automáticamente el endpoint en el kernel del servidor sin renegociar el túnel.

| Situación del usuario | Perfil recomendado | Motivo técnico |
| :--- | :--- | :--- |
| Wi-Fi público (aeropuerto, café, hotel) | **Full Tunnel** | Cifra el 100% del tráfico y fuerza DNS por Unbound/AdGuard. |
| Red con filtros locales / puerto 22 bloqueado (UDP abierto) | **Full Tunnel** | Oculta destinos, puertos y consultas DNS al firewall local. |
| Red estricta (UDP bloqueado, solo TCP 443) | **Fallback `wstunnel` + Full Tunnel (MTU 1280)** | Encapsula WireGuard sobre WebSocket/TLS 443. |
| Trabajo diario desde red confiable (acceso a OCI ARM y homelab) | **Split Tunnel** | Evita el límite de 50 Mbps de la microinstancia para tráfico general mientras mantiene acceso a `10.8.0.0/24` y `10.0.0.0/16`. |
| Teléfono móvil en 4G/5G con AdGuard Home activo | **Full Tunnel** | Bloqueo global de anuncios/trackers en todas las apps del sistema. |

---

## Navegación

* Anterior: [01-acceso-servidores-y-cierre-ssh.md](./01-acceso-servidores-y-cierre-ssh.md)
* Siguiente: [01-especificacion-scripts-y-variables.md](../05-plan-implementacion-y-operacion/01-especificacion-scripts-y-variables.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
