# Compatibility and Test Coverage

This page summarizes the collection's documented platform targets and test coverage. It distinguishes automated checks from historical end-to-end reports; real-server tests are not part of CI.

## Supported server platforms

| Server OS | End-to-end status |
|---|---|
| Ubuntu 24.04 | Passed no-TLS E2E on 2026-11-03 |
| Ubuntu 26.04 | Passed no-TLS E2E on 2026-11-03 |
| Debian 12 | Passed no-TLS E2E on 2026-11-03 |
| Debian 13 | Passed no-TLS E2E on 2026-11-03 |
| AlmaLinux 9 | Passed no-TLS E2E on 2026-11-04 |
| Rocky Linux 9 | Passed no-TLS E2E on 2026-11-04; repeated in follow-up |
| AlmaLinux 10 | Passed no-TLS E2E on 2026-11-04 |
| Rocky Linux 10 | Passed no-TLS E2E on 2026-11-04 |

The original seven-VM cycle and 2026-11-04 follow-ups covered all eight supported releases. Each passed no-TLS install and idempotence, user/workspace/session operations, privileged DinD with a real nested `docker run`, and uninstall/reinstall. No production server was altered.


## Cluster mode (manager + agents)

`site_kasm_cluster` and `preflight_kasm_cluster` (official layout, Ubuntu 24.04/26.04 and Debian 12/13 nodes) are new in
0.2.0. Covered so far: `ansible-playbook --syntax-check`, `ansible-lint`/`yamllint`, the unit tests of the cluster/user CSV
writers (`scripts/test_cluster_csv.py`: columns, upsert, order, mode 600, atomic replace, byte-identical regeneration from
`.credentials/`, secrets never on the command line) and a local run of the CSV tasks and of the preflight. No real-server
end-to-end result of the cluster mode is recorded here yet.

## Workspace resize in place (`kasm_workspace`, 0.3.0)

Checked end to end on 2026-12-05 on a disposable Ubuntu 24.04 LXD VM (8 vCPU, 20 GiB, Kasm 1.19.0, no-TLS install, role checkout from `feat/converger-workspace`):

| Case | Result |
|---|---|
| Create 2 cores / 4 GB, open a session, write a file in the persistent home, close the session | Passed |
| `present` to 6 cores / 16 GB: same `image_id`, image not downloaded again, new session with `Memory=17179869184` and `CpuShares=6144`, file still there | Passed |
| Second identical `present` | Passed (`changed=0`) |
| Two workspaces on the same image: resizing one leaves the other unchanged | Passed |
| Delete with `kasm_workspace_delete_image=false`: image kept in DinD, next `present` does not pull it | Passed |
| Session opened before a resize keeps its limits | Passed |
| `privileged` on and off through `present`: `environment` kept, `/dev/null` volume added and removed | Passed |

Known limits: category is not converged on existing workspaces (`update_image` rejects `categories`); the profile path is only changed with `kasm_workspace_update_profile_path=true`.

## Workspace delete through the public API (`kasm_workspace` absent)

Checked on 2026-12-06 on the disposable Ubuntu 24.04 test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-workspace-delete-api`:

| Case | Result |
|---|---|
| Delete a workspace that shares its image with another: catalog entry removed, image kept, other workspace and its session untouched | Passed |
| Delete the last workspace of an image with its session open: session closed, profile directories and DinD image removed | Passed |
| Repeat the delete on an empty catalog: `Nothing to delete`, `changed=0` | Passed |
| Two workspaces on one image, no name given: refused, nothing deleted | Passed |
| `clean_all` with two workspaces: both removed, image kept until the last one | Passed |
| API key missing: refused with a clear message, nothing deleted, key restored | Passed |
| `delete_persistent_data=false`: profile file kept, warning printed | Passed |
| `dind_cleanup=false` (manager path): catalog entry removed, DinD image and profiles untouched | Passed |

## Session closing through the public API (`kasm_workspace` absent)

Checked on 2026-12-06 on the disposable Ubuntu 24.04 test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-workspace-sessions-api`:

| Case | Result |
|---|---|
| Delete the only workspace of an image with its session open: session closed with `destroy_kasm`, `kasms` row gone without SQL, profile and DinD image removed | Passed |
| Two workspaces on one image, one open session each: deleting A closes only A's session, B's session keeps running, image kept; then deleting B closes its session and removes the image | Passed |
| Delete a workspace with no sessions: `No active sessions`, workspace removed | Passed |
| Repeat the delete on an empty catalog: `Nothing to delete` | Passed |
| Manager path (`dind_cleanup=false`) with an open session: session closed through the API, catalog entry removed, no Docker commands run | Passed |
| `destroy_kasm` fails: the workspace must stay in the catalog | Not tested (no safe way to force the failure on the test node) |
| Sessions of a workspace on another image are left alone | Not tested as a separate case; the match is on `image_id` and the two-workspace case above covers the same image |

Observed: right after a workspace is recreated, `request_kasm` answered `No resources are available to create the requested Kasm` once; it worked after about a minute. The first session check in the test was therefore a false negative and was repeated.


## Session Staging through the public API (`kasm_workspace`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-workspace-staging-api`. The zone fields `proxy_hostname` and `allow_origin_domain` were changed only for the positive cases, through `update_zone`, and restored to `$request_host$` afterwards. Kasm's manager log states the rule: "Zone (default) is configured with dynamic property $request_host$ as the Upstream Auth Address or Allow Origin Domain. This is not compatible with session staging." Setting only `proxy_hostname` is not enough.

| Case | Result |
|---|---|
| Staging requested while the zone uses `$request_host$`: warning, no config created, workspace still created | Passed |
| Zone with a fixed hostname, staging requested: config created (1 pre-warmed session, 24 h) | Passed |
| Same workspace, 2 pre-warmed sessions: the existing config is updated, no duplicate | Passed |
| Delete the workspace that has a staging config: workspace and staging config removed | Passed |
| Delete a workspace with an open session after the change (F2 path regression) | Passed |
| Staging requested while `allow_origin_domain` is `$request_host$` (the proxy hostname fixed): warning names the field, no config created | Passed |
| Zone with `proxy_hostname` and `allow_origin_domain` fixed: staging pre-warms 1 session, a standby row appears (`is_standby=true`, `user_id` empty) | Passed |
| Delete the workspace while that standby row is open: closed with `destroy_kasm` by `kasm_id` alone, workspace and staging config removed | Passed |

## Category through the public API (`kasm_workspace`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `fix/kasm-workspace-category`.

Probe results on Kasm 1.19.0 (`update_image`):

| Payload | Result |
|---|---|
| `categories` as a JSON list (`["Name"]`), with or without `default_category` | HTTP 500 |
| `default_category` in any payload | HTTP 500 (create and update) |
| `categories` as a newline-separated string (`"Name"`, `"A\nB"`) | Accepted, stored as a list |
| `categories` empty string | Accepted, cleared |

Kasm's server log: `AttributeError: 'list' object has no attribute 'split'` (`parse_multiline_input`) and `TypeError: create_update_image() got an unexpected keyword argument 'default_category'`.

| Case | Result |
|---|---|
| Converge an existing workspace with a category: category added, `image_id` kept | Passed |
| Repeat the same `present`: `already configured`, no change | Passed |
| Second category on the same workspace: the first one is kept | Passed |
| Create a new workspace with a category | Passed |
| Delete both workspaces | Passed |

## Enabling registered servers through the API (`kasm_server`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-server-api`. The only server in the VM is the local host; agents were not tested (no second node).

| Case | Result |
|---|---|
| Server disabled, `kasm_server_enable_disabled: false`: not touched, still disabled in the API and in the database, `changed=0` | Passed |
| Server disabled, default: enabled through `update_server`, `changed=1`, `enabled` true in the database | Passed |
| Rerun with the server enabled: `changed=0` | Passed |

Kasm's `update_server` takes the whole server object: with only the `server_id` inside `target_server` it answers "Unauthorized Action", and with the `server_id` at the top level "Missing required parameters". The prune mode (`servers.prune_images_mode`) was changed through the same call on the test server and restored to `No Prune`. It stays in SQL on the install path (see the role README).

## Group creation and grants through the API (`kasm_group`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-group-api`. The existing group `Alumnos` (created by the old SQL role, priority 100) was used as the already-existing case.

| Case | Result |
|---|---|
| New group `F6-Test` with the default priority: created with priority 101 (next free after `Alumnos`), settings applied, `changed=2` | Passed |
| Rerun the same group: nothing created, settings unchanged, `changed=0` | Passed |
| Grant the workspace `F6 probe image` to the group: `changed=1`, one row in `group_images` | Passed |
| Rerun the grant: not added again, still one row in `group_images` (`add_images_group` alone duplicates it) | Passed |
| Existing group `Alumnos` with the default settings: found by `get_groups`, not recreated, `changed=0` | Passed |
| Workspace name that matches no workspace: fails before any change, with a clear message | Passed |
| Explicit priority already in use (`100`): Kasm's message is shown and nothing is created | Passed |
| Group settings (`group_settings`) | Unchanged, still SQL |

Not exercised: the failure of `add_images_group` itself (no error could be provoked on the test server); its error path only reports Kasm's message.

## Group membership through the public API (`kasm_user`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-user-api`. The group `Alumnos` was created with `kasm_group` (still SQL, migrated in F6).

| Case | Result |
|---|---|
| New user `f5a@kasm.local` with group `Alumnos`: created and added, `changed=2` | Passed |
| Rerun the same user and group: nothing created or added, `changed=0` | Passed |
| Existing user `pruebaconv` (already in `All Users`) without the group: added, `changed=1` | Passed |
| Group name that matches no group (`NoExiste`): fails before creating the user, no user left behind | Passed |
| `absent` with a group name set: the group is ignored and the user is deleted | Passed |
| `get_groups` returns the group created by the SQL role, with its exact name and `group_id` | Passed |

Kasm answers 400 when a user is already a member (add) or is not one (remove), so the role checks membership first.

## Autostart through the public API (`kasm_workspace`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-workspace-autostart-api`:

| Case | Result |
|---|---|
| Create a workspace with autostart for `user@kasm.local`: session started and running | Passed (about 20 s after the launch) |
| Kasm answers "No resources are available" right after the workspace is created: the launch is retried until it succeeds | Passed (observed in the first attempt; the retry covered it) |
| Repeat the playbook: the existing autostart session is reported, no second session | Passed |
| Unknown autostart user: warning, workspace unchanged, no session | Passed |
| Persistent profile set: the autostart session mounts `/profiles/<user>/<image_id>` at `/home/kasm-user` | Passed |
| Delete the workspace with its autostart session open: session closed through the API, workspace removed | Passed |

## Release 0.3.0 test run: uninstall, reinstall and agent registry (2026-12-06)

Run on disposable LXD VMs (Kasm 1.19.0, no-TLS) with the `release/0.3.0` code: an all-in-one node and a manager with two agents, on Ubuntu 26.04 and Debian 13. Real server addresses and credentials are excluded.

| Case | Result |
|---|---|
| All-in-one install from scratch, then a second run: `changed=0`; persistent-profile workspace and running session | Passed |
| All-in-one uninstall, then reinstall over the existing `kasm_dir` (play recap `failed=0`) | Passed |
| Cluster install (manager plus two agents); second pass `changed=0` | Passed, with one transient `changed=2` in `kasm_server` on the second pass of one agent; not reproduced in the next two passes, cause not established |
| Manager uninstall; second run `changed=0` | Passed |
| Agent uninstall and reinstall, both agents: the agent's row is removed from the manager registry before the uninstall ends; no duplicate row after the reinstall | Passed |
| Reboot with an active session: the session returns to `running` on both nodes | Passed |
| Restart of the `kasm` container with the session open: the database still reports `running` and the session container is gone; the recovery units bring the session back only when started by hand | Documented as a known limit |
| `kasm_agent` AGT-07: the manager reaches port 443 of the agent, another agent is blocked; a second run `changed=0` | Passed; persistence through a Docker restart not verified |
| Release workflow dry run (manual run on the release branch): all jobs passed, Galaxy publication skipped | Passed |

Not run in this cycle: the all-in-one node with TLS, and the Contabo node.

Known limits are listed in the 0.3.0 entry of the [CHANGELOG](CHANGELOG.md).

## Release 0.3.1 test run: Docker restart and agent uninstall (2026-12-07)

Run on disposable LXD VMs (Kasm 1.19.0, no-TLS, Ubuntu 24.04) with the `release/0.3.1` code: one manager and one agent. Real server addresses and credentials are excluded.

| Case | Result |
|---|---|
| Manager: stop and start Docker without the `docker.service` Wants link | `kasm.service` stays inactive (expected failure of the baseline) |
| Manager: stop and start Docker with the link | `kasm.service` active, containers up |
| Agent: stop and start Docker without the link | `kasm.service` stays inactive (expected failure of the baseline) |
| Agent: stop and start Docker with the link | `kasm.service` active, `kasm_agent` running |
| Agent: second pass of the role on an installed agent (marker present) | `changed=0` |
| Agent uninstall: the row is gone from the manager's `servers` table | Passed |
| `uninstall_kasm_and_docker.yml` on an agent with the rclone plugin enabled | Passed with the fixed playbook; the previous version was not run against the plugin |

Not run in this cycle: `kasm_workspace` categories against a live server (fixed in code in #32).

## Automated checks

CI and the release workflow run:

- `ansible-lint` and `yamllint`.
- Collection archive inspection and clean-install validation (`scripts/check-build.sh`).
- Syntax checks for documented playbooks (`scripts/check-examples.sh`).
- Molecule for `linux_user`, `student` and `kasm_credentials`.

The local release gates passed on 2026-11-04: lint, package checks, all 50 documented plays, and all three Molecule scenarios. The Galaxy importer reported three warnings; Molecule reported environment/deprecation warnings, with no scenario failures. This is local verification, not a report of a new CI run or real-server deployment.

The release workflow also checks that a pushed `vX.Y.Z` tag matches `galaxy.yml`. A manual workflow run is a dry run; Galaxy publication requires the `GALAXY_API_KEY` secret. See [`CONTRIBUTING.md`](CONTRIBUTING.md) for the local commands and release procedure.

## End-to-end testing

The 2026-11-03/04 local E2E cycle used disposable LXD VMs and covered no-TLS installation, idempotence, user/workspace lifecycle, privileged DinD, and uninstall/reinstall. A separate real-server E2E on Rocky Linux 10.2 with Kasm 1.19.0 passed Let's Encrypt installation, trusted HTTPS, idempotent reinstall, user access, and a nested Docker run.

The first post-session reboot left the existing Kasm session record but stopped its container. An initial recovery-unit attempt also started too early, before Kasm's API, manager, and agent were healthy; the container exited 137. The helper now waits for those components and verifies the existing container remains running.

A second reboot verified automatic recovery: systemd completed successfully, the same session/container returned to `running`, and its home marker, cached `alpine:3.20` image, and nested Docker daemon remained available. The post-reboot `kasm_session` rerun returned `changed=0`; HTTPS returned HTTP 200 with trusted TLS. The user confirmed the workspace opened before this reboot; visual resume after the second reboot remains unchecked. The Compose workload and restart-time measurement remain unverified.

## Real-server E2E: Rocky Linux 10 + TLS — session recovery verified

The server remains available with TLS. One existing session was retained; no replacement session was created. Real server addresses and credentials are excluded from this matrix.

## Real-server E2E: kasm_workspace (0.2.2)

Test server: Kasm 1.19.0 in single-image layout (`kasm` container with `kasm_db` inside), one workspace image of 3.6 GB
pulled from Docker Hub. Real server addresses are excluded from this matrix.

Verified with the role from the 0.2.2 code:

- Create a workspace with an image and a name: OK.
- Rerun with the same image and name: reuses it, no new record, `changed=1` only for copying the script.
- Second workspace on the same image with another name: created; deleting it by name removes only that record and
  keeps the Docker image (another workspace uses it).
- Re-run against the published 0.2.2 from Galaxy (installed in the test directory): reuse by name OK; a second
  workspace on the same image with another name is created (several workspaces per image is the intended 0.2.2
  behaviour, so this step must not fail); deleting one by name keeps the image; the record left over by an earlier
  mistake in the test script was deleted.
- Full create/delete cycle with the updated `absent` playbook: OK.

Found and fixed during these tests: the `absent` path ran `kasm_docker_image`, whose `rmi` deleted the image from the
DinD cache even when another workspace used it. Removed from the playbook in 0.2.2.

Not verified: a session started from a second workspace on the same image (autostart and real session), a name already
used by a different image (checked only by reading the code), and opening repositories inside a session.

## API key bootstrap and prune mode through the API (`kasm_api_key`, `kasm_server`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-api-key-bootstrap`, with a full uninstall and install (`run-f8.sh`). Single-host run; the manager and agent paths were not tested on real nodes.

| Case | Result |
|---|---|
| Install: `kasm_api_key` runs before the image pre-pull and creates the key | Passed |
| Second run reuses the key: bootstrap `changed=0` | Passed |
| Key rejected by Kasm (401) after the `api_configs` row is dropped: the key is regenerated | Passed |
| Prune set to `Aggressive` is changed back to `No Prune` through `update_server` (API and `servers` agree) | Passed |
| Rerun after the prune change: `changed=0` | Passed |
| `kasm_workspace` with the key file removed: the bootstrap creates the key again, then the workspace is created | Passed (behaviour documented; the guidance message is not reached through the role) |

The guidance message («Run kasm_api_key first») is only reached when `create_workspace.sh` runs without the key file, because `kasm_workspace` runs the bootstrap first.

## Group settings through the admin API (`kasm_group`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-group-settings-api`. Single node.

| Case | Result |
|---|---|
| Read the settings of the `All Users` group with `get_settings_group` | Passed |
| `update_settings_group` on an existing setting, then read back | Passed |
| New group (no settings rows): the role adds the 8 settings with `add_settings_group`, with the same names, values and types | Passed |
| Rerun on the new group with the same variables: `changed=0` | Passed |
| Update path through the role: `allow_kasm_downloads` changed to `false` and back to `true`, one `changed` each | Passed |
| `All Users` with the default values: `changed=0` | Passed |

Notes from the probe: `add_settings_group` needs a `group_setting_id` that exists for another group; it creates a row for the target group with that setting's name. The web UI calls the same endpoints. A group name with spaces must go in JSON in `-e` (the earlier `-e name=F9 Settings` created a group called `F9`).

## Keepalive action `stop` (`kasm_group`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `feature/kasm-group-keepalive-stop`.

| Case | Result |
|---|---|
| `kasm_group_keepalive_action: stop` written to a group and read back from the database | Passed |
| Value outside `pause`, `stop`, `delete`: the role fails before calling Kasm, with the message | Passed |
| Test group restored to `pause` | Passed |

Expiry with `stop` (2026-12-06, Kasm 1.19.0 test server, 60 s keepalive set on the test group, one real desktop session of a probe user without any client connected).

The keepalive date recorded was 11:10:00 and the expiration date 11:11:00 (VM clock). From the first sample at 11:12:17, sampled every 20 s for four minutes:

| Time (VM clock) | `kasms.operational_status` | Container |
|---|---|---|
| 11:12:17 to 11:14:18 | `stopped` | `Exited (0)`, no restart |

So with `stop` the session ends in `stopped` and its container exits; the disk is kept, as the role documents. The one-hour default was not tested.

## Idempotent boot-time recovery unit (`kasm_session`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0, no-TLS), branch `fix/kasm-session-canonical-id`.

| Case | Before | After |
|---|---|---|
| Launch (`present`), first run: recovery unit installed | `changed` | `changed` |
| Second run on the same session: unit | `changed=1` (the session id changed form) | `changed=0` |
| Third run | `changed=0` | `changed=0` |
| Unit `ExecStart` container id matches the running container | Yes | Yes |

Cause: `request_kasm` returns the session id with dashes, and the list of existing sessions returns it without them. The unit embeds the id, so the first run after a launch wrote a different unit. The id is now stored with dashes in every case.

## AppArmor user namespace drop-in on uninstall (`kasm_uninstall`, layout `allinone`)

Checked on 2026-12-06 on the disposable test VM (Kasm 1.19.0), branch `fix/kasm-uninstall-userns-sysctl`. The new tasks were run on their own (not the whole uninstall, which would remove the Kasm install of the test VM).

| Case | Result |
|---|---|
| Drop-in present with `=0` and runtime `0`: drop-in removed, runtime back to `1` | Passed (`changed=2`) |
| Second run: nothing to do | Passed (`changed=0`) |
