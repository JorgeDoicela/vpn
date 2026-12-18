# Caso de Uso 1: Cierre de SSH Público y Acceso Privado a Servidores y Bases de Datos

[Volver al Índice General](../00-indice-general.md)

Este documento describe cómo utilizar la Micro #1 (Gateway VPN) como único punto de entrada privado hacia el servidor principal de producción (instancia ARM `VM.Standard.A1.Flex` de 24 GB RAM) y la Micro #2, eliminando la exposición a Internet de SSH, bases de datos y paneles administrativos.

---

## 1. Arquitectura de Acceso Privado vía VCN de OCI

Al residir la Micro #1 (`10.0.0.5` en la VCN) y el Nodo ARM (`10.0.0.10` en la VCN) dentro de la misma Virtual Cloud Network de Oracle Cloud, el tráfico desde un peer de WireGuard (`10.8.0.2`) atraviesa el túnel cifrado hasta Micro #1 y salta por la red interna de la VCN (480 Mbps) hacia el Nodo ARM.

### Dos formas de enrutar hacia el Nodo ARM

| Estrategia | Cómo opera | Ventaja principal |
| :--- | :--- | :--- |
| **A. Salto VCN con NAT en Micro #1 (más simple)** | El peer accede a `10.0.0.10`; Micro #1 aplica `MASQUERADE` sobre la salida hacia la VCN, por lo que el Nodo ARM ve la conexión originada desde `10.0.0.5` (IP privada de Micro #1). | No requiere instalar WireGuard ni añadir rutas estáticas en el Nodo ARM. |
| **B. Nodo ARM como peer WireGuard** | El Nodo ARM tiene su propio cliente WireGuard (`10.8.0.20/32`) conectado a Micro #1. | Funciona de forma idéntica para servidores en otras nubes (AWS, Hetzner, DigitalOcean) fuera de la VCN de OCI. |

---

## 2. Cierre del Puerto 22 (SSH) en el Nodo de Producción (Opcional)

> [!NOTE]
> **Paso opcional:** Cerrar el puerto `22/tcp` público en el Nodo ARM es una medida de endurecimiento adicional, **no un requisito** para usar la VPN. Si prefieres mantener `22/tcp` abierto como respaldo administrativo (con `PasswordAuthentication no` y claves SSH Ed25519), puedes omitir esta sección y utilizar igualmente la VPN para acceder de forma privada a bases de datos (Sección 3) y paneles internos (Sección 4).

> [!CAUTION]
> **Regla de no bloqueo (si decides cerrarlo):** Nunca cierres el puerto `22/tcp` público en el Nodo ARM sin haber probado previamente en una **segunda terminal activa** que puedes entrar por SSH a través del túnel VPN (`ssh usuario@10.0.0.10` con WireGuard encendido).

### Paso 1: En el firewall del Nodo ARM (UFW)

```bash
# Permitir SSH únicamente desde la IP privada de Micro #1 en la VCN
sudo ufw allow from 10.0.0.5 to any port 22 proto tcp comment 'SSH solo desde Gateway VPN'

# Verificar que la nueva regla aparece antes de eliminar la regla pública
sudo ufw status numbered

# Eliminar la regla pública 22/tcp (reemplazar <N> por el número real)
sudo ufw delete <N>
```

### Paso 2: En Oracle Cloud Security List del Nodo ARM

* Si el Nodo ARM tiene su propia subred o Network Security Group (NSG), eliminar la regla Ingress `0.0.0.0/0 -> TCP 22` y restringir `TCP 22` exclusivamente al CIDR de la VCN (`10.0.0.0/16`) o a `10.0.0.5/32`.
* Resultado: Los escáneres masivos y ataques de fuerza bruta sobre el puerto 22 del servidor de producción desaparecen por completo.

### Configuración recomendada en `~/.ssh/config` del equipo cliente

```sshconfig
Host oci-vpn
    HostName 10.8.0.1
    User ubuntu
    IdentityFile ~/.ssh/id_ed25519

Host oci-prod-arm
    HostName 10.0.0.10
    User ubuntu
    IdentityFile ~/.ssh/id_ed25519
    # Acceso directo cuando el túnel WireGuard está activo
```

> [!NOTE]
> **Acceso sin WireGuard desde redes que bloquean el puerto `22/tcp`:** Si activaste el multiplexor `--nginx-stream` en Micro #1 (ver [03-fallback-redes-estrictas.md](../03-modulos-opcionales/03-fallback-redes-estrictas.md)), puedes añadir `Port 443` y `HostName vpn.tudominio.com` en `oci-vpn`, y `ProxyJump oci-vpn` en `oci-prod-arm` (o en cualquier VPS externo) para saltar por el puerto `443/tcp` manteniendo todas las llaves privadas únicamente en tu equipo local.

---

## 3. Acceso Privado a Bases de Datos (PostgreSQL, MySQL, Redis)

Ninguna base de datos debe exponer sus puertos (`5432`, `3306`, `6379`) a `0.0.0.0` en Internet. Con la VPN activa, los clientes locales (DBeaver, DataGrip, `psql`, `redis-cli`) se conectan directamente por red privada:

1. **En el Nodo ARM:** Configurar el servicio de base de datos para escuchar únicamente en su IP privada de la VCN (`10.0.0.10`) o en loopback (usando port-forwarding SSH por la VPN).
2. **En el firewall del Nodo ARM:**
   ```bash
   # Ejemplo: permitir PostgreSQL solo desde el Gateway VPN (Micro #1)
   sudo ufw allow from 10.0.0.5 to any port 5432 proto tcp comment 'PostgreSQL solo via VPN'
   ```
3. **Desde tu estación de trabajo (con WireGuard activo):**
   ```bash
   psql -h 10.0.0.10 -p 5432 -U appuser -d produccion
   # O usando el dominio interno de AdGuard Home:
   psql -h db.prod.internal -p 5432 -U appuser -d produccion
   ```

---

## 4. Paneles Administrativos Invisibles a Internet

Herramientas internas como **Grafana**, **Uptime Kuma**, **Beszel**, **Portainer** o paneles propios de administración no necesitan certificados públicos ni exposición externa:

* Se enlazan únicamente a la IP privada de la VCN (en Micro #2 o Nodo ARM) o a la IP de WireGuard (`10.8.0.x`).
* El firewall del host destino permite sus puertos solo desde `10.0.0.5` (Micro #1).
* Con el módulo de AdGuard Home activo, se accede desde el navegador usando nombres internos limpios (`http://uptime.internal:3001`, `http://grafana.internal:3000`) únicamente cuando la VPN está encendida.

---

## Navegación

* Anterior: [03-fallback-redes-estrictas.md](../03-modulos-opcionales/03-fallback-redes-estrictas.md)
* Siguiente: [02-homelab-cgnat-y-movilidad.md](./02-homelab-cgnat-y-movilidad.md)
* Índice: [00-indice-general.md](../00-indice-general.md)
