# Guía de Configuración de Red en Oracle Cloud Infrastructure (OCI)

[Volver al Índice General](../00-indice-general.md)

En Oracle Cloud Infrastructure existen **dos capas independientes de firewall**: el firewall perimetral de red en la consola de OCI (**Security Lists** o **Network Security Groups**) y el firewall dentro del sistema operativo (**`nftables`** en `/etc/nftables.conf`, reemplazando las reglas `iptables` heredadas de OCI). El tráfico solo llega al servicio si **ambas** capas lo permiten.

---

## 1. Reglas de Ingress en la Security List de la VCN (Micro #1 — Gateway VPN)

Ruta en la consola web de OCI:
`Networking -> Virtual Cloud Networks -> <Tu VCN> -> Subnets -> <Tu Public Subnet> -> Security Lists -> Default Security List` (o preferiblemente mediante **Network Security Groups dedicados**, por ejemplo `nsg-vpn` para `51820/udp` y `nsg-web` para `80/tcp` y `443/tcp`, asignados únicamente a la `Primary VNIC` de Micro #1 para aislar las reglas respecto al Nodo ARM).

> [!NOTE]
> **IP Pública `Ephemeral` vs. `Reserved Public IP` en OCI:** Por defecto, OCI asigna una IPv4 pública *Ephemeral* (se mantiene mientras la instancia exista y no se libere). Si necesitas garantizar que tu IPv4 pública no cambie nunca incluso al detener o recrear la máquina, OCI permite crear y asociar una **Reserved Public IP** sin costo adicional dentro de los límites de *Always Free*.

### Matriz exacta de Ingress Rules para Micro #1

| Capa / Módulo | Source Type | Source CIDR | IP Protocol | Destination Port Range | Descripción | Obligatoria |
| :--- | :--- | :--- | :--- | :--- | :--- | :---: |
| Administración | CIDR | `0.0.0.0/0` (o tu IP fija) | TCP | `22` | Acceso SSH inicial a Micro #1 | Sí |
| **Núcleo VPN** | CIDR | `0.0.0.0/0` | **UDP** | **`51820`** | Túnel WireGuard (protocolo UDP, no TCP) | **Sí** |
| Módulo Nginx / `wstunnel` | CIDR | `0.0.0.0/0` | TCP | `80` | Desafío ACME HTTP-01 (`certbot --webroot`) y redirección HTTP->HTTPS | Solo con Nginx |
| Módulo Nginx / `wstunnel` / SSH-443 | CIDR | `0.0.0.0/0` | TCP | `443` | HTTPS, túnel inverso o fallback TCP 443 | Solo con módulo 05 o 06 |
| Tráfico interno VCN | CIDR | `10.0.0.0/16` | All Protocols | All | Comunicación privada interna con Nodo ARM y Micro #2 | Recomendada |

> [!CAUTION]
> **Puertos que NUNCA deben abrirse hacia `0.0.0.0/0` en la Security List de OCI:**
> * `53/udp` y `53/tcp` (Unbound / AdGuard Home solo deben ser accesibles dentro de `wg0`).
> * `3000/tcp` (Panel administrativo de AdGuard Home).
> * `8080/tcp` (`wstunnel` interno detrás de Nginx).
> * `5432/tcp`, `3306/tcp`, `6379/tcp` (Bases de datos en el Nodo ARM).

---

## 2. Reglas de Egress en la Security List de OCI

Por defecto, OCI incluye una regla Egress `0.0.0.0/0 -> All Protocols -> All`. Debe conservarse para que:
* Unbound pueda consultar a los servidores raíz en el puerto `53/udp` y `53/tcp` saliente.
* El tráfico NAT de los clientes VPN pueda salir hacia Internet.
* Certbot pueda comunicarse con Let's Encrypt (`443/tcp` saliente).

---

## 3. Reglas Recomendadas para el Nodo ARM (24 GB) mediante NSG

Para aprovechar el Gateway VPN y cerrar el puerto 22 público en producción sin afectar el acceso inicial a Micro #1, crea un **Network Security Group (NSG)** dedicado para el Nodo ARM:

| Dirección | Source / Destination | Protocolo | Puerto | Propósito |
| :--- | :--- | :--- | :--- | :--- |
| Ingress | `10.0.0.5/32` (IP privada de Micro #1) | TCP | `22` | SSH únicamente a través del Gateway VPN. |
| Ingress | `10.0.0.5/32` (IP privada de Micro #1) | TCP | `5432`, `6379`, etc. | Bases de datos y paneles internos solo vía VPN. |
| Ingress | `0.0.0.0/0` | TCP | `80`, `443` | Solo si las aplicaciones web públicas terminan directamente en el Nodo ARM. |

---

## 4. Desactivación de Source/Destination Check (Solo si se usa ruteo sin NAT hacia la VCN)

* Si utilizas **NAT Masquerade** en Micro #1 (estrategia por defecto de este repositorio), **no** necesitas tocar rutas de la VCN ni desactivar *Skip Source/Destination Check* en la VNIC de Micro #1, porque todo el tráfico hacia el Nodo ARM sale con la IP privada legítima de Micro #1 (`10.0.0.5`).
* Solo si en el futuro deseas enrutar la subred `10.8.0.0/24` directamente dentro de la VCN **sin NAT** (para que el Nodo ARM vea la IP original `10.8.0.2` del cliente), deberás:
  1. Activar *Skip Source/Destination Check* en la VNIC de Micro #1.
  2. Agregar una *Route Rule* en la Route Table de la VCN: destino `10.8.0.0/24 -> Target: Private IP de Micro #1`.

---

## 5. Validación de Conectividad de Red en OCI

Tras abrir `51820/udp` en la Security List y ejecutar los scripts del núcleo:

```bash
# 1. Confirmar nombre de la interfaz WAN en OCI (habitualmente ens3 o enp0s3)
ip -br route show default

# 2. Verificar que nftables está cargado y no quedan reglas REJECT heredadas de OCI
sudo nft list ruleset | grep -q "icmp-host-prohibited" && echo "Revisar REJECT" || echo "Limpio"
sudo nft list table inet filter

# 3. Capturar llegada real de datagramas UDP 51820 desde un cliente externo
sudo tcpdump -ni <WAN_IFACE> udp port 51820 -nn -c 5
```

Si `tcpdump` no muestra paquetes al intentar conectar desde un móvil en 4G/5G, el bloqueo está en la **Security List / NSG de Oracle Cloud** o en la IP/puerto del `Endpoint` del cliente (antes de llegar al firewall del sistema operativo).

---

## Navegación

* Anterior: [01-especificacion-scripts-y-variables.md](./01-especificacion-scripts-y-variables.md)
* Siguiente: [03-hoja-de-ruta-y-auditoria.md](./03-hoja-de-ruta-y-auditoria.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
