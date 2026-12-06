# kasm_workspace

**Nombre completo:** `pepesan.kasm.kasm_workspace` (colección [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Crea o borra un workspace de Kasm (una imagen registrada), elegido vía
`kasm_workspace_state: present|absent`. Requiere que Kasm ya esté instalado
(ejecutar antes [`kasm`](../kasm/README.es.md)).

No cubierto por ningún rol ni collection de Galaxy. La API pública de Kasm
cubre el ciclo de vida de un workspace: creación (`create_image`), existencia
y lecturas (`get_images`), actualización (`update_image`), borrado
(`delete_image`), sesiones (`get_kasms`, `destroy_kasm`), zonas (`get_zones`)
y Session Staging (`get_staging_configs`, `create_staging_config`,
`update_staging_config`). La API key persistente la crea el rol [`kasm_api_key`](../kasm_api_key/README.es.md),
que `kasm_workspace` ejecuta primero; es el único SQL que queda en la ruta de la API.
Si falta el fichero de clave, ese paso lo vuelve a crear antes de crear el workspace, así que el rol no se detiene con el mensaje de guía. Ese mensaje solo aparece al ejecutar `create_workspace.sh` directamente.
Los scripts se mantienen como bash envueltos por el rol en vez de tasks
`ansible.builtin.uri`: el parseo de respuestas es demasiado complejo para que
eso simplifique algo.

## Grupos de variables

Las variables se agrupan por lo que configuran, no solo alfabéticamente:

- **Imagen por defecto** (solo al crear): `kasm_workspace_default_image` = `pepesan/core-ubuntu-resolute:1.20`, un escritorio core de Kasm (Ubuntu 26.04, XFCE) construido desde [`pepesan/workspaces-core-images`](https://github.com/pepesan/workspaces-core-images). Con ella, `kasm_workspace_name` vale `Core Ubuntu Resolute` por defecto; con una imagen propia el nombre es obligatorio. Al borrar (`absent`) la imagen nunca se rellena sola: indique `kasm_workspace_image` o `kasm_workspace_clean_all`.
- **Núcleo del workspace**: `kasm_workspace_image`, `_name`, `_desc`, `_cores`,
  `_memory_gb`, `_privileged`, `_gpu_count`, `_session_time_limit`,
  `_category`, `_enabled`.
  Si `_privileged` es `true` y `_gpu_count` es `0`, el rol enmascara
  `/dev/dri/renderD128` con `/dev/null`: los contenedores privilegiados ven los
  dispositivos del host aunque no soliciten GPU y KasmVNC puede bloquearse durante
  el arranque. El enmascarado no se aplica a workspaces que solicitan una GPU.
  **Importante para imágenes DinD (Docker-in-Docker):** Si la imagen ejecuta su
  propio daemon Docker interno (`dockerd`), DEBE configurarse
  `kasm_workspace_privileged: true`. Sin este parámetro, el montaje de
  `/sys/kernel/security` y el arranque de `dockerd` fallan (`permission denied`).
- **`_profile`** — el directorio home persistente del workspace:
  `kasm_workspace_profile_path`. Debe contener `{username}` o `{user_id}`;
  vacío desactiva la persistencia.
- **`_group`** — Session Staging a nivel de zona/grupo (precalienta sesiones
  de antemano): `kasm_workspace_group_staging_enabled`, `_num_sessions`,
  `_expiration_hours`, `_zone_name`. El staging vive a nivel de zona en Kasm,
  no por workspace, por eso es una familia propia en vez de ir plano junto a
  las variables del núcleo del workspace. Requiere que la zona destino ya
  tenga un `proxy_hostname` **y** un `allow_origin_domain` fijos (ninguno puede ser `$request_host$`; Kasm rechaza el staging si no, y `upstream_auth_address` tampoco puede serlo) — si no,
  el script omite el staging con un aviso en vez de fallar toda la creación
  del workspace.
- **`_autostart`** — lanza una sesión del workspace para un usuario de Kasm
  justo después de crear (o reutilizar) el workspace, de modo que el primer
  login de ese usuario encuentre una sesión ya corriendo en vez de un
  arranque en frío de la imagen: `kasm_workspace_autostart_enabled` (por
  defecto `false`), `_user` (por defecto `user@kasm.local`),
  `_timeout_seconds` (por defecto `600`). Usa la API pública `request_kasm`
  con la API key persistente (que ya tiene el permiso 100), y solo usa la API pública (`get_users`, `get_images`, `get_kasms`, `request_kasm`, `get_kasm_status`). El lanzamiento usa `persistent_profile_mode: Enabled`, igual que `kasm_session`, para que la sesión monte el perfil del workspace. Mientras Kasm responde «No resources are available» (la imagen aún se prepara justo después de crear el workspace), el lanzamiento se reintenta hasta el timeout. Idempotente: si
  el usuario ya tiene una sesión de ese workspace, no lanza otra. Un
  problema aquí (usuario inexistente, sesión que no llega a `running` a
  tiempo) es un aviso, nunca un fallo de la creación del workspace.
  **Coste:** una sesión en marcha reserva de forma permanente los
  `cores`/`memory_gb` del workspace. **Mantenerla caliente:** con el
  `keepalive_expiration` por defecto del grupo (3600 s) y acción `pause`,
  una sesión a la que nadie está conectado se pausa a la hora — sube
  `kasm_group_keepalive_seconds` en el rol
  [`kasm_group`](../kasm_group/README.es.md) (Kasm ignora `0`). La sesión no
  sobrevive a un reinicio de Kasm o del servidor; vuelve a ejecutar el
  playbook para relanzarla.
- **Solo con `state: absent`**: `kasm_workspace_clean_all` (borra todos los
  workspaces registrados en vez de uno), `kasm_workspace_delete_persistent_data`
  (por defecto `true` — irreversible, ver aviso abajo).
- **Dónde se ejecuta cada cosa** (layout oficial manager/agentes):
  `kasm_db_exec` (por defecto `docker exec kasm docker exec kasm_db`, la
  instalación todo-en-uno; en un manager oficial usa `docker exec kasm_db`)
  es el prefijo que llega a PostgreSQL, tanto al crear como al borrar.
  `kasm_workspace_dind_cleanup` (por defecto `true`) hace que `state: absent`
  también cierre sesiones, borre los directorios de perfil y elimine la
  imagen del DinD del nodo; ponlo a `false` en un manager, donde eso vive en
  los agentes (elimina allí la imagen con
  [`kasm_docker_image`](../kasm_docker_image/README.es.md)) y solo se borra
  la entrada del catálogo.
- **Copia local de la API key**: `kasm_workspace_api_key_local_dir` es el
  directorio del nodo de control que recibe
  `kasm-api-key-<inventory_hostname>.json` (modo `0600`, se crea si falta).
  Por defecto es `kasm_credentials_dir` si está definida y, si no, el
  directorio desde el que se ejecuta Ansible (la ruta que se usaba antes de
  esta variable). Apúntala a un directorio fuera del control de versiones.

## Borrado de datos persistentes

`kasm_workspace_delete_persistent_data` es `true` por defecto a propósito:
los perfiles persistentes se indexan por `image_id`, no por workspace, así
que dejarlos vivos puede filtrar ficheros de una versión anterior de la
imagen a un workspace nuevo que reutilice el mismo `image_id`. Poner a
`false` para conservarlos (ej. al reinstalar un workspace mantenido el home
de los usuarios).

## Cambiar el tamaño de un workspace

Vuelve a ejecutar `present` con los valores nuevos. El rol localiza el workspace por imagen y nombre y actualiza solo lo que difiere, conservando su `image_id`, su perfil persistente y las sesiones de otros workspaces:

```bash
ansible-playbook -i inventory pepesan.kasm.kasm_workspace \
  -e kasm_workspace_state=present \
  -e kasm_workspace_image=pepesan/mi-ubuntu-resolute-kasm:1.0 \
  -e '{"kasm_workspace_name": "Taller"}' \
  -e kasm_workspace_cores=6 -e kasm_workspace_memory_gb=16
```

- **Pasa siempre el tamaño que quieres en cada ejecución.** Los valores por defecto son **2 cores y 4 GB** (`kasm_workspace_cores`, `kasm_workspace_memory_gb`). Se aplican cuando omites la variable: un `present` sin ellas redimensiona un workspace existente a 2 cores / 4 GB, sea cual sea su tamaño anterior. Si usas otro tamaño, define las variables en el inventario o en el playbook.
- Las sesiones ya abiertas conservan los valores con los que nacieron. Cierra la sesión y abre otra para aplicar el nuevo tamaño.
- Cambiar `kasm_workspace_profile_path` en un workspace existente exige `-e kasm_workspace_update_profile_path=true`. No mueve los directorios de perfil que ya están en disco.
- **Categoría** (`kasm_workspace_category`): la categoría configurada se **añade** a las que ya tiene el workspace; las demás se conservan y no se quita ninguna. Quitar una categoría sigue haciéndose desde el panel de administración. La categoría se fija al crear y en cada `present`. Kasm 1.19 acepta `categories` por la API pública como cadena separada por saltos de línea; una lista JSON da HTTP 500 y `default_category` no se admite, así que el rol no los envía.
- Dimensionado: Kasm reserva cores y memoria de cada sesión en el host y rechaza con «No Agent slots available» lo que no cabe. Deja unos 2,3 GB de RAM y algunos cores para el propio Kasm.
- Alternativa, recrear (borrar y crear conservando la imagen):

```bash
# borrar: conserva la imagen de Docker y, con el perfil, los datos persistentes
-e kasm_workspace_state=absent -e kasm_workspace_delete_persistent_data=false -e kasm_workspace_delete_image=false
```

## Ejemplo


El más rápido: sin indicar imagen, se usa la de por defecto (`pepesan/core-ubuntu-resolute:1.20`, registrada como "Core
Ubuntu Resolute"). La imagen tiene que estar en el Docker de Kasm antes de registrar el workspace, de ahí que
[`kasm_docker_image`](../kasm_docker_image/README.es.md) vaya primero:

```yaml
- hosts: kasm
  roles:
    - pepesan.kasm.kasm_docker_image
    - pepesan.kasm.kasm_workspace
```

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_workspace
      vars:
        kasm_workspace_state: present
        kasm_workspace_image: "usuario/mi-imagen:1.0"
        kasm_workspace_name: "Mi workspace"
        kasm_workspace_profile_path: "/opt/kasm_profiles/{user_id}/{image_id}"
```

```yaml
# Ejemplo con imagen DinD (requiere privileged: true para dockerd interno)
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_workspace
      vars:
        kasm_workspace_state: present
        kasm_workspace_image: "pepesan/mi-ubuntu-resolute-kasm-go-dind:1.4"
        kasm_workspace_name: "Go DinD"
        kasm_workspace_privileged: true
```

```yaml
# Volver a borrarlo
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_workspace
      vars:
        kasm_workspace_state: absent
        kasm_workspace_image: "usuario/mi-imagen:1.0"
```
