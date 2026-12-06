# kasm_uninstall

**Nombre completo:** `pepesan.kasm.kasm_uninstall` (colección [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Desinstala Kasm Workspaces de forma limpia: detiene y elimina el contenedor
DinD `kasm` (junto con sus redes/volúmenes internos), borra los datos
persistidos y elimina la imagen Docker correspondiente de la caché del host.
Opcionalmente, elimina el certificado real de Let's Encrypt. Permite que el rol
[`kasm`](../kasm/README.es.md) vuelva a ejecutarse como una instalación nueva,
en vez de arreglar a mano por SSH un servidor a medio romper.

También deshabilita y elimina las unidades systemd de recuperación por sesión
instaladas por `kasm_session`.

No hay ningún rol de Galaxy que cubra esto, y el propio `install.sh` de Kasm
no tiene opción `--uninstall` — confirmado haciendo grep directamente sobre
un host real.

## Variables

| Variable | Valor por defecto | Propósito |
|---|---|---|
| `kasm_dir` | `/opt/kasm` | Debe coincidir con la misma variable usada por el rol `kasm` |
| `kasm_uninstall_remove_data` | `true` | Borra `kasm_dir/data` (BD, certs propios de Kasm, marker de instalación, perfiles) |
| `kasm_uninstall_remove_all` | `true` | También elimina `kasm_dir` entero (`compose.yaml`, `init/`) — inofensivo, `kasm` los recrea |
| `kasm_image_tag` | `1.19.0-ls154` | Debe coincidir con la etiqueta usada por el rol `kasm` |
| `kasm_uninstall_remove_image` | `true` | Elimina la imagen Kasm de la caché Docker del host; usa `false` para conservarla |
| `kasm_uninstall_remove_letsencrypt_certs` | `false` | Elimina `/etc/letsencrypt/live/<kasm_domain>` en el host. Desactivado por defecto: fuerza pedir un certificado nuevo en la siguiente instalación, y Let's Encrypt limita esas peticiones por dominio |
| `kasm_domain` | `{{ node_name }}.{{ kasm_base_domain }}` | Solo se lee si `kasm_uninstall_remove_letsencrypt_certs` es true |
| `kasm_uninstall_deregister` | `true` | Solo `agent`: quita el registro del agente de la base de datos del manager (ver abajo). `false` lo omite |
| `kasm_uninstall_manager_host` | primer host de `kasm_manager` | Solo `agent`: host del inventario del manager cuyo contenedor `kasm_db` se usa |
| `kasm_uninstall_agent_hostname` | `kasm_agent_public_hostname`; si no, el nombre del inventario si es un FQDN, o `node_name.kasm_base_domain` (misma regla que `kasm_agent`) | Solo `agent`: nombre con el que se registró el agente; solo letras, dígitos, puntos y guiones |

### Quitar un agente del manager (`agent`)

La UI web de Kasm 1.19 es la única vía verificada para borrar un servidor, y un agente que sigue en marcha se registra de nuevo. Por eso el layout `agent`, una vez retirados sus contenedores, ejecuta en el manager (`delegate_to`, `docker exec kasm_db psql`):

```sql
DELETE FROM server_image_slots WHERE server_id IN (SELECT server_id FROM servers WHERE hostname = '<agente>');
DELETE FROM servers WHERE hostname = '<agente>';
```

Es una edición directa de la base de datos de Kasm, no una llamada a su API, y borra todas las filas con ese nombre de host. Si el servidor aún tiene sesiones, asignaciones o imágenes, PostgreSQL rechaza el borrado (claves foráneas): la ejecución se detiene y no se borra nada. El manager debe estar en el inventario (grupo `kasm_manager`) y ser accesible con `become`; si no, la ejecución se detiene antes de quitar nada. Antes del primer uso en un manager, haz copia de las tablas: `pg_dump -t servers -t server_image_slots`.

## Layouts

`kasm_uninstall_layout` elige qué se elimina:

| Layout | Qué elimina |
|---|---|
| `allinone` (por defecto) | Todo lo descrito arriba: el contenedor `kasm`, sus datos y la imagen en caché. Además elimina `/etc/sysctl.d/99-kasm-userns.conf` (lo escribe el rol `kasm`) y devuelve `kernel.apparmor_restrict_unprivileged_userns` a `1`, el valor por defecto de Ubuntu, cuando ese drop-in existe |
| `manager` | Manager oficial en el host: contenedores de Kasm (`kasm_*`: app, db, proxy…), sus redes Docker, volúmenes de datos (`kasm_db_<versión>`), imágenes de Kasm y `kasm_dir` (`/opt/kasm`, que incluye `current/certs`). Antes detiene los servicios con `kasm_dir/current/bin/stop`. Retira también los restos del host que se listan abajo |
| `agent` | Agente oficial en el host: lo mismo, más los contenedores de sesión (creados desde imágenes con la etiqueta `com.kasmweb.image=true`) y esas imágenes, y los restos del host de abajo |

Restos del host que retiran `manager` y `agent` (todo tolera su ausencia):

- `kasm.service`, `kasm-network-plugin.service` y `kasm-db-firewall.service`: se paran, se deshabilitan y se borran sus ficheros de unidad (`kasm_uninstall_host_units`). `kasm.service` se deshabilita primero para que Kasm no arranque de nuevo cuando vuelva Docker.
- `/usr/local/sbin/kasm-restrict-db-port` (`kasm_uninstall_db_port_helper`), el helper que `kasm_manager` instala para PostgreSQL.
- Las reglas `DROP` del puerto 5432 que ese helper añade en `INPUT` y `DOCKER-USER`, IPv4 e IPv6. Solo se quitan las que coinciden con `--dport 5432 -j DROP`.
- Los plugins de Docker `kasmweb/logger`, `kasmweb/sidecar` y `rclone`, una vez retirados sus contenedores.
- `/var/log/kasm-*`: los logs de instalación (contienen el token de registro del agente) y los directorios de logs de plugins `kasm-logger` y `kasm-sidecar`.

Comprobado en un manager (Kasm 1.19.0), tras una ejecución del rol: sin unidades, sin reglas, sin plugins, sin contenedores ni logs de Kasm, Docker activo. Una segunda ejecución aún no está comprobada. `/etc/letsencrypt` no se comprobó en esa VM porque no tenía certificado TLS.

`manager` y `agent` nunca desinstalan Docker (eso lo hace aparte un playbook
tipo `uninstall_kasm_and_docker.yml`) y nunca tocan `/etc/letsencrypt`: los
certificados se conservan salvo que `kasm_uninstall_remove_letsencrypt_certs`
sea true (entonces define también `kasm_domain` con el nombre del certificado).
Los layouts toleran un nodo donde Docker o Kasm ya no están.

**Antes se comprueban las sesiones activas** (`kasm_uninstall_check_sessions`,
por defecto `true`) y se avisa de ellas: el manager cuenta las filas
`running`, `starting` y `paused` de la tabla `kasms` (con
`kasm_uninstall_db_exec`, por defecto `docker exec kasm_db`); el agente cuenta
los contenedores en marcha cuyo nombre no empieza por `kasm_`. Con
`kasm_uninstall_abort_on_active_sessions: true` se detiene en vez de avisar.

| Variable | Valor por defecto | Propósito |
|---|---|---|
| `kasm_uninstall_layout` | `allinone` | `allinone`, `manager` o `agent` |
| `kasm_uninstall_check_sessions` | `true` | manager/agent: busca sesiones activas y avisa |
| `kasm_uninstall_abort_on_active_sessions` | `false` | manager/agent: falla en vez de avisar si hay sesiones |
| `kasm_uninstall_db_exec` | `docker exec kasm_db` | manager: prefijo que llega a PostgreSQL para la comprobación de sesiones |

En `manager`/`agent`, `kasm_uninstall_remove_data` controla los volúmenes de
datos de Docker, `kasm_uninstall_remove_image` las imágenes de Kasm
(servicios y workspaces) y `kasm_uninstall_remove_all` el directorio
`kasm_dir`. `kasm_image_tag` solo se aplica a `allinone`.

## Idempotencia

Cada task es un `state: absent`, protegido por una comprobación previa de
existencia (`stat` sobre el compose file; listar antes de borrar en
`manager`/`agent`). Ejecutarlo dos veces seguidas no hace nada la segunda vez.

## Ejemplo


Eliminar Kasm y sus datos conservando el certificado de Let's Encrypt, para que reinstalar no gaste uno de los pocos
certificados que se emiten por nombre y semana:

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_uninstall
```

**Esto borra los datos de Kasm del servidor.** Para forzar además un certificado nuevo en la próxima instalación:

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_uninstall
      vars:
        kasm_uninstall_remove_letsencrypt_certs: true
        node_name: kasmdemo
        kasm_base_domain: example.com
```

Desde la línea de comandos, con el playbook que trae la colección (y luego reinstalar desde cero):

```bash
ansible-playbook -i inventory-mi-servidor pepesan.kasm.kasm_uninstall 2>&1 | tee uninstall.log
ansible-playbook -i inventory-mi-servidor pepesan.kasm.site_kasm \
  -e kasm_base_domain=kasm.example.com -e letsencrypt_email=usted@example.com 2>&1 | tee install.log
```
