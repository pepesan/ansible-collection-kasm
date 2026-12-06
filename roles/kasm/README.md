# kasm

**Fully qualified name:** `pepesan.kasm.kasm` (collection [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Installs Kasm Workspaces with no workspace registered yet (that's
[`kasm_workspace`](../kasm_workspace/README.md)'s job): sysctl tuning,
`/opt/kasm`, docker compose, the fix-and-install script, server-wide image
pruning mode, nginx print blocking, and — by default — a real Let's Encrypt
certificate. Session timeouts and per-group hardening are configured
separately by [`kasm_group`](../kasm_group/README.md),
run after this role.

Not covered by any maintained Galaxy role (`monolithprojects.kasm_server` was
considered and discarded — last commit 2021, and even then it only covered a
bare install). This role is written from scratch, but delegates the two
generic pieces it needs to maintained Galaxy roles instead of reimplementing
them:

- **Swap**: [`geerlingguy.swap`](https://github.com/geerlingguy/ansible-role-swap)
  (included from `tasks/main.yml`) — Kasm's installer needs swap present or it
  fails.
- **Let's Encrypt**: [`geerlingguy.certbot`](https://github.com/geerlingguy/ansible-role-certbot)
  (included from `tasks/main.yml`) handles installing certbot, issuing the initial cert, and the
  renewal cron. `tasks/letsencrypt.yml` only adds what's Kasm-specific:
  locating its real cert directory inside the container, copying the
  certbot-issued cert there, restarting `kasm_proxy`, installing the renewal
  deploy-hook, and verifying HTTPS comes up.

## TLS is on by default

`kasm_letsencrypt_enabled: true`. Requires `kasm_domain`
(`{{ node_name }}.{{ kasm_base_domain }}`) to already resolve to this host
and port 80 to be free for the HTTP-01 challenge. For local/DNS-less
environments, disable explicitly:

```
-e kasm_letsencrypt_enabled=false
```

Kasm then stays reachable over its self-signed certificate.

## Public DNS preflight

With TLS enabled, the role queries Cloudflare's public DNS-over-HTTPS resolver
from the Ansible control node before making installation changes. It checks
both A and AAAA records against `kasm_dns_expected_ips`. The default is
`ansible_host` (or `inventory_hostname`); override it with the server's public
address(es) when SSH uses a private address. Set it to `[]` behind a proxy or
load balancer to require public DNS records without comparing their addresses.

The control node needs outbound HTTPS access to `cloudflare-dns.com`. With
`site_kasm`, the check runs before any installation role; only a failing host
stops, while the other hosts continue. A final play lists failed host names
and domains. Disabling `kasm_letsencrypt_enabled` skips the check.

## How the install is verified (and retried)

`files/fix_and_install_kasm.sh` runs Kasm's `install.sh` inside the container.
Three things about it are easy to get wrong and cost a lot of time to debug:

- **`install.sh` can abort early** with `dial unix .../kasmlogger.sock` or
  `.../kasmnetwork.sock: connect: connection refused`. Those are Kasm's own
  Docker plugins (`kasmweb/logger`, `kasmweb/sidecar`) not answering on their
  socket in the instant Docker tries to enable them: a timing race, not a
  persistent fault. The plugin is up seconds later, so enabling it by hand
  just after works. It hits some hosts more than others and gets more likely
  the more installs run at once (see `playbooks/` — use a low `-f`).
- **Success is decided by the services, not by the exit code.** The script
  tolerates a non-zero `install.sh` (a harmless `kasm_manager` healthcheck
  timeout is a known case), so it checks that `kasm_db`, `kasm_api` and
  `kasm_manager` are actually running. If they are not, it enables any
  disabled plugin and runs `install.sh` again, up to 3 attempts, and only
  then exits with an error **without** writing the install marker
  (`/opt/kasm/data/opt/kasm_install_complete` on the host).
- **Port conflicts are terminal when services are missing.** If `install.sh` reports `Port (N) is in use` and the required services are not already running, the wrapper preserves the diagnostic and fails without retrying; the existing service-state success check still applies.

An earlier version wrote the marker regardless and its "wait until healthy"
loop declared success when there were *no* containers at all (nothing is
`unhealthy` or `starting`). The play then "passed" and failed several tasks
later in `Read current image-pruning mode` with `No such container: kasm_db`,
and every re-run printed `already installed. Skipping` and repaired nothing.
If you meet that state on a host, delete the marker and re-run.

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `kasm_dir` | `/opt/kasm` | Install directory |
| `kasm_version` / `kasm_image_tag` | `1.19.0` / `1.19.0-ls154` | Kasm version / container image tag (latest published by linuxserver; no 1.20 server exists yet, the "1.20" workspace images run on top of it) |
| `node_name` | — (**required**, usually per host in the inventory) | Name of this server: it is reached at `<node_name>.<kasm_base_domain>` |
| `kasm_base_domain` | `example.com` (placeholder, no sane default outside this project) | Base domain; set explicitly per deployment |
| `kasm_domain` | `{{ node_name }}.{{ kasm_base_domain }}` | Full per-node domain |
| `kasm_letsencrypt_enabled` | `true` | Toggle real TLS on/off |
| `kasm_dns_expected_ips` | `{{ [ansible_host | default(inventory_hostname)] }}` | Expected public A/AAAA address set; override for NAT/proxy. `[]` checks that records exist without comparing addresses |
| `letsencrypt_email` | `admin@{{ kasm_base_domain }}` | Certbot account email (Let's Encrypt sends expiry notices there): set a real one |
| `kasm_admin_password` / `kasm_default_user_password` | — | Provided by [`kasm_credentials`](../kasm_credentials/README.md); run that role first or set these yourself |

## Variables for other layouts (used by `kasm_manager`)

The role keeps its all-in-one behaviour by default. These knobs let the same pieces serve Kasm installed straight on the host
(see [`kasm_manager`](../kasm_manager/README.md)):

| Variable | Default | Purpose |
|---|---|---|
| `kasm_db_exec` | `docker exec kasm docker exec kasm_db` | Command prefix to reach the database container (`psql` runs after it). Official host layout: `docker exec kasm_db`. Shared with the roles that query the database. |
| `kasm_cert_dir` | `""` (all-in-one: searched under `kasm_dir`) | Directory Kasm reads `kasm_nginx.crt`/`.key` from; `/opt/kasm/current/certs` on the host layout. |
| `kasm_cert_docker` | `docker exec kasm docker` | Docker command used to restart `kasm_proxy` after the certificate changes. |

`files/fix_and_install_kasm.sh` is parametrized by environment variables; the defaults are the all-in-one values, so this role
behaves exactly as before:

| Variable | Default | Purpose |
|---|---|---|
| `KASM_RELEASE_DIR` | `/kasm_release` | Directory with the extracted release (`install.sh`, `profiles/`). |
| `KASM_INSTALL_ARGS` | `--install-profile noninteractive` | `install.sh` arguments (the admin/user passwords are appended). |
| `KASM_PASSWORDS_IN_ARGS` | `true` | `false` for roles that do not seed the database (app, agent). With `false`, `KASM_ADMIN_PASSWORD` and `KASM_USER_PASSWORD` are not required. |
| `KASM_REQUIRED_SERVICES` | `kasm_db kasm_api kasm_manager` | Containers that must be running for the install to count as successful. |
| `KASM_INSTALL_MARKER` | `/opt/kasm_install_complete` | Marker written only after success. |
| `KASM_DOCKER` | `docker` | Command prefix to run Docker (may be several words). |
| `KASM_LOG_FILE` | `/opt/kasm_deploy.log` | Log file (root only). |
| `KASM_INSTALL_PATCHES` | empty | `sed` expressions (one per line) applied to `install.sh`. |

The certificate deploy-hook reads `/etc/letsencrypt/kasm-deploy-hook.env` (`KASM_CERT_DIR`, `KASM_DOCKER`) when it exists; the
role writes it only when `kasm_cert_dir` is set.

## Install log

The install script writes progress to `<kasm_dir>/data/opt/kasm_deploy.log` on the server (follow it with `tail -f`). The log
is readable by root only (mode 600). Kasm's upstream installer emits generated credentials; `fix_and_install_kasm.sh` redacts
`password`, `secret`, and `token` key/value fields before they reach the log or Ansible output. Passwords remain in the access
CSV and in `.credentials/` on the Ansible control node (see [`kasm_credentials`](../kasm_credentials/README.md)).

## Dependencies

- Third-party roles by **Jeff Geerling ([geerlingguy](https://github.com/geerlingguy))**, used but **not shipped** with this
  collection (a collection cannot depend on roles, so install them yourself; all credit for them goes to their author):
  [`geerlingguy.swap`](https://github.com/geerlingguy/ansible-role-swap),
  [`geerlingguy.certbot`](https://github.com/geerlingguy/ansible-role-certbot) (>= 5.4.1).
  Install with `ansible-galaxy role install -r requirements.yml` (file at the root of the collection repository).
  If they are missing, the role fails with a message showing that command.
- `community.docker` (compose, container exec)
- Requires `kasm_admin_password`/`kasm_default_user_password` to already be defined —
  normally by running [`kasm_credentials`](../kasm_credentials/README.md)
  beforehand.

## Example


The full install, in the usual order (this is what the `pepesan.kasm.site_kasm` playbook does):

```yaml
- hosts: kasm
  roles:
    - pepesan.kasm.docker
    - pepesan.kasm.student
    - pepesan.kasm.kasm_credentials
    - role: pepesan.kasm.kasm
      vars:
        node_name: kasmdemo                   # or set it per host in the inventory
        kasm_base_domain: kasm.example.com    # the server is reached at kasmdemo.kasm.example.com
        letsencrypt_email: you@example.com    # Let's Encrypt sends expiry notices here
    - pepesan.kasm.kasm_group
```

A test install with no certificate (Kasm keeps its self-signed one) and a smaller swap:

```yaml
- hosts: kasm
  roles:
    - pepesan.kasm.docker
    - pepesan.kasm.kasm_credentials
    - role: pepesan.kasm.kasm
      vars:
        node_name: kasmtest
        kasm_base_domain: example.com         # no certificate, so no e-mail is needed
        kasm_letsencrypt_enabled: false
        kasm_swap_file_size_mb: 2048
```

Check it (read-only):

```bash
curl -sI https://kasmdemo.kasm.example.com | head -1             # HTTP 200
docker exec kasm docker ps --format '{{.Names}}  {{.Status}}'      # on the server
tail -f /opt/kasm/data/opt/kasm_deploy.log                       # installer log (root only, no passwords)
```
