# kasm_api_key

**Fully qualified name:** `pepesan.kasm.kasm_api_key` (collection [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Creates, or reuses, the persistent API key that the other roles of the
collection use to talk to Kasm's public and admin API. The key lives in
`{{ kasm_dir }}/.kasm_api_key.json` (mode `0600`) on the Kasm host.

It is the only place where the collection writes the key's rows
(`api_configs`, `group_permissions`) in PostgreSQL. Creating a key cannot be
done through the API, so this step stays in SQL.

## Behaviour

- **No file yet:** creates the key and its two rows, and writes the file.
- **File present and answering (HTTP 200):** reuses it. Nothing changes.
- **File present, rejected (HTTP 401):** the key no longer exists in Kasm (for
  example after a reinstall that kept `kasm_dir`). It is regenerated.
- **Anything else** (HTTP 500, unexpected status): the role fails and does not
  regenerate the key. Connection errors are retried for up to 5 minutes,
  because the API may still be starting.

A lock serialises concurrent runs. After the bootstrap the role checks the key
once more: the run fails if the key does not answer 200.

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `kasm_dir` | `/opt/kasm` | Kasm install directory; the key file is `{{ kasm_dir }}/.kasm_api_key.json` |
| `kasm_url` | `https://127.0.0.1:443` | Kasm base URL for the check |
| `kasm_db_exec` | `docker exec kasm docker exec kasm_db` | Prefix that reaches PostgreSQL. Use `docker exec kasm_db` on an official manager |

## Example

```yaml
- hosts: kasm
  roles:
    - pepesan.kasm.kasm_api_key
```

`kasm_workspace` runs this role before creating a workspace, so the other
roles only need `kasm_workspace` to have run once when the key is created
manually.
