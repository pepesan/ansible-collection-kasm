#!/usr/bin/env bash
# Persistent API key for Kasm's public and admin API. Created once per server
# and reused afterwards. Creating it needs the database (api_configs and
# group_permissions), which is the only SQL left on the API path; everything
# else goes through the API.
#
# Env: KASM_DIR (default /opt/kasm), KASM_URL (default https://127.0.0.1:443),
#      KASM_DB_EXEC (default "docker exec kasm docker exec kasm_db").
# Output: ">> Created ..." when a new key was written, ">> Reusing ..." otherwise.

set -euo pipefail

KASM_DIR="${KASM_DIR:-/opt/kasm}"
KASM_URL="${KASM_URL:-https://127.0.0.1:443}"
KASM_DB_EXEC="${KASM_DB_EXEC:-docker exec kasm docker exec kasm_db}"

API_KEY_FILE="${KASM_DIR}/.kasm_api_key.json"
API_KEY_LOCK="${API_KEY_FILE}.lock"
API_KEY_NAME="ansible-managed-kasm-api"

PSQL() {
  # Unquoted on purpose: KASM_DB_EXEC is a multi-word command prefix.
  # shellcheck disable=SC2086
  ${KASM_DB_EXEC} psql -U kasmapp -d kasm "$@"
}

# Prints the HTTP status of a get_servers call with the stored key: the code,
# or 0 when the API does not answer yet (connection refused, timeout).
api_status() {
  python3 - "$API_KEY_FILE" "$KASM_URL" <<'PYEOF'
import json, ssl, sys, urllib.error, urllib.request
path, url = sys.argv[1], sys.argv[2]
key = json.load(open(path))
body = json.dumps({"api_key": key["api_key"], "api_key_secret": key["api_key_secret"]}).encode()
req = urllib.request.Request(url.rstrip("/") + "/api/public/get_servers", body,
                             {"Content-Type": "application/json"})
try:
    print(urllib.request.urlopen(req, context=ssl._create_unverified_context(), timeout=15).status)
except urllib.error.HTTPError as err:
    print(err.code)
except (urllib.error.URLError, OSError):
    print(0)
PYEOF
}

# Waits for the API to answer with the stored key (up to 5 minutes).
wait_for_status() {
  local status=0
  for _ in $(seq 1 60); do
    status=$(api_status)
    [ "$status" != 0 ] && break
    sleep 5
  done
  echo "$status"
}

create_key() {
  echo ">> Generating a new API key..."
  # Random strings from Python's secrets module: a /dev/urandom pipeline into
  # head breaks under pipefail (SIGPIPE).
  random_string() { python3 -c "import secrets, string; print(''.join(secrets.choice(string.ascii_letters + string.digits + '$2') for _ in range($1)))"; }
  NEW_API_KEY=$(random_string 12 '')
  NEW_API_KEY_SECRET=$(random_string 32 '')
  SALT=$(random_string 36 '-')
  HASH=$(echo -n "${NEW_API_KEY_SECRET}${SALT}" | sha256sum | cut -d' ' -f1)

  echo ">> Removing any leftovers of a previous API key with the same name, if any..."
  PSQL -c "DELETE FROM api_configs WHERE name='${API_KEY_NAME}';"

  echo ">> Inserting the API key into the database..."
  PSQL -c "
    INSERT INTO api_configs (name, api_key, api_key_secret_hash, salt, enabled, read_only, created)
    VALUES ('${API_KEY_NAME}', '${NEW_API_KEY}', '${HASH}', '${SALT}', true, false, now());
  "
  API_ID=$(PSQL -t -c \
    "SELECT api_id FROM api_configs WHERE name='${API_KEY_NAME}';" | tr -d ' ')
  # Permission 200 ("Administrators", create_image/get_images) to create
  # workspaces, and permission 100 ("All Users", request_kasm/get_kasm_status/
  # destroy_kasm) so this same key can also validate that a real session comes
  # up. Both are group-level permissions.
  PSQL -c "
    INSERT INTO group_permissions (permission_id, api_id) VALUES (200, '${API_ID}');
    INSERT INTO group_permissions (permission_id, api_id) VALUES (100, '${API_ID}');
  "

  TMP_API_KEY_FILE="${API_KEY_FILE}.tmp"
  python3 -c "import json; json.dump({'api_key': '${NEW_API_KEY}', 'api_key_secret': '${NEW_API_KEY_SECRET}'}, open('${TMP_API_KEY_FILE}', 'w'))"
  chmod 600 "$TMP_API_KEY_FILE"
  mv "$TMP_API_KEY_FILE" "$API_KEY_FILE"  # atomic within the same filesystem

  sleep 2
  echo ">> Created persistent API key (${API_KEY_FILE})"
}

# A blocking flock serialises the check-or-create: with forks or several
# playbooks against the same host, two runs could both see "no file" at once
# and insert two keys in parallel.
(
  flock -x 200
  if [ ! -f "$API_KEY_FILE" ]; then
    create_key
  else
    status=$(wait_for_status)
    case "$status" in
      200)
        echo ">> Reusing persistent API key (${API_KEY_FILE})" ;;
      401)
        # The file survived but its row is gone (for example after a reinstall
        # that kept KASM_DIR): regenerate it.
        echo ">> The stored API key is rejected (401): it no longer exists in Kasm."
        create_key ;;
      *)
        echo "ERROR: the stored API key answered HTTP ${status} at ${KASM_URL}; not regenerating it." >&2
        exit 1 ;;
    esac
  fi
) 200>"$API_KEY_LOCK"

# Final check: the key in place must work before anything depends on it.
status=$(wait_for_status)
if [ "$status" != 200 ]; then
  echo "ERROR: the API key answered HTTP ${status} after bootstrap at ${KASM_URL}." >&2
  exit 1
fi
