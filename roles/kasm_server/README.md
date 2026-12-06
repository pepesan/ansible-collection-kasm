# kasm_server

**Fully qualified name:** `pepesan.kasm.kasm_server` (collection [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Enables the Kasm servers that are registered but disabled. A Kasm agent
registers with its `enabled` flag off, so it never receives sessions until
someone turns it on. Run this role on the manager, after `kasm_workspace`
(the first workspace registration creates the persistent API key).

The role uses Kasm's API: `get_servers` (public) to read the servers, and
`update_server` (admin API, the same one the web UI uses; it accepts the
persistent API key) to change them. `update_server` needs the whole server
object, not only the field that changes, so the role sends back the object it
read with `enabled` changed. `docker_images`, which is read-only, is left out.

The cluster playbook `site_kasm_cluster` runs it after the groups and before
the users. There, `kasm_cluster_enable_agents` (default `true`) sets
`kasm_server_enable_disabled`.

## Idempotency

Only the servers whose `enabled` flag is off are updated. A second run with
every server enabled reports no changes. After the update the role reads the
list again and fails if a server is still disabled.

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `kasm_server_enable_disabled` | `true` | `true`: enable every registered server with `enabled` off. `false`: leave the flags as they are, for a server you want to keep disabled on purpose |
| `kasm_server_api_key_file` | `{{ kasm_dir }}/.kasm_api_key.json` | Persistent API key bootstrapped by `kasm_workspace` |
| `kasm_url` | `https://127.0.0.1:443` | Kasm base URL for the API calls |
| `kasm_dir` | `/opt/kasm` | Kasm install directory |

## Example

```yaml
- hosts: kasm_manager
  roles:
    - role: pepesan.kasm.kasm_server
      vars:
        kasm_server_enable_disabled: false
```

## Not covered

The prune mode of the images (`servers.prune_images_mode`) is still set with
SQL in `kasm` and `site_kasm_cluster`. The API key that this role needs is
created by `kasm_workspace`, which runs after the install and after the
images are pulled, and the prune mode has to be off before those pulls. Moving
it to the API would need the key to exist before the first install.
