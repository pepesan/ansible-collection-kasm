# kasm_server

**Nombre completo:** `pepesan.kasm.kasm_server` (colección [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Habilita los servidores de Kasm que están registrados pero deshabilitados. Un
agente de Kasm se registra con el flag `enabled` apagado, así que no recibe
sesiones hasta que alguien lo enciende. Ejecuta este rol en el manager, después
de `kasm_workspace` (el primer registro de workspace crea la API key persistente).

El rol usa la API de Kasm: `get_servers` (pública) para leer los servidores y
`update_server` (API de administración, la misma que usa la UI web; acepta la
API key persistente) para cambiarlos. `update_server` necesita el objeto
completo del servidor, no solo el campo que cambia, así que el rol devuelve el
objeto leído con `enabled` cambiado. `docker_images`, que es de solo lectura, se
omite.

El playbook de clúster `site_kasm_cluster` lo ejecuta después de los grupos y
antes de los usuarios. Allí, `kasm_cluster_enable_agents` (por defecto `true`)
fija `kasm_server_enable_disabled`.

## Idempotencia

Solo se actualizan los servidores con el flag `enabled` apagado. Una segunda
ejecución con todos los servidores habilitados no reporta cambios. Tras la
actualización el rol vuelve a leer la lista y falla si algún servidor sigue
deshabilitado.

## Variables

| Variable | Por defecto | Propósito |
|---|---|---|
| `kasm_server_enable_disabled` | `true` | `true`: habilita todos los servidores registrados con `enabled` apagado. `false`: deja los flags como están, para un servidor que quieres mantener deshabilitado a propósito |
| `kasm_server_api_key_file` | `{{ kasm_dir }}/.kasm_api_key.json` | API key persistente que deja `kasm_workspace` |
| `kasm_url` | `https://127.0.0.1:443` | URL base de Kasm para las llamadas a la API |
| `kasm_dir` | `/opt/kasm` | Directorio de instalación de Kasm |

## Ejemplo

```yaml
- hosts: kasm_manager
  roles:
    - role: pepesan.kasm.kasm_server
      vars:
        kasm_server_enable_disabled: false
```

## Modo de prune de imágenes

`kasm_server_prune_images_mode` fija el modo de prune de todos los servidores
en la misma actualización: `No Prune` conserva las imágenes descargadas por
adelantado (el rol `kasm` y el playbook de clúster lo usan antes de descargar
las imágenes de workspace en los agentes). Vacío lo deja como está. Los cambios
de habilitación y de prune van en una sola llamada `update_server` por servidor.
