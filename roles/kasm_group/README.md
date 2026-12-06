# kasm_group

**Fully qualified name:** `pepesan.kasm.kasm_group` (collection [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Idempotently configures Kasm group-level settings — session keepalive and
hardening — and optionally grants named workspaces to a group.
Extracted out of what used to be a single "configure everything after
install" script so it can be run against any group, re-run safely, and
report accurate changed/unchanged status per setting.

Not covered by any Galaxy role. The group itself is handled through Kasm's
API: `get_groups` and `create_group` (public), and the workspace grants with
`get_images_group` and `add_images_group` (the admin API, the same one the web
UI uses, which accepts the persistent API key). The group settings are the
exception: they are per-group overrides in `group_settings` and no public
endpoint accepted a payload (the public `update_setting` rejects every one
tried), so they still write to Kasm's Postgres through `kasm_db_exec`.

## Idempotency

The group is looked up with `get_groups` and created only when missing. A
workspace grant is added only when `get_images_group` does not list it,
because `add_images_group` adds a duplicate row when called twice. Each
setting's current value is read first; the UPSERT for a given setting only runs
when it differs from the desired value. A second run against a configured group
reports no changes.

Kasm checks the group priority: a second group with the same priority is
rejected. With `kasm_group_priority` empty the role takes the next free value
(one above the highest custom group, 100 when there are none). A rejected
creation stops the run with Kasm's message.

## Group lifecycle: create, never delete

`kasm_group_state: present` (the only supported value) creates the group
if it doesn't exist yet, then applies the settings. There is no `absent`:
deleting a Kasm group is deliberately **not implemented**, because:

- Kasm's `groups` table schema beyond `name`/`group_id`/`priority` has not
  been verified against a running instance, so a `DELETE` could leave
  orphaned `group_users`/`group_permissions` rows.
- A typo in `kasm_group_name` (e.g. targeting `"All Users"` by mistake)
  could delete a built-in group Kasm itself depends on, with no undo.

If you need to remove a group, do it from Kasm's admin UI.

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `kasm_group_name` | `All Users` | Target group; re-run the role with a different value to configure another group |
| `kasm_group_state` | `present` | Only `present` is supported (see above) |
| `kasm_group_priority` | `""` (next free) | Priority of a new group. Kasm requires it to be unique; empty takes one above the highest custom group, or `100` when there are none |
| `kasm_group_workspace_names` | `[]` | Workspace display names (`images.friendly_name`) to grant to this group; each must exist and be unambiguous. An empty list leaves grants unchanged |
| `kasm_group_keepalive_seconds` | `3600` | Session keepalive timeout |
| `kasm_group_keepalive_action` | `pause` | `pause` or `delete` when the keepalive expires |
| `kasm_group_allow_clipboard_down` / `_up` / `_seamless` | `false` | Clipboard hardening |
| `kasm_group_allow_downloads` / `_uploads` / `_printing` | `false` | File/printing hardening |
| `kasm_url` | `https://127.0.0.1:443` | Kasm base URL for the API calls |
| `kasm_group_api_key_file` | `{{ kasm_dir }}/.kasm_api_key.json` | Persistent API key bootstrapped by `kasm_workspace` |
| `kasm_db_exec` | `docker exec kasm docker exec kasm_db` | Command prefix that reaches the Kasm PostgreSQL container. Used only for the group settings. The default is the all-in-one install (`kasm` role); for the official host install (manager) use `docker exec kasm_db` |

Image-pruning mode (`prune_images_mode`) is server-wide, not per group, and
stays as its own task in [`kasm`](../kasm/README.md) instead of living here.

## Example


Keep sessions of the `Instructors` group alive for a week and allow printing:

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_group
      vars:
        kasm_group_name: "Instructors"
        kasm_group_keepalive_seconds: 604800
        kasm_group_allow_printing: true
```

Two policies in one play, a locked-down one for students and an open one for staff (each run only changes the settings
whose value differs, so repeating it changes nothing):

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_group
      vars:
        kasm_group_name: "All Users"
        kasm_group_keepalive_seconds: 3600
        kasm_group_keepalive_action: delete       # free the resources of idle sessions
    - role: pepesan.kasm.kasm_group
      vars:
        kasm_group_name: "Instructors"
        kasm_group_allow_clipboard_down: true
        kasm_group_allow_clipboard_up: true
        kasm_group_allow_downloads: true
        kasm_group_allow_uploads: true
```

Check what was applied (on the server, read-only):

```bash
docker exec kasm docker exec kasm_db psql -U kasmapp -d kasm \
  -c "SELECT g.name, gs.name, gs.value FROM group_settings gs JOIN groups g USING (group_id) ORDER BY 1,2;"
```
