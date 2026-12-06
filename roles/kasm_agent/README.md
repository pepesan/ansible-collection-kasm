# pepesan.kasm.kasm_agent

Installs Kasm Workspaces on a host as a remote agent and registers it with an already-installed manager. The role invokes `pepesan.kasm.docker`; install third-party roles first with `ansible-galaxy role install -r requirements.yml`.

## Required variables

| Variable | Default | Description |
|---|---|---|
| `kasm_manager_hostname` | unset | Manager FQDN; required. |
| `kasm_manager_token` | read from `{{ kasm_credentials_dir }}/<manager-fqdn>-manager-token.pass` | Registration token. Prefer the control-node credential file; overrides are hidden from Ansible logs. |

## Optional variables

| Variable | Default | Description |
|---|---|---|
| `kasm_version` | `1.19.0` | Kasm release version; keep equal to the manager's version. |
| `kasm_dir` | `/opt/kasm` | Release and support-file directory. |
| `kasm_base_domain` | `example.com` | Domain suffix when deriving the public agent name. |
| `kasm_agent_public_hostname` | `inventory_hostname` when it is an FQDN, otherwise `{{ node_name }}.{{ kasm_base_domain }}` | Agent hostname registered with Kasm. |
| `kasm_credentials_dir` | `$KASM_DATA_DIR/.credentials` or `{{ playbook_dir }}/data/.credentials` | Control-node credential directory. |
| `kasm_agent_install_state` | `/opt/kasm/.pepesan_installer_state_agent` | Marker of `fix_and_install_kasm.sh` (containers up). Separate from the role marker, which is written only after registration is verified. |
| `kasm_agent_restrict_443_to_manager` | `false` | Drops inbound TCP 443 from any address except the manager, on the public interface, with a rule in `DOCKER-USER` (`/usr/local/sbin/kasm-restrict-443`). The manager IP is resolved on the agent. `kasm-agent-443.service` reapplies the rule when Docker starts. UFW and firewalld are not used: their INPUT rules do not filter the traffic Docker publishes. IPv4 only; the role must be run again if the manager address changes. |

The role saves `install.sh --help` to `{{ kasm_dir }}/install-help.txt` and reads the EULA flag that installer advertises. It then installs the agent through [`fix_and_install_kasm.sh`](../kasm/files/fix_and_install_kasm.sh), the same script the manager and all-in-one roles use. That script retries the installer up to three times, re-enables Docker plugins left disabled by the startup race, and decides success by the containers that must be up (`kasm_agent` and `kasm_proxy`).

The installer is run with `--ignore-dep-failures` (it does not wait for the "Would you like to continue (y/n)?" prompt when an optional dependency such as v4l2loopback fails) and `--no-swap-check` (it does not ask about creating a swap partition). Without them the run waits forever on `/dev/tty`. The registration token is an installer argument, so the install task runs with `no_log`.

Two markers, with different meanings:

- `kasm_agent_install_state` (default `/opt/kasm/.pepesan_installer_state_agent`): written by `fix_and_install_kasm.sh` once the containers are up. The role removes a stale one before installing when the `kasm_agent` container is not running.
- `kasm_agent_marker` (default `/opt/kasm/.pepesan_install_complete_agent`): written only after `agent_verify.sh` sees the agent healthy and sending heartbeats (`Finished heartbeat` in its logs), with no registration error. A failed registration leaves no marker.

A second run skips installation when `kasm_agent_marker` exists. If the `kasm_agent` container is already running but the marker is missing, the role only verifies registration and does not reinstall.

The installer output goes to `/var/log/kasm-agent-install.log` (mode `0600`, root only). The install task has `no_log` so the token never appears in Ansible's output. On failure, the role reports the last lines of that log with the token value replaced.

## Example

```yaml
- hosts: kasm_agents
  become: true
  roles:
    - role: pepesan.kasm.kasm_agent
      vars:
        kasm_manager_hostname: manager.example.com
```

The token file is read on the Ansible control node and should be mode `0600`. An incorrect token or an unreachable manager makes the run fail and does not create `kasm_agent_marker`. The failure message shows the last lines of `/var/log/kasm-agent-install.log` with the token value replaced.

**Known limit:** if the first run installed `kasm_agent` with a wrong token, the container keeps running and retrying with that token. A later run with the right token finds the container running and only verifies, so it keeps failing. To recover, remove the agent with [`kasm_uninstall`](../kasm_uninstall/README.md) (layout `agent`) and run the role again. Deregistering the agent from the manager is still a manual step in the Kasm UI.
