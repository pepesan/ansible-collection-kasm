# kasm_group

**Nombre completo:** `pepesan.kasm.kasm_group` (colección [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Configura de forma idempotente los ajustes a nivel de grupo de Kasm —
keepalive de sesión y bastionado (portapapeles/descargas/subidas/impresión)
— para un grupo dado. Extraído de lo que antes era un único script
"configura todo tras instalar", para poder ejecutarse contra cualquier
grupo, repetirse con seguridad, y reportar el estado changed/unchanged real
por ajuste.

No cubierto por ningún rol de Galaxy. El grupo se gestiona con la API de
Kasm: `get_groups` y `create_group` (pública), y las asignaciones de workspaces
con `get_images_group` y `add_images_group` (la API de administración, la misma
que usa la UI web, que acepta la API key persistente). Los ajustes de grupo son
la excepción: son overrides por grupo guardados en `group_settings` y ningún
endpoint público aceptó un payload (el `update_setting` público rechaza todos
los probados), así que siguen escribiendo en Postgres de Kasm mediante
`kasm_db_exec`.

## Idempotencia

El grupo se busca con `get_groups` y solo se crea si falta. Una asignación de
workspace se añade solo si `get_images_group` no la lista, porque
`add_images_group` duplica la fila si se llama dos veces. El valor actual de
cada ajuste se lee primero; el UPSERT de un ajuste concreto solo se ejecuta
cuando difiere del valor deseado. Una segunda ejecución contra un grupo ya
configurado no reporta cambios.

Kasm comprueba la prioridad del grupo: un segundo grupo con la misma prioridad
se rechaza. Con `kasm_group_priority` vacío el rol toma el siguiente valor libre
(uno más que la prioridad más alta de los grupos personalizados, o 100 si no hay
ninguno). Si la creación se rechaza, la ejecución se detiene con el mensaje de
Kasm.

## Ciclo de vida del grupo: crear, nunca borrar

`kasm_group_state: present` (el único valor soportado) crea el grupo si no
existe todavía, y luego aplica los ajustes. No hay `absent`: borrar un
grupo de Kasm **no está implementado** a propósito, porque:

- El esquema de la tabla `groups` de Kasm más allá de `name`/`group_id`/`priority`
  no se ha verificado contra una instancia real, así que un `DELETE` podría
  dejar filas huérfanas en `group_users`/`group_permissions`.
- Un error tipográfico en `kasm_group_name` (ej. apuntar por error a
  `"All Users"`) podría borrar un grupo integrado del que el propio Kasm
  depende, sin posibilidad de deshacerlo.

Si necesitas borrar un grupo, hazlo desde el panel de administración de Kasm.

## Variables

| Variable | Valor por defecto | Propósito |
|---|---|---|
| `kasm_group_name` | `All Users` | Grupo objetivo; reejecuta el rol con otro valor para configurar otro grupo |
| `kasm_group_state` | `present` | Solo se soporta `present` (ver arriba) |
| `kasm_group_priority` | `""` (siguiente libre) | Prioridad de un grupo nuevo. Kasm exige que sea única; vacío toma una por encima de la más alta de los grupos personalizados, o `100` si no hay ninguno |
| `kasm_group_workspace_names` | `[]` | Nombres visibles de workspace (`images.friendly_name`) a asignar al grupo; cada uno debe existir y ser único. Lista vacía no cambia las asignaciones |
| `kasm_url` | `https://127.0.0.1:443` | URL base de Kasm para las llamadas a la API |
| `kasm_group_api_key_file` | `{{ kasm_dir }}/.kasm_api_key.json` | API key persistente que deja `kasm_workspace` |
| `kasm_group_keepalive_seconds` | `3600` | Timeout de keepalive de sesión |
| `kasm_group_keepalive_action` | `pause` | `pause` o `delete` cuando expira el keepalive |
| `kasm_group_allow_clipboard_down` / `_up` / `_seamless` | `false` | Bastionado de portapapeles |
| `kasm_group_allow_downloads` / `_uploads` / `_printing` | `false` | Bastionado de ficheros/impresión |
| `kasm_db_exec` | `docker exec kasm docker exec kasm_db` | Prefijo de comando que llega al contenedor PostgreSQL de Kasm. El valor por defecto es la instalación todo-en-uno (rol `kasm`); para la instalación oficial en el host (manager) usa `docker exec kasm_db` |

El modo de pruning de imágenes (`prune_images_mode`) es a nivel de
servidor, no de grupo, y se queda como tarea propia en
[`kasm`](../kasm/README.es.md) en vez de vivir aquí.

## Ejemplo


Mantener vivas durante una semana las sesiones del grupo `Instructors` y permitir imprimir:

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_group
      vars:
        kasm_group_name: "Instructors"
        kasm_group_keepalive_seconds: 604800
        kasm_group_allow_printing: true
```

Dos políticas en un mismo play, una restrictiva para los alumnos y otra abierta para el profesorado (cada ejecución solo cambia
los ajustes cuyo valor difiere, así que repetirlo no cambia nada):

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_group
      vars:
        kasm_group_name: "All Users"
        kasm_group_keepalive_seconds: 3600
        kasm_group_keepalive_action: delete       # libera los recursos de las sesiones inactivas
    - role: pepesan.kasm.kasm_group
      vars:
        kasm_group_name: "Instructors"
        kasm_group_allow_clipboard_down: true
        kasm_group_allow_clipboard_up: true
        kasm_group_allow_downloads: true
        kasm_group_allow_uploads: true
```

Compruebe lo aplicado (en el servidor, solo lectura):

```bash
docker exec kasm docker exec kasm_db psql -U kasmapp -d kasm \
  -c "SELECT g.name, gs.name, gs.value FROM group_settings gs JOIN groups g USING (group_id) ORDER BY 1,2;"
```
