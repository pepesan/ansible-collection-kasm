# kasm_workspace

**Fully qualified name:** `pepesan.kasm.kasm_workspace` (collection [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Creates or deletes a Kasm workspace (a registered image), chosen via
`kasm_workspace_state: present|absent`. Requires Kasm already installed
(run [`kasm`](../kasm/README.md) first).

Not covered by any Galaxy role or collection. Kasm's public API covers the
lifecycle of a workspace: create (`create_image`), existence and reads
(`get_images`), update (`update_image`), delete (`delete_image`), sessions
(`get_kasms`, `destroy_kasm`), zones (`get_zones`) and Session Staging
(`get_staging_configs`, `create_staging_config`, `update_staging_config`).
The persistent API key is created by the [`kasm_api_key`](../kasm_api_key/README.md) role,
which `kasm_workspace` runs first; it is the only SQL left on the API path.
If the key file is missing, that step creates it again before the workspace is created, so the role does not stop with the guidance message. That message only appears when `create_workspace.sh` is run directly.
The scripts stay as bash wrapped by the role instead of `ansible.builtin.uri`
tasks: the response parsing is too involved for that to simplify anything.

## Variable groups

Variables are grouped by what they configure, not just alphabetically:

- **Default image** (only when creating): `kasm_workspace_default_image` = `pepesan/core-ubuntu-resolute:1.20`, a Kasm core desktop (Ubuntu 26.04, XFCE) built from [`pepesan/workspaces-core-images`](https://github.com/pepesan/workspaces-core-images). With it, `kasm_workspace_name` defaults to `Core Ubuntu Resolute`; with your own image the name is required. When deleting (`absent`) the image is never defaulted: pass `kasm_workspace_image` or `kasm_workspace_clean_all`.
- **Workspace core**: `kasm_workspace_image`, `_name`, `_desc`, `_cores`,
  `_memory_gb`, `_privileged`, `_gpu_count`, `_session_time_limit`,
  `_category`, `_enabled`.
  When `_privileged` is `true` and `_gpu_count` is `0`, the role masks
  `/dev/dri/renderD128` with `/dev/null`: privileged containers see host devices
  even when no GPU was requested, which can make KasmVNC block during startup.
  The mask is not applied to workspaces that request a GPU.
  **Important for DinD (Docker-in-Docker) images:** If the image runs its own
  internal Docker daemon (`dockerd`), you MUST set `kasm_workspace_privileged: true`.
  Without this parameter, mounting `/sys/kernel/security` and starting `dockerd`
  will fail with `permission denied`.
- **`_profile`** — the workspace's persistent home directory:
  `kasm_workspace_profile_path`. Must contain `{username}` or `{user_id}`;
  empty disables persistence.
- **`_group`** — zone/group-level Session Staging (pre-warms sessions ahead
  of time): `kasm_workspace_group_staging_enabled`, `_num_sessions`,
  `_expiration_hours`, `_zone_name`. Staging lives at the zone level in
  Kasm, not per workspace, which is why these are their own family instead
  of flat alongside the workspace-core variables. Requires the target zone
  to already have a fixed `proxy_hostname` **and** `allow_origin_domain` (neither may be `$request_host$`; Kasm rejects staging otherwise, and `upstream_auth_address` must not be `$request_host$` either)
  — if not, the script skips staging with a warning instead of failing the
  whole workspace creation.
- **`_autostart`** — launches one session of the workspace for a Kasm user
  right after the workspace is created (or reused), so that user's first
  login finds a session already running instead of a cold start of the
  image: `kasm_workspace_autostart_enabled` (default `false`),
  `_user` (default `user@kasm.local`), `_timeout_seconds` (default `600`).
  Uses the public API only (`get_users`, `get_images`, `get_kasms`,
  `request_kasm`, `get_kasm_status`) with the persistent API key (which
  already holds permission 100). The launch uses `persistent_profile_mode:
  Enabled`, like `kasm_session`, so the session mounts the workspace profile.
  While Kasm answers "No resources are available" (the image is still being
  prepared right after the workspace is created), the launch is retried until
  the timeout. Idempotent: if the user already has a
  session of that workspace, nothing is launched. A problem here (unknown
  user, session not running in time) is a warning, never a failure of the
  workspace creation. **Cost:** a running session permanently reserves the
  workspace's `cores`/`memory_gb`. **Keeping it warm:** with the group's
  default `keepalive_expiration` of 3600 s and action `pause`, a session
  nobody is connected to is paused after an hour — raise
  `kasm_group_keepalive_seconds` in the [`kasm_group`](../kasm_group/README.md)
  role (Kasm ignores `0`). The session does not survive a Kasm/server
  restart; re-run the playbook to relaunch it.
- **`state: absent` only**: `kasm_workspace_clean_all` (delete every
  registered workspace instead of one), `kasm_workspace_delete_persistent_data`
  (defaults to `true` — irreversible, see warning below).
- **Where things run** (official manager/agents layout): `kasm_db_exec`
  (default `docker exec kasm docker exec kasm_db`, the all-in-one install;
  use `docker exec kasm_db` on an official manager) is the prefix that reaches
  PostgreSQL, for both creating and deleting. `kasm_workspace_dind_cleanup`
  (default `true`) makes `state: absent` also close sessions, delete profile
  directories and remove the image from the DinD of the node; set it to
  `false` on a manager, where those live on the agents (remove the image
  there with [`kasm_docker_image`](../kasm_docker_image/README.md)) and only
  the catalog entry is deleted.
- **Local copy of the API key**: `kasm_workspace_api_key_local_dir` is the
  control-node directory that receives `kasm-api-key-<inventory_hostname>.json`
  (mode `0600`, created if missing). It defaults to `kasm_credentials_dir`
  when that is defined and otherwise to the directory Ansible runs from (the
  path used before this variable existed). Point it at a directory that is
  not under version control.

## Deleting persistent data

`kasm_workspace_delete_persistent_data` defaults to `true` on purpose:
persistent profiles are indexed by `image_id`, not by workspace, so leaving
them behind can leak a previous image version's files into a new workspace
that reuses the same `image_id`. Set to `false` to keep them (e.g. when
reinstalling a workspace but keeping users' home directories).

## Changing the size of a workspace

Run `present` again with the new values. The role finds the workspace by image and name and updates only what differs, keeping its `image_id`, its persistent profile and the sessions of other workspaces:

```bash
ansible-playbook -i inventory pepesan.kasm.kasm_workspace \
  -e kasm_workspace_state=present \
  -e kasm_workspace_image=pepesan/mi-ubuntu-resolute-kasm:1.0 \
  -e '{"kasm_workspace_name": "Example workspace"}' \
  -e kasm_workspace_cores=6 -e kasm_workspace_memory_gb=16
```

- **Pass the size you want on every run.** The defaults are **2 cores and 4 GB** (`kasm_workspace_cores`, `kasm_workspace_memory_gb`). They apply when a variable is omitted: a `present` run without them resizes an existing workspace to 2 cores / 4 GB, whatever it had before. If you rely on another size, set the variables in your inventory or playbook.
- Sessions already open keep the values they were created with. Close them and open a new one to apply the new size.
- Changing `kasm_workspace_profile_path` on a workspace that already exists needs `-e kasm_workspace_update_profile_path=true`. It does not move the profile directories on disk.
- **Category** (`kasm_workspace_category`): the configured category is **added** to the workspace's existing categories; the others are kept and nothing is removed. Removing a category is still done in the admin panel. The category is set on create and on each `present` run. Kasm 1.19 takes `categories` as a newline-separated string through the public API; a JSON list gets HTTP 500 and `default_category` is not accepted, so the role does not send them.
- Proportion: Kasm reserves the cores and memory of each session on the host and rejects with "No Agent slots available" what does not fit. Leave about 2.3 GB of RAM and some cores for Kasm itself.
- Recreate instead (delete and create, with the image kept):

```bash
# delete: keeps the Docker image and, with the profile, the persistent data
-e kasm_workspace_state=absent -e kasm_workspace_delete_persistent_data=false -e kasm_workspace_delete_image=false
```

## Example


The quickest one: no image given, so the default is used (`pepesan/core-ubuntu-resolute:1.20`, registered as "Core
Ubuntu Resolute"). The image has to be in Kasm's Docker before the workspace is registered, hence
[`kasm_docker_image`](../kasm_docker_image/README.md) first:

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
        kasm_workspace_image: "user/my-image:1.0"
        kasm_workspace_name: "My workspace"
        kasm_workspace_profile_path: "/opt/kasm_profiles/{user_id}/{image_id}"
```

```yaml
# DinD image example (requires privileged: true for internal dockerd)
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
# Delete it again
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_workspace
      vars:
        kasm_workspace_state: absent
        kasm_workspace_image: "user/my-image:1.0"
```
