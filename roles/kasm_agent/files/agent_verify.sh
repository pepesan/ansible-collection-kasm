#!/usr/bin/env bash
# Checks that the agent registered with the manager and sends heartbeats, then
# writes the role marker. The installation itself is done by
# fix_and_install_kasm.sh (kasm role), which only verifies that the containers
# are up; registration is only visible in the agent's logs.
set -u

marker=${KASM_AGENT_MARKER:?}
manager=${KASM_MANAGER_HOSTNAME:?}

verify_agent() {
  local attempt
  for attempt in $(seq 1 24); do
    if docker logs --tail 200 kasm_agent 2>&1 |
       grep -Eiq 'invalid.*token|unauthorized|registration.*(fail|error)|failed.*(register|manager)|unable to register'; then
      echo "Kasm agent registration failed; verify the manager is reachable and kasm_manager_token is valid." >&2
      return 1
    fi
    if [ "$(docker inspect -f '{{.State.Health.Status}}' kasm_agent 2>/dev/null)" = healthy ] &&
       docker logs --tail 200 kasm_agent 2>&1 | grep -Eiq 'Finished heartbeat'; then
      touch "$marker"
      chmod 600 "$marker"
      return 0
    fi
    sleep 5
  done
  echo "Kasm agent did not become healthy with a completed heartbeat; inspect /var/log/kasm-agent-install.log and docker logs kasm_agent." >&2
  return 1
}

if ! docker ps --format '{{.Names}}' | grep -qx kasm_agent; then
  if ! getent hosts "$manager" >/dev/null 2>&1 || ! timeout 5 bash -c "</dev/tcp/$manager/443" 2>/dev/null; then
    echo "Kasm manager $manager is unreachable on TCP 443; agent was not marked installed." >&2
  else
    echo "Kasm agent container is not running; inspect /var/log/kasm-agent-install.log." >&2
  fi
  exit 1
fi

verify_agent
exit $?
