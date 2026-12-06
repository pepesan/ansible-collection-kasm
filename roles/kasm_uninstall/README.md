# kasm_uninstall

**Fully qualified name:** `pepesan.kasm.kasm_uninstall` (collection [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Removes a Kasm Workspaces install cleanly: stops and removes the `kasm` DinD
container (and its nested networks/volumes), wipes the persisted app data and
removes the matching cached Docker image. It optionally removes the host's real
Let's Encrypt certificate. Lets the [`kasm`](../kasm/README.md) role run again
as a genuine fresh install afterwards, instead of hand-fixing a half-broken
server over SSH.

It also disables and removes per-session systemd recovery units installed by
`kasm_session`.

Not covered by any Galaxy role, and Kasm's own `install.sh` has no
`--uninstall` flag — confirmed by grepping it directly on a live host.

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `kasm_dir` | `/opt/kasm` | Must match the same variable used by the `kasm` role |
| `kasm_uninstall_remove_data` | `true` | Wipes `kasm_dir/data` (DB, Kasm's own certs, install marker, profiles) |
| `kasm_uninstall_remove_all` | `true` | Also removes `kasm_dir` itself (`compose.yaml`, `init/`) — harmless, `kasm` recreates both |
| `kasm_image_tag` | `1.19.0-ls154` | Must match the tag used by the `kasm` role |
| `kasm_uninstall_remove_image` | `true` | Removes the Kasm image from the host Docker cache; set `false` to keep it |
| `kasm_uninstall_remove_letsencrypt_certs` | `false` | Removes `/etc/letsencrypt/live/<kasm_domain>` on the host. Off by default: forces a brand new certificate request next install, and Let's Encrypt rate-limits that per domain |
| `kasm_domain` | `{{ node_name }}.{{ kasm_base_domain }}` | Only read when `kasm_uninstall_remove_letsencrypt_certs` is true |
| `kasm_uninstall_deregister` | `true` | `agent` only: removes the agent's registration from the manager database (see below). `false` skips it |
| `kasm_uninstall_manager_host` | first host of `kasm_manager` | `agent` only: inventory host of the manager whose `kasm_db` container is used |
| `kasm_uninstall_agent_hostname` | `kasm_agent_public_hostname`; else the inventory name if it is an FQDN, else `node_name.kasm_base_domain` (same rule as `kasm_agent`) | `agent` only: hostname the agent registered with; must be letters, digits, dots and hyphens |

### Removing an agent from the manager (`agent`)

The Kasm 1.19 web UI is the only verified way to delete a server, and an agent that is still running registers again. So the `agent` layout, after its containers are gone, runs on the manager (`delegate_to`, `docker exec kasm_db psql`):

```sql
DELETE FROM server_image_slots WHERE server_id IN (SELECT server_id FROM servers WHERE hostname = '<agent>');
DELETE FROM servers WHERE hostname = '<agent>';
```

It is a direct edit of Kasm's database, not an API call, and it removes every row with that hostname. If the server still has sessions, assignments or images, PostgreSQL rejects the delete (foreign keys): the run stops and nothing is deleted. The manager must be in the inventory (`kasm_manager` group) and reachable with `become`; otherwise the run stops before removing anything. Before a first use on a manager, back up the tables: `pg_dump -t servers -t server_image_slots`.

## Layouts

`kasm_uninstall_layout` selects what is removed:

| Layout | What it removes |
|---|---|
| `allinone` (default) | Everything described above: the `kasm` container, its data, the cached image. It also removes `/etc/sysctl.d/99-kasm-userns.conf` (written by the `kasm` role) and sets `kernel.apparmor_restrict_unprivileged_userns` back to `1`, the Ubuntu default, when that drop-in exists |
| `manager` | Official manager on the host: Kasm containers (`kasm_*`: app, db, proxy…), their Docker networks, data volumes (`kasm_db_<version>`), Kasm images and `kasm_dir` (`/opt/kasm`, which includes `current/certs`). Stops the services first with `kasm_dir/current/bin/stop`. Also the host leftovers listed below |
| `agent` | Official agent on the host: the same, plus the session containers (started from images labelled `com.kasmweb.image=true`) and those images, and the host leftovers below |

Host leftovers removed by `manager` and `agent` (all tolerant of absence):

- `kasm.service`, `kasm-network-plugin.service` and `kasm-db-firewall.service`: stopped, disabled and their unit files removed (`kasm_uninstall_host_units`). `kasm.service` is disabled first so Kasm does not start again when Docker comes back.
- `/usr/local/sbin/kasm-restrict-db-port` (`kasm_uninstall_db_port_helper`), the helper that `kasm_manager` installs for PostgreSQL.
- The `DROP` rules for port 5432 that the helper adds to `INPUT` and `DOCKER-USER`, IPv4 and IPv6. Only rules matching `--dport 5432 -j DROP` are removed.
- The Docker plugins `kasmweb/logger`, `kasmweb/sidecar` and `rclone`, after their containers are gone.
- `/var/log/kasm-*`: the install logs (they contain the agent's registration token) and the plugin log directories `kasm-logger` and `kasm-sidecar`.

Verified on a manager (Kasm 1.19.0), after one run of the role: no units, no rules, no plugins, no Kasm containers or logs, Docker active. A second run has not been checked yet. `/etc/letsencrypt` was not checked on that VM because it had no TLS certificate.

`manager` and `agent` never uninstall Docker (the `uninstall_kasm_and_docker.yml`
style playbook does that separately) and never touch `/etc/letsencrypt`:
the certificates survive unless `kasm_uninstall_remove_letsencrypt_certs` is
true (then also set `kasm_domain` to the certificate name). The layouts are
tolerant of a node where Docker or Kasm is already gone.

**Active sessions are checked first** (`kasm_uninstall_check_sessions`, default
`true`) and reported with a warning: the manager counts `running`, `starting`
and `paused` rows of the `kasms` table (through `kasm_uninstall_db_exec`,
default `docker exec kasm_db`); the agent counts running containers whose name
does not start with `kasm_`. Set `kasm_uninstall_abort_on_active_sessions: true`
to stop instead of warning.

| Variable | Default | Purpose |
|---|---|---|
| `kasm_uninstall_layout` | `allinone` | `allinone`, `manager` or `agent` |
| `kasm_uninstall_check_sessions` | `true` | manager/agent: look for active sessions and warn |
| `kasm_uninstall_abort_on_active_sessions` | `false` | manager/agent: fail instead of warning when sessions exist |
| `kasm_uninstall_db_exec` | `docker exec kasm_db` | manager: prefix that reaches PostgreSQL for the session check |

In `manager`/`agent`, `kasm_uninstall_remove_data` controls the Docker data
volumes, `kasm_uninstall_remove_image` the Kasm images (services and
workspaces) and `kasm_uninstall_remove_all` the `kasm_dir` directory.
`kasm_image_tag` only applies to `allinone`.

## Idempotency

Every task is a `state: absent`, guarded by a prior existence check
(`stat` for the compose file; listing before removing in `manager`/`agent`).
Running it twice in a row is a no-op the second time.

## Example


Remove Kasm and its data, keeping the Let's Encrypt certificate so that reinstalling does not spend one of the few
certificates issued per name and week:

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_uninstall
```

**This deletes the Kasm data of the server.** To also force a brand new certificate on the next install:

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_uninstall
      vars:
        kasm_uninstall_remove_letsencrypt_certs: true
        node_name: kasmdemo
        kasm_base_domain: example.com
```

From the command line, with the playbook shipped in the collection (and then reinstall from scratch):

```bash
ansible-playbook -i inventory-my-server pepesan.kasm.kasm_uninstall 2>&1 | tee uninstall.log
ansible-playbook -i inventory-my-server pepesan.kasm.site_kasm \
  -e kasm_base_domain=kasm.example.com -e letsencrypt_email=you@example.com 2>&1 | tee install.log
```
