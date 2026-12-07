# Changelog

All notable changes to the `pepesan.kasm` collection are documented here.
This project follows [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Fixed
- `kasm_credentials`: a password fixed with `-e` (`kasm_admin_password`, `kasm_default_user_password`, `student_password_plain`) is now written to its password file as well as to the access CSV. Before, the CSV took the fixed value and the password file kept the generated one, so the next run without `-e` wrote the generated value back to the CSV. `kasm_manager` also runs the credentials role when a password is fixed, so its CSV row is written too.

## [0.3.1] - 2026-12-07

### Fixed
- `kasm_manager`: `kasm.service` starts again when Docker starts, as `kasm_agent` already does. Before, stopping Docker stopped the manager and nothing started it afterwards. A `Wants` link from `docker.service` fixes it; `kasm_uninstall` removes the link.
- `kasm_agent`: a registration failed with a wrong `kasm_manager_token` no longer leaves the agent half installed. The containers the failed install started are removed, along with `kasm.service` and the install directory, and the run fails. Before, the next run found the containers up, skipped the installer and kept failing with 401 for good. Run the role again with the right token.
- `kasm_agent`: the manager's TCP 443 is checked before installing, so an unreachable manager fails in seconds with its hostname in the message, instead of after about nine minutes of installer retries.
- `kasm_agent`: `kasm.service` starts again when Docker starts. Before, stopping Docker stopped the agent and nothing started it afterwards, so the heartbeats went stale until someone ran `systemctl start kasm.service`. A `Wants` link from `docker.service` fixes it; `kasm_uninstall` removes the link.

### Changed
- `kasm_uninstall` (layout `agent`) removes the agent's registration from the manager database after its containers are gone, so a reinstall does not leave a `missing` row next to the new one. It runs SQL on the manager's `kasm_db` (`servers` and `server_image_slots`) because Kasm 1.19 has no verified API to delete a server; the delete stops with an error, and removes nothing, if the server still has sessions, assignments or images. Controlled by `kasm_uninstall_deregister` (default `true`), `kasm_uninstall_manager_host` and `kasm_uninstall_agent_hostname`.

## [0.3.0] - 2026-12-06

### Fixed
- `kasm_agent_restrict_443_to_manager` now works. The old version looked for the firewall tools with the `command` module (which cannot find shell builtins, so it reported no firewall) and put its rules in `INPUT`, which does not see the traffic Docker publishes. It now drops inbound 443 from anything but the manager with a rule in `DOCKER-USER`, reapplied by `kasm-agent-443.service` when Docker starts. UFW and firewalld are no longer used.

### Added
- New role `kasm_api_key`: creates the persistent Kasm API key once, or reuses it, and checks that it answers. It regenerates the key only when Kasm rejects it with HTTP 401 (the key no longer exists, for example after a reinstall that kept `kasm_dir`); any other status fails the run. `kasm_workspace` runs it first, and the install (`kasm`) and the cluster playbook run it before anything else uses the API.
- `kasm_server` sets the image pruning mode of every server through the API (`kasm_server_prune_images_mode`, empty by default). `kasm` and the cluster playbook use it to keep the images pulled ahead (`No Prune`); the SQL `UPDATE servers` is gone.
- New role `kasm_server`: enables the registered servers (agents) that Kasm registers with `enabled` off, through the API (`get_servers`, `update_server`). The cluster playbook runs it after the groups and before the users. `kasm_cluster_enable_agents` (default `true`) turns it off.
- `kasm_workspace` converges an existing workspace in place (same `image_id`): `present` with new `kasm_workspace_cores`, `kasm_workspace_memory_gb`, `kasm_workspace_privileged`, `kasm_workspace_gpu_count`, `kasm_workspace_description`, `kasm_workspace_enabled` or `kasm_workspace_session_time_limit` updates only the fields that differ, through Kasm's public `update_image`. Sessions and profiles of other workspaces are not touched.
- `kasm_workspace_update_profile_path` (default `false`): applies `kasm_workspace_profile_path` to a workspace that already exists. It does not move the profile directories already on disk.
- `kasm_workspace_delete_image` (default `true`): when `false`, deleting a workspace keeps its Docker image in Kasm's DinD, so a new workspace with the same image does not download it again.

### Changed
- `kasm_uninstall` (layout `agent`) removes the agent's registration from the manager database after its containers are gone, so a reinstall does not leave a duplicate row next to the new one. It runs SQL on the manager's `kasm_db` (`servers` and `server_image_slots`) because Kasm 1.19 has no verified API to delete a server; the delete stops with an error, and removes nothing, if the server still has sessions, assignments or images. Controlled by `kasm_uninstall_deregister` (default `true`), `kasm_uninstall_manager_host` and `kasm_uninstall_agent_hostname`.
- `kasm_manager` and `kasm_agent` answer the installer's optional prompts: `--ignore-dep-failures` (the "Would you like to continue (y/n)?" prompt when an optional dependency such as v4l2loopback fails) and, for the agent, `--no-swap-check` (the swap partition prompt). Before, the run waited forever on `/dev/tty`.
- `kasm_agent` installs through `roles/kasm/files/fix_and_install_kasm.sh`, the same script as the manager and all-in-one roles. Its retries, plugin re-enabling and core-service check are shared. The role keeps the registration check (`agent_verify.sh`, which replaces `agent_install.sh`) and writes its marker only after the agent is seen sending heartbeats. The wrapper no longer requires `KASM_ADMIN_PASSWORD` and `KASM_USER_PASSWORD` when `KASM_PASSWORDS_IN_ARGS=false`.
- `kasm_agent` reports an installer failure with the last lines of `/var/log/kasm-agent-install.log`, with the registration token value replaced. Before, the install task's `no_log` hid the error and Ansible showed only `censored`.
- `kasm_uninstall` (layouts `manager` and `agent`) also removes the host leftovers of the official install: the units `kasm.service`, `kasm-network-plugin.service` and `kasm-db-firewall.service`, the helper `/usr/local/sbin/kasm-restrict-db-port`, the 5432 `DROP` rules in `INPUT` and `DOCKER-USER` (IPv4 and IPv6), the Docker plugins `kasmweb/logger`, `kasmweb/sidecar` and `rclone`, and `/var/log/kasm-*` (the install logs hold the agent's registration token). `/etc/letsencrypt` is kept, as before.
- `kasm_uninstall` (layout `allinone`) removes the AppArmor drop-in `/etc/sysctl.d/99-kasm-userns.conf` that the `kasm` role writes and restores `kernel.apparmor_restrict_unprivileged_userns` to `1`, the Ubuntu default. Before, the host kept the lowered value after the uninstall.
- `kasm_session` stores the session id in one form (dashed). Kasm returns it with dashes when it launches a session and without them in the list of existing sessions; the boot-time recovery unit embedded the form of the run, so the first run after a launch changed the unit again. The unit is now identical on every run.
- `kasm_group_keepalive_action` accepts `stop` as well as `pause` and `delete`. Kasm 1.19 stores it and reads it back; a value outside the three is rejected before any call to Kasm.
- `kasm_group` group settings use Kasm's admin API (`get_settings_group`, `update_settings_group`, `add_settings_group`), the calls the web UI makes. A setting the group does not have is added with the id of the same setting in the `All Users` group. The SQL on `group_settings` is gone, and so is the `kasm_db_exec` variable of `kasm_group`. Checked on Kasm 1.19.0: a new group receives the 8 settings, and an update changes one value and reads it back.
- The API key bootstrap moved out of `kasm_workspace/files/create_workspace.sh` into `kasm_api_key`. The workspace script no longer creates keys: it expects the file, and `kasm_workspace` runs `kasm_api_key` first. The bootstrap used `/dev/urandom` pipelines, which break under `pipefail`; it now uses Python's `secrets`.
- `kasm_group` creates the group and grants its workspaces through Kasm's API: `get_groups` and `create_group` (public), `get_images` (public), and `get_images_group` / `add_images_group` (admin API, the one the web UI uses). The SQL on `groups` and `images` is gone. The group settings went through the same API later (see below).
- `kasm_group` default priority: `kasm_group_priority` now defaults to empty, which takes the next free priority (one above the highest custom group, `100` when there are none). Kasm requires unique priorities, so with the old fixed `100` a second group created by the cluster playbook was rejected. A rejected creation stops the run with Kasm's message.
- `kasm_group` grants are added only when missing: `add_images_group` duplicates a row when called twice.
- `kasm_user` group membership uses Kasm's public API (`get_groups`, `add_user_group`) instead of SQL on `user_groups`. The group is resolved before the user is created: a name that matches no group, or more than one, fails the run and leaves no user behind. The membership is checked before adding, so a rerun reports `changed=0`. The `kasm_db_exec` variable is removed from `kasm_user`.
- `kasm_workspace` autostart uses the public API (`get_users`, `get_images`, `get_kasms`, `request_kasm`, `get_kasm_status`) instead of SQL. The launch sends `persistent_profile_mode: Enabled` like `kasm_session`, so the autostart session mounts the workspace profile. The launch is retried while Kasm answers "No resources are available" right after the workspace is created.
- `kasm_workspace` Session Staging uses the public API (`get_zones`, `get_staging_configs`, `create_staging_config`, `update_staging_config`) instead of SQL. An existing config for the same zone and image is updated, not duplicated. A zone that still uses `$request_host$` in `proxy_hostname`, `allow_origin_domain` or `upstream_auth_address` gets a warning that names the fields, and no config is created. Kasm rejects staging in that case. Deleting the workspace removes its staging config.
- `kasm_workspace` `absent` removes the catalog entry with Kasm's public API (`delete_image`) and reads the workspaces with `get_images`. The SQL on `images` is gone.
- `kasm_workspace` `absent` closes the sessions of the workspace with `get_kasms` and `destroy_kasm` instead of `docker rm -f` and `DELETE FROM kasms`. Only the sessions of that workspace (matched by `image_id`) are closed, so another workspace that shares the image keeps its sessions. The manager path (`kasm_workspace_dind_cleanup: false`) now closes them too; before, it left them alone. The script no longer runs SQL.
- **Behaviour change:** `present` on an existing workspace now applies the cores and memory it receives. The role defaults are 2 cores and 4 GB, so a run that does not pass them resizes the existing workspace to 2 cores / 4 GB. Pass the size you want on every run, or set it in the inventory or playbook.
- Converging an existing workspace whose `kasm_workspace_profile_path` differs does not change the profile unless `kasm_workspace_update_profile_path=true`.

### Known limits
- Sessions already open keep the values they were created with; close and reopen the session to apply them.
- `kasm_agent`: if the first run installed the container with a wrong registration token, a later run with the right token only verifies and keeps failing. Recover by removing the agent (`kasm_uninstall` layout `agent`) and running the role again. Deregistering the agent from the manager is still manual.
- `kasm_agent`: the manager being unreachable on 443 is detected only after the installer gives up (about 9 minutes), with no prior check.
- Session recovery covers a reboot of the server, not a restart of only the `kasm` container: after `docker restart kasm` the sessions stay `Exited` while the database still says `running`. Starting the recovery units by hand brings them back. Verified on Kasm 1.19.0.
- `kasm_agent_restrict_443_to_manager` covers IPv4 only, and its survival through a Docker restart is not verified: restarting Docker stops the agent, so it was only checked by re-running the role. Re-run the role after changing the manager address.
- The manager with Let's Encrypt (TLS) was not verified in the release tests: the test manager had no domain.
- `kasm_agent`: restarting Docker stops the agent, and `kasm.service` does not start again when Docker comes back, so the agent stays down until it is started by hand (`systemctl start kasm.service`). Verified on Kasm 1.19.0; the role does not handle it.
- Removing an agent from the manager (`kasm_uninstall` layout `agent`) uses SQL on the manager's `kasm_db`, because Kasm 1.19 has no verified API to delete a server. It is the only path verified for this, and it depends on the database schema of 1.19.0.

### Fixed
- Re-running `kasm_workspace` on an existing workspace no longer silently ignores a different size; the change is reported in the output.
- `kasm_workspace_category` failed with HTTP 500 both on create and on converge: Kasm 1.19 takes `categories` as a newline-separated string, not a JSON list, and rejects `default_category`. Now the configured category is added to the workspace's categories (existing ones are kept) on create and on `present`.

## [0.2.3] - 2026-11-16

### Added
- Persistent sessions: `examples/06_workspace_create.sh` creates workspaces with the persistent profile `/profiles/{username}/{image_id}` (override with `KASM_PROFILE_PATH`). Documented in the README, "Persistent sessions".

### Changed
- `kasm_session` sends `persistent_profile_mode` with the launch request (default `Enabled`). Without it, Kasm does not mount the workspace profile into the session.

## [0.2.2] - 2026-11-16

### Changed
- `kasm_workspace` identifies a workspace by image **and** display name, so several workspaces can share one image (for example, different editions of a course).
  - Create: reuses the workspace only when both match; fails if the name is already used by another image; otherwise creates it.
  - Autostart: looks up the workspace by image and name.
  - Delete: removes one workspace selected by `kasm_workspace_name`. It fails when several workspaces share the image and no name is given. The Docker image in the DinD cache and the running sessions are removed only when no other workspace uses that image.
  - `kasm_workspace_clean_all` walks image/name pairs.
- The `absent` path of `playbooks/kasm_workspace.yml` no longer runs `kasm_docker_image`: its `rmi` ignored other workspaces that use the same image.

### Fixed
- The existence check of `kasm_workspace` reused any workspace with the same image, whatever its name, so a wrong name went unnoticed and was never corrected. Name and image are now both checked.

## [0.2.1] - 2026-11-15

### Fixed
- `fix_and_install_kasm.sh` no longer retries deterministic port conflicts when required services are missing; transient Docker plugin race retries remain.

## [0.2.0] - 2026-11-14

### Added
- `scripts/check-secrets.sh`: refuses real IP addresses, private keys, certificates, provider tokens, literal credentials, secret-bearing file names and locally deny-listed strings in staged changes, pushed commits, tracked files or a directory. `scripts/check-build.sh` now runs it on the built tarball.
- Cluster mode (official manager + agents layout): playbooks `site_kasm_cluster` (preflight, manager, agents in
  `kasm_cluster_agents_serial` batches, images on the agents, workspaces/groups/users, CSV files) and
  `preflight_kasm_cluster` (public DNS A record, operating system, free ports 80/443, SSH/Python; fails before any role runs).
- Roles `kasm_manager` and `kasm_agent`; `kasm_db_exec` (kasm_workspace, kasm_group), `kasm_docker_image_exec`
  (kasm_docker_image) and `kasm_uninstall_layout` (`manager`/`agent`) to work on the official layout; local copy of the
  Kasm API key by `kasm_workspace`.
- `kasm_credentials` writes `cluster-access-<project>.csv` (operator: nodes, SSH, admin password, agent token) and
  `user-access-<project>.csv` (learners) with `tasks_from: cluster_csv.yml` / `user_csv.yml`: upsert by `node` /
  `kasm_user`, sorted, atomic, mode 600, secrets only in the environment, regenerable from `.credentials/` without
  touching the nodes (`update_cluster_csv.py --from-credentials`).
- Cluster guide: [docs/cluster.md](docs/cluster.md) / [docs/cluster.es.md](docs/cluster.es.md).
- The co-located manager database is protected on the public interface (IPv4/IPv6) by idempotent firewall rules reapplied at Docker startup.

### Changed
- The access CSV of the all-in-one mode (`access-data-*.csv`) and `update_credentials_csv.py` are unchanged.
- Manager setup recovers from Kasm's already-active oneshot service when adding the app to the database host; validates the database token setting without assuming its stored representation equals the original token.
- Agent installation recognizes a healthy container with a completed heartbeat instead of requiring an absent success message; it recovers an existing installed agent without running the installer again and protects its installer log with mode `0600`.
- Named workspace grants for groups and optional user group membership are applied and verified idempotently in Kasm's `group_images` and `user_groups` relations.
- Cluster deployments disable Kasm's aggressive server image pruning after agent registration, before pulling custom workspace images.
- Co-located manager installation preserves database TLS files, PostgreSQL configuration and log-directory ownership when Kasm's app installer recreates the version directory.

## [0.1.3] - 2026-11-12

### Added
- Example scripts now resolve their inventory from `ansible.cfg` (`./inventory`) by default; passing the inventory is now optional across all wrappers.
- Credentials in `.credentials/` and access CSV files now use the `kasm_training_project` slug prefix when defined (`access-data-<project>.csv`).
- Installation scripts now print a summary of generated credential directories and CSV paths upon completion.

### Changed
- Removed the obsolete `nombre` column from the access CSV.
- Pinned GitHub Actions runners explicitly to `ubuntu-26.04`.

## [0.1.2] - 2026-11-09

### Changed
- Refactored the Release workflow into modular, parallel stages (fast validation, parallel Molecule matrix for all roles, build and documentation checks, and final publishing).

## [0.1.1] - 2026-11-09

### Added
- Added YAML inventory templates (`examples/inventory.example.yml` and `examples/inventory.two-machines.yml`) and documented their usage.

### Changed
- Clarified the Gitflow contribution workflow and branch protection documentation.
- Reordered and renumbered example deployment scripts so installation preflights and workflows precede post-install DNS/TLS verification (`02_install_custom_domain.sh`, `03_install_default_domain.sh`, `04_preflight_dns_tls.sh`).

## [0.1.0] - 2026-11-04

### Added
- `kasm_session` now installs a per-session systemd unit by default. It waits for healthy Kasm API, manager, and agent components, then recovers only the existing workspace container after a reboot.
- Added tested server support for Rocky Linux 9/10 and AlmaLinux 9/10.
- Added an example two-machine inventory and Rocky/AlmaLinux 10 VM image builders from official ISOs.

### Fixed
- The example dependency installer now refreshes pre-existing Galaxy roles to the versions pinned in `requirements.yml` instead of retaining stale versions.
- `linux_user` now sets the user's same-name group as primary, including on distributions that default accounts to a shared group such as Rocky Linux.
- Local Rocky/Alma ISO and VM image builders now live under `scripts/images`; generated workspaces remain ignored and are excluded from Galaxy packaging with the rest of `scripts`.
- The credentials CSV now places `student_user` immediately after `ip`, before `nombre` and `student_password`.
- The credentials CSV directory stays private (`0700`), avoiding a looser permission reset on each example install rerun.
- The Docker role enables EPEL on Rocky/AlmaLinux before installing `python3-docker`, which is not provided by their default repositories.
- `kasm_session` retries transient launch refusals for up to three minutes by default, so a just-registered large workspace can finish staging before the session request gives up.

### Changed
- Numbered the example scripts sequentially from `00_install_dependencies.sh`; expanded the self-contained deployment guide and inventory examples.
- Promoted Rocky Linux 10 and AlmaLinux 10 to supported server platforms after passing no-TLS end-to-end validation.
- Release CI now runs lint, package/example checks, and the supported Molecule scenarios before building the collection.

## [0.0.3] - 2026-11-02

### Added
- Per-host public DNS A/AAAA preflight before Kasm installation, with expected-IP validation and a final `site_kasm` summary of failed nodes.
- Added a check-only inventory preflight playbook. It validates the `kasm`
  group and unique, non-empty `node_name` values without connecting to
  servers or copying inventory data into the repository.
- Added standalone public DNS and trusted-HTTPS/TLS preflight with no host changes.
- Added the `kasm_user` collection playbook and a DinD session smoke check.
- Added an `examples/` dependency installer, temporary compatibility mapping for external `ubuntu` inventories, and lifecycle wrappers for workspaces, sessions, and Kasm users. Generated secrets stay outside the checkout.

### Changed

- Moved the safe Ansible configuration, sample inventory, and usage scripts to
  `examples/`; real inventories must stay outside the repository.
- Redact generated password, secret, and token fields from Kasm installer output before writing the remote log or returning
  Ansible task output.
- Preserve the source inventory basename for the access CSV; reject
  `KASM_DATA_DIR` paths inside the checkout.
- Resolve access CSV IPs from the inventory host despite `delegate_to: localhost`;
  assert the value in the credentials-role Molecule scenario.
- The `kasm_workspace` persistent API key was verified to support `kasm_user`
  list/create/delete; remove obsolete manual-grant instructions.
- Defer the nested Docker smoke check for paused sessions; rerun the playbook
  after connecting to that same session.
- Remove the Kasm container image from the host Docker cache during full
  uninstall; retain the Let's Encrypt certificate by default.

## [0.0.2] - 2026-11-02

### Changed
- The default Ansible inventory group is now `kasm` instead of `ubuntu`.
- The access CSV now starts with `kasm_url`, includes the inventory name and student username, and uses `kasm_normal_user` field names.
- It uses `ansible_host` for `ip`, sorts by the full Kasm URL, migrates legacy headers, and upserts/deduplicates nodes by IP or inventory name.
- Added behavioral tests for the CSV schema, legacy migration, identity matching, deduplication, URL ordering, and idempotency.

- Added opt-in reboot recovery for an existing workspace session: inspect its known container ID and start that same container when Kasm reports `paused`/stopped and Docker says `created`/`exited`; no replacement session is requested.

## [0.0.1] - 2026-11-02

### Added
- First version of the collection: roles `docker`, `kasm`, `kasm_credentials`,
  `kasm_docker_image`, `kasm_group`, `kasm_session`, `kasm_uninstall`,
  `kasm_user`, `kasm_workspace`, `linux_user` and `student`.
- The access CSV keeps its rows sorted by Kasm URL host name (natural order).
- Every password can be passed as a parameter and is random (persisted) by default, including the passwords of users created with `kasm_user`. The built-in Kasm user's password is now `kasm_default_user_password` (it used to share the name `kasm_user_password` with the `kasm_user` role). The access CSV records the student password actually in use.
- The Kasm install script no longer prints the generated passwords, and its log (`kasm_deploy.log`) is readable by root only (mode 600). The passwords stay in the access CSV and `.credentials/` on the control node.
- Passwords, the access CSV and the API key copy are written in the directory `ansible-playbook` is run from, not in the folder of
  the playbook. Run by name from the installed collection, a playbook's folder is inside the collection, where the credentials
  would be lost (and regenerated differently) on an upgrade. The CSV helper script is run from the role and is no longer copied.
- Supported servers: Ubuntu 24.04 and 26.04, Debian 12 and 13. The `kasm` role installs `curl` (the workspace script needs it on the host and minimal Debian images lack it) and only sets the AppArmor user-namespace sysctl on kernels that have it (Ubuntu).
- Default workspace image `pepesan/core-ubuntu-resolute:1.20` (only when creating; deleting never defaults).
- Example playbooks and scripts under `playbooks/`.
- `requirements.yml` with the third-party roles by Jeff Geerling
  (`geerlingguy.docker`, `geerlingguy.swap`, `geerlingguy.certbot`), which are
  used but not shipped with the collection.
