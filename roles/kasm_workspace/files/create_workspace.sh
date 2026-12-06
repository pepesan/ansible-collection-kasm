#!/bin/bash
# Creates (or reuses, if it already exists) a workspace in Kasm, without
# touching the rest of the deployment (does not reinstall Kasm, does not
# touch swapfile/docker compose). Parameterised generalisation of the
# original one-off workspace setup script, so additional workspaces can be
# created on top of an already-deployed Kasm instance.

set -e

KASM_URL="https://127.0.0.1:443"
IMAGE_NAME="${KASM_IMAGE:?ERR: KASM_IMAGE is required (e.g. user/image:1.0)}"
[[ "$IMAGE_NAME" != *:* ]] && IMAGE_NAME="${IMAGE_NAME}:latest"

WORKSPACE_NAME="${KASM_WORKSPACE_NAME:?ERR: KASM_WORKSPACE_NAME is required}"
WORKSPACE_DESC="${KASM_WORKSPACE_DESC:-$WORKSPACE_NAME}"

case "${KASM_PRIVILEGED:-false}" in
  true|True|TRUE|yes|1)  PRIVILEGED="True" ;;
  false|False|FALSE|no|0) PRIVILEGED="False" ;;
  *)
    echo "ERR invalid KASM_PRIVILEGED value: '${KASM_PRIVILEGED}' (use true or false)" >&2
    exit 1
    ;;
esac

CORES="${KASM_CORES:-2}"
MEMORY_GB="${KASM_MEMORY_GB:-4}"
MEMORY=$(( MEMORY_GB * 1024 * 1024 * 1024 ))
GPU_COUNT="${KASM_GPU_COUNT:-0}"
SESSION_TIME_LIMIT="${KASM_SESSION_TIME_LIMIT:-}"
CATEGORY="${KASM_CATEGORY:-}"
ENABLED="${KASM_ENABLED:-true}"
case "$ENABLED" in
  true|True|TRUE|yes|1)  ENABLED_PY="True" ;;
  false|False|FALSE|no|0) ENABLED_PY="False" ;;
  *) echo "ERR invalid KASM_ENABLED value" >&2; exit 1 ;;
esac

# Path on the HOST (inside Kasm's DinD) mounted as the user's persistent home
# directory across sessions. Must contain {username} or {user_id}. Empty = no
# persistence. Grouped under the "profile" family of settings.
PERSISTENT_PROFILE_PATH="${KASM_PERSISTENT_PROFILE_PATH:-}"
# Changing the profile path of an existing workspace is opt-in (see
# converge_workspace): it does not move the directories already on disk.
UPDATE_PROFILE_PATH="${KASM_UPDATE_PROFILE_PATH:-false}"

# Session Staging (optional): pre-warms N containers of this workspace so
# they're ready before a user connects, instead of a cold start on request.
# Configured through the public API (get_zones, get_staging_configs,
# create_staging_config, update_staging_config). Grouped under the "group"
# family (zone/group-level settings), since staging is configured per zone,
# not per workspace alone.
STAGING_ENABLED="${KASM_STAGING_ENABLED:-false}"
STAGING_NUM_SESSIONS="${KASM_STAGING_NUM_SESSIONS:-1}"
STAGING_EXPIRATION_HOURS="${KASM_STAGING_EXPIRATION_HOURS:-24}"
STAGING_ZONE_NAME="${KASM_STAGING_ZONE_NAME:-default}"

# Autostart (optional): launches one session of this workspace for a given
# Kasm user right after creating/reusing the workspace, so that user's first
# login finds a session already running instead of a cold start.
AUTOSTART_ENABLED="${KASM_AUTOSTART_ENABLED:-false}"
AUTOSTART_USER="${KASM_AUTOSTART_USER:-user@kasm.local}"
AUTOSTART_TIMEOUT_SECONDS="${KASM_AUTOSTART_TIMEOUT_SECONDS:-600}"

# This script runs on the host and talks to Kasm with curl. Minimal images
# (for example Debian cloud images) do not ship it: fail at once with a clear
# message instead of waiting forever.
command -v curl >/dev/null 2>&1 || { echo "ERR curl is not installed on this host (install it, e.g. apt-get install curl)" >&2; exit 1; }

echo ">> Waiting for the Kasm service at ${KASM_URL} (max ${KASM_WAIT_SECONDS:-300}s)..."
WAITED=0
until curl -sk --fail "${KASM_URL}" -o /dev/null; do
  if [ "$WAITED" -ge "${KASM_WAIT_SECONDS:-300}" ]; then
    echo "ERR Kasm did not answer at ${KASM_URL} after ${WAITED}s" >&2
    exit 1
  fi
  echo "Waiting for Kasm..."
  sleep 5
  WAITED=$((WAITED + 5))
done
echo ">> Kasm is ready. Proceeding..."

PSQL() {
  # Unquoted on purpose: KASM_DB_EXEC is a multi-word command prefix.
  # shellcheck disable=SC2086
  ${KASM_DB_EXEC:-docker exec kasm docker exec kasm_db} psql -U kasmapp -d kasm "$@"
}

# Staging through the public API: zone lookup (get_zones, which also gives the
# zone's proxy_hostname and allow_origin_domain), the existing config
# (get_staging_configs), then
# create_staging_config or update_staging_config. The request is wrapped in
# "target_staging_config" (verified on Kasm 1.19.0). Problems are warnings:
# the workspace is already created at this point.
configure_staging() {
  local IMAGE_ID="$1"
  [ "$STAGING_ENABLED" != "true" ] && return 0

  echo ""
  echo ">> Configuring Session Staging (${STAGING_NUM_SESSIONS} pre-warmed session(s))..."
  KASM_URL="$KASM_URL" API_KEY="$API_KEY" API_KEY_SECRET="$API_KEY_SECRET" \
  IMAGE_ID="$IMAGE_ID" STAGING_ZONE_NAME="$STAGING_ZONE_NAME" \
  STAGING_NUM_SESSIONS="$STAGING_NUM_SESSIONS" \
  EXPIRATION_SECONDS="$(( STAGING_EXPIRATION_HOURS * 3600 ))" \
  python3 - <<'PYEOF' || echo "WARNING Staging: unexpected error talking to Kasm. Workspace created, but WITHOUT staging." >&2
import json, os, ssl, sys, urllib.request

env = os.environ
API = env["KASM_URL"] + "/api/public/"
CREDS = {"api_key": env["API_KEY"], "api_key_secret": env["API_KEY_SECRET"]}
# Localhost, self-signed certificate of the Kasm instance on this same host.
CTX = ssl._create_unverified_context()


def call(endpoint, body):
    req = urllib.request.Request(
        API + endpoint,
        data=json.dumps({**CREDS, **body}).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, context=CTX, timeout=60) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    if "error_message" in data:
        raise RuntimeError(data["error_message"])
    return data


def same_id(a, b):
    # get_zones/get_staging_configs/get_images may print UUIDs with or without dashes.
    return str(a or "").replace("-", "").lower() == str(b or "").replace("-", "").lower()


try:
    zone = next((z for z in call("get_zones", {})["zones"]
                 if z.get("zone_name") == env["STAGING_ZONE_NAME"]), None)
    if zone is None:
        print("WARNING Zone '%s' does not exist. Staging not configured." % env["STAGING_ZONE_NAME"], file=sys.stderr)
        sys.exit(0)
    # Kasm refuses staging while any of these zone fields is the dynamic
    # $request_host$ (the manager answers "not compatible with session staging").
    dynamic = [f for f in ("proxy_hostname", "allow_origin_domain", "upstream_auth_address")
               if "$request_host$" in str(zone.get(f) or "")]
    if dynamic:
        zone_name = env["STAGING_ZONE_NAME"]
        print("WARNING Zone '%s' uses $request_host$ in: %s." % (zone_name, ", ".join(dynamic)), file=sys.stderr)
        print("        Kasm does not allow session staging while these zone fields use", file=sys.stderr)
        print("        $request_host$. This does not change that global setting", file=sys.stderr)
        print("        automatically from here (it affects every workspace, not just", file=sys.stderr)
        print("        this one). To enable staging, set a fixed domain in each of those", file=sys.stderr)
        print("        fields from the admin panel (Zones -> %s), or request" % zone_name, file=sys.stderr)
        print("        that change explicitly. Workspace created, but WITHOUT staging.", file=sys.stderr)
        sys.exit(0)

    num_sessions = int(env["STAGING_NUM_SESSIONS"])
    expiration = int(env["EXPIRATION_SECONDS"])
    existing = [c for c in call("get_staging_configs", {})["staging_configs"]
                if same_id(c.get("zone_id"), zone["zone_id"]) and same_id(c.get("image_id"), env["IMAGE_ID"])]
    if existing:
        call("update_staging_config", {"target_staging_config": {
            "staging_config_id": existing[0]["staging_config_id"],
            "num_sessions": num_sessions,
            "expiration": expiration,
        }})
        verb = "updated"
    else:
        call("create_staging_config", {"target_staging_config": {
            "zone_id": zone["zone_id"],
            "image_id": env["IMAGE_ID"],
            "num_sessions": num_sessions,
            "expiration": expiration,
        }})
        verb = "configured"
    print("OK Staging %s: %d pre-warmed session(s), expiration %dh." % (verb, num_sessions, expiration // 3600))
except (RuntimeError, OSError, KeyError, ValueError) as err:
    print("WARNING Staging not configured: %s. Workspace created, but WITHOUT staging." % err, file=sys.stderr)
PYEOF
}

# Converges an EXISTING workspace in place through the public API
# (update_image, verified on Kasm 1.19.0): same image_id, so its persistent
# profile and the sessions of other workspaces are kept. Only the fields that
# differ are sent, in one call. Sessions already open keep the values they were
# created with; new sessions use the new ones.
#
# Empty optional values (category, session time limit, profile path) mean "not
# managed": they never clear an existing value.
# Changing the profile path of a workspace that already has profiles needs
# KASM_UPDATE_PROFILE_PATH=true, and it does NOT move the existing directories.
converge_workspace() {
  local IMAGE_ID="$1" OUT
  OUT=$(KASM_URL="$KASM_URL" API_KEY="$API_KEY" API_KEY_SECRET="$API_KEY_SECRET" \
    IMAGE_ID="$IMAGE_ID" WORKSPACE_NAME="$WORKSPACE_NAME" WORKSPACE_DESC="$WORKSPACE_DESC" \
    CORES="$CORES" MEMORY="$MEMORY" GPU_COUNT="$GPU_COUNT" PRIVILEGED="$PRIVILEGED" \
    ENABLED_PY="$ENABLED_PY" CATEGORY="$CATEGORY" SESSION_TIME_LIMIT="$SESSION_TIME_LIMIT" \
    PERSISTENT_PROFILE_PATH="$PERSISTENT_PROFILE_PATH" UPDATE_PROFILE_PATH="$UPDATE_PROFILE_PATH" \
    python3 - <<'PYEOF'
import json, os, ssl, sys, urllib.request

env = os.environ
API = env["KASM_URL"] + "/api/public/"
CREDS = {"api_key": env["API_KEY"], "api_key_secret": env["API_KEY_SECRET"]}
# Localhost, self-signed certificate of the Kasm instance on this same host.
CTX = ssl._create_unverified_context()


def call(endpoint, body):
    req = urllib.request.Request(
        API + endpoint,
        data=json.dumps({**CREDS, **body}).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, context=CTX, timeout=60) as resp:
        return json.loads(resp.read().decode("utf-8"))


def warn(text):
    print("WARNING " + text, file=sys.stderr)


image_id = env["IMAGE_ID"]
images = call("get_images", {}).get("images", [])
cur = next((i for i in images if i.get("image_id") == image_id), None)
if cur is None:
    print("ERR workspace " + image_id + " not found", file=sys.stderr)
    sys.exit(1)

target = {"image_id": image_id}
changes = []


def want(field, value, current, label=None):
    if value != current:
        target[field] = value
        changes.append("%s %s -> %s" % (label or field, current, value))


want("cores", float(env["CORES"]), cur.get("cores"))
want("memory", int(env["MEMORY"]), cur.get("memory_bytes"), "memory_bytes")
want("gpu_count", int(env["GPU_COUNT"]), cur.get("gpu_count"))
want("enabled", env["ENABLED_PY"] == "True", cur.get("enabled"))
want("description", env["WORKSPACE_DESC"], cur.get("description"))

if env["SESSION_TIME_LIMIT"]:
    want("session_time_limit", int(env["SESSION_TIME_LIMIT"]), cur.get("session_time_limit"))

if env["CATEGORY"] and env["CATEGORY"] not in (cur.get("categories") or []):
    # Kasm 1.19 takes "categories" as a newline-separated string (a JSON list
    # makes the server answer HTTP 500). Keep the categories already assigned
    # and add the configured one.
    current_categories = cur.get("categories") or []
    wanted = current_categories + [env["CATEGORY"]]
    target["categories"] = "\n".join(wanted)
    changes.append("categories %s -> %s" % (", ".join(current_categories) or "-", ", ".join(wanted)))

# update_image does not keep persistent_profile_path when it is not sent (a
# partial update sets it to null), so it is always sent: the new value only
# when the flag allows it, otherwise the one already stored.
profile = env["PERSISTENT_PROFILE_PATH"]
stored_profile = cur.get("persistent_profile_path")
if profile and profile != (stored_profile or "") and env["UPDATE_PROFILE_PATH"] == "true":
    warn("profile path changed to %s. Existing profile directories were NOT moved." % profile)
    target["persistent_profile_path"] = profile
    changes.append("persistent_profile_path %s -> %s" % (stored_profile, profile))
elif profile and profile != (stored_profile or ""):
    warn("persistent profile path differs (current '%s', wanted '%s'). Not changed: set "
         "KASM_UPDATE_PROFILE_PATH=true to apply it (existing directories are not moved)."
         % (stored_profile or "none", profile))
    target["persistent_profile_path"] = stored_profile
elif stored_profile:
    target["persistent_profile_path"] = stored_profile

# privileged lives inside run_config. Edit a copy of the stored one so the
# environment and any other key set in the UI are kept, and keep the
# /dev/null -> renderD128 volume as create_image adds it.
stored_rc = cur.get("run_config") or {}
run_config = dict(stored_rc)
privileged = env["PRIVILEGED"] == "True"
run_config["privileged"] = privileged
volumes = dict(run_config.get("volumes") or {})
if privileged and int(env["GPU_COUNT"]) == 0:
    volumes["/dev/null"] = {
        "bind": "/dev/dri/renderD128", "mode": "rw", "uid": 1000, "gid": 1000,
        "required": True, "skip_check": True,
    }
else:
    volumes.pop("/dev/null", None)
if volumes:
    run_config["volumes"] = volumes
else:
    run_config.pop("volumes", None)
if run_config != stored_rc:
    target["run_config"] = json.dumps(run_config)
    changes.append("privileged %s -> %s" % (bool(stored_rc.get("privileged")), privileged))

if not changes:
    print("UNCHANGED")
    sys.exit(0)

resp = call("update_image", {"target_image": target})
if "image" not in resp:
    print("ERR update_image failed: " + str(resp.get("error_message") or "unexpected response"), file=sys.stderr)
    sys.exit(1)
print("UPDATED " + ", ".join(changes))
PYEOF
  ) || { echo "ERROR could not converge workspace '${WORKSPACE_NAME}' (see the message above)" >&2; exit 1; }

  case "$OUT" in
    UNCHANGED)
      echo "OK Workspace '${WORKSPACE_NAME}' with image ${IMAGE_NAME} is already configured. Skipping creation." ;;
    UPDATED\ *)
      echo "OK Workspace '${WORKSPACE_NAME}' updated: ${OUT#UPDATED } (same image_id). Sessions already open keep their previous values: close and reopen them to apply the new settings." ;;
    *)
      echo "ERROR unexpected convergence result: ${OUT}" >&2; exit 1 ;;
  esac
}

# Launches a session of this workspace for AUTOSTART_USER through the public
# request_kasm API (the persistent API key already holds permission 100, see
# below) and waits until it is "running". Idempotent: a row in "kasms" for
# the same user+image means a session already exists (Kasm deletes the row as
# soon as a session is destroyed), so nothing is launched twice. Never fails
# the workspace creation: problems here are warnings, like staging.
# Must be called after API_KEY/API_KEY_SECRET are set.
autostart_session() {
  [ "$AUTOSTART_ENABLED" != "true" ] && return 0

  echo ""
  echo ">> Autostart: launching a session of '${IMAGE_NAME}' for ${AUTOSTART_USER}..."
  # Public API only (get_users, get_images, get_kasms, request_kasm,
  # get_kasm_status). Problems are warnings: the workspace is already created.
  KASM_URL="$KASM_URL" API_KEY="$API_KEY" API_KEY_SECRET="$API_KEY_SECRET" \
  IMAGE_NAME="$IMAGE_NAME" WORKSPACE_NAME="$WORKSPACE_NAME" \
  AUTOSTART_USER="$AUTOSTART_USER" AUTOSTART_TIMEOUT_SECONDS="$AUTOSTART_TIMEOUT_SECONDS" \
  python3 - <<'PYEOF' || echo "WARNING Autostart: unexpected error talking to Kasm. No session launched." >&2
import json, os, ssl, sys, time, urllib.request

env = os.environ
API = env["KASM_URL"] + "/api/public/"
CREDS = {"api_key": env["API_KEY"], "api_key_secret": env["API_KEY_SECRET"]}
# Localhost, self-signed certificate of the Kasm instance on this same host.
CTX = ssl._create_unverified_context()


def call(endpoint, body):
    req = urllib.request.Request(
        API + endpoint,
        data=json.dumps({**CREDS, **body}).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, context=CTX, timeout=60) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    if "error_message" in data and endpoint != "request_kasm":
        raise RuntimeError("%s: %s" % (endpoint, data["error_message"]))
    return data


def norm(value):
    # get_users returns dashed UUIDs, get_images/get_kasms 32 hex digits.
    return str(value or "").replace("-", "").lower()


def warn(text):
    print("WARNING Autostart: " + text, file=sys.stderr)


def main():
    users = [u for u in call("get_users", {}).get("users", []) if u.get("username") == env["AUTOSTART_USER"]]
    if not users:
        warn("user '%s' does not exist. No session launched." % env["AUTOSTART_USER"])
        return
    user_id = users[0]["user_id"]

    # Match this workspace by image AND name: several workspaces may share an image.
    images = [i for i in call("get_images", {}).get("images", [])
              if i.get("name") == env["IMAGE_NAME"] and i.get("friendly_name") == env["WORKSPACE_NAME"]]
    if not images:
        warn("workspace '%s' (image '%s') is not registered. No session launched."
             % (env["WORKSPACE_NAME"], env["IMAGE_NAME"]))
        return
    image_id = images[0]["image_id"]

    existing = [k for k in call("get_kasms", {}).get("kasms", [])
                if norm(k.get("user_id")) == norm(user_id) and norm(k.get("image_id")) == norm(image_id)]
    if existing:
        print("OK Autostart: %s already has a session of this workspace (%s). Autostart session already running."
              % (env["AUTOSTART_USER"], existing[0]["kasm_id"]))
        return

    # persistent_profile_mode as kasm_session sends it: without it Kasm does not
    # mount the workspace profile and the session would not keep the user's files.
    timeout = int(env["AUTOSTART_TIMEOUT_SECONDS"])
    # Right after a workspace is registered Kasm answers "No resources are
    # available" for a while (the image is still being prepared): retry until the
    # timeout, as kasm_session does.
    elapsed, kasm_id, last_error = 0, None, ""
    while elapsed < timeout:
        launch = call("request_kasm", {"user_id": user_id, "image_id": image_id,
                                       "persistent_profile_mode": "Enabled"})
        kasm_id = launch.get("kasm_id")
        if kasm_id:
            break
        # Print only the error message: the rest of the response may carry a session token.
        last_error = launch.get("error_message") or "unexpected response"
        time.sleep(10)
        elapsed += 10
    if not kasm_id:
        warn("request_kasm did not return a kasm_id after %ds: %s" % (elapsed, last_error))
        return

    print(">> Autostart: session %s requested, waiting for it to be running (max %ds)..." % (kasm_id, timeout))
    status = ""
    while elapsed < timeout:
        reply = call("get_kasm_status", {"user_id": user_id, "kasm_id": kasm_id})
        status = reply.get("operational_status") or reply.get("kasm", {}).get("operational_status", "")
        if status == "running":
            print("OK Autostart session started: %s for %s (%ds)." % (kasm_id, env["AUTOSTART_USER"], elapsed))
            return
        time.sleep(5)
        elapsed += 5
    warn("session %s is not running after %ds (last status: '%s')." % (kasm_id, timeout, status or "unknown"))


try:
    main()
except (RuntimeError, OSError, KeyError, ValueError) as err:
    warn("%s. No session launched." % err)
PYEOF
}

# Persistent API key: generated once per server and reused on later workspace
# creations, instead of creating and destroying a new one each time (avoids
# churn in api_configs/group_permissions and lets other admin tooling, e.g.
# launching test sessions, reuse the same credential). Persisted outside the
# container, on the host, in a root-only-readable file; the plaintext secret
# only ever lives here (the DB only stores its hash, which is why it must be
# saved the first time).
API_KEY_FILE="${KASM_DIR:-/opt/kasm}/.kasm_api_key.json"
API_KEY_LOCK="${API_KEY_FILE}.lock"
API_KEY_NAME="ansible-managed-kasm-api"

# Same reasoning as the credentials CSV (update_credentials_csv.py): with
# forks>1 or several playbooks launched almost simultaneously against the
# same host, two runs could both see "file doesn't exist" at once and insert
# two API keys in parallel. A blocking flock serialises the check-or-create
# so only one wins and the rest reuse its result.
(
  flock -x 200
  if [ -f "$API_KEY_FILE" ]; then
    echo ">> Reusing persistent API key (${API_KEY_FILE})"
  else
    echo ">> No persistent API key yet: generating a new one..."
    NEW_API_KEY=$(cat /dev/urandom | tr -dc 'a-zA-Z0-9' | head -c 12)
    NEW_API_KEY_SECRET=$(cat /dev/urandom | tr -dc 'a-zA-Z0-9' | head -c 32)
    SALT=$(cat /dev/urandom | tr -dc 'a-zA-Z0-9-' | head -c 36)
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
    # workspaces, and permission 100 ("All Users",
    # request_kasm/get_kasm_status/destroy_kasm) so this same key can also
    # validate that a real session comes up after creating the workspace.
    # Both are group-level permissions.
    PSQL -c "
      INSERT INTO group_permissions (permission_id, api_id) VALUES (200, '${API_ID}');
      INSERT INTO group_permissions (permission_id, api_id) VALUES (100, '${API_ID}');
    "

    TMP_API_KEY_FILE="${API_KEY_FILE}.tmp"
    python3 -c "import json; json.dump({'api_key': '${NEW_API_KEY}', 'api_key_secret': '${NEW_API_KEY_SECRET}'}, open('${TMP_API_KEY_FILE}', 'w'))"
    chmod 600 "$TMP_API_KEY_FILE"
    mv "$TMP_API_KEY_FILE" "$API_KEY_FILE"  # atomic within the same filesystem

    sleep 2
  fi
) 200>"$API_KEY_LOCK"

API_KEY=$(python3 -c "import json; print(json.load(open('${API_KEY_FILE}'))['api_key'])")
API_KEY_SECRET=$(python3 -c "import json; print(json.load(open('${API_KEY_FILE}'))['api_key_secret'])")

# Existence check via Kasm's public get_images API (Images View permission,
# already granted to this key via permission 200 above) instead of a direct
# SQL query — get_images has no server-side name filter documented, so the
# match is done client-side in Python over the full list.
echo ">> Checking whether the workspace already exists..."
# A workspace is identified by image AND display name (`friendly_name`): several
# workspaces may share one image (different editions of a course). Rules:
#   - same image and same name  -> reuse it (idempotent re-run)
#   - same name, other image    -> error: the name is already taken
#   - otherwise                 -> create a new workspace
MATCHES=$(curl -sk -X POST "${KASM_URL}/api/public/get_images" \
  -H "Content-Type: application/json" \
  -d "{\"api_key\": \"${API_KEY}\", \"api_key_secret\": \"${API_KEY_SECRET}\"}" \
  | IMAGE_NAME="${IMAGE_NAME}" WORKSPACE_NAME="${WORKSPACE_NAME}" python3 -c '
import sys, json, os
data = json.load(sys.stdin)
target_image = os.environ["IMAGE_NAME"]
target_name = os.environ["WORKSPACE_NAME"]
images = data.get("images", [])
both = next((i for i in images if i.get("name") == target_image and i.get("friendly_name") == target_name), None)
by_name = next((i for i in images if i.get("friendly_name") == target_name), None)
print("\t".join([
    both["image_id"] if both else "",
    by_name["image_id"] if by_name else "",
    by_name["name"] if by_name else "",
]))
')
SAME_ID=$(printf '%s' "$MATCHES" | cut -f1)
NAME_MATCH_ID=$(printf '%s' "$MATCHES" | cut -f2)
NAME_MATCH_IMAGE=$(printf '%s' "$MATCHES" | cut -f3)

if [ -n "$SAME_ID" ]; then
  converge_workspace "$SAME_ID"
  configure_staging "$SAME_ID"
  autostart_session
  exit 0
fi

if [ -n "$NAME_MATCH_ID" ]; then
  echo "ERR A workspace named '${WORKSPACE_NAME}' already exists with image ${NAME_MATCH_IMAGE}. Refusing to create another one named the same for ${IMAGE_NAME}; use a different name." >&2
  exit 1
fi

echo ">> Creating workspace '${WORKSPACE_NAME}' (image ${IMAGE_NAME}, cores=${CORES}, memory=${MEMORY_GB}GB, privileged=${PRIVILEGED})..."
PAYLOAD=$(PERSISTENT_PROFILE_PATH="${PERSISTENT_PROFILE_PATH}" \
  SESSION_TIME_LIMIT="${SESSION_TIME_LIMIT}" \
  CATEGORY="${CATEGORY}" \
  python3 - <<PYEOF
import json, os
# A privileged container sees the host render node even when gpu_count is 0.
# KasmVNC then selects that node and can block before starting the desktop.
run_config = {
    "privileged": ${PRIVILEGED},
    "environment": {
        "KASM_SVC_SEND_CUT_TEXT": "-SendCutText 0",
        "KASM_SVC_ACCEPT_CUT_TEXT": "-AcceptCutText 0",
        "KASM_SVC_PRINTER": "0"
    }
}
if ${PRIVILEGED} and ${GPU_COUNT} == 0:
    run_config["volumes"] = {
        "/dev/null": {
            "bind": "/dev/dri/renderD128",
            "mode": "rw",
            "uid": 1000,
            "gid": 1000,
            "required": True,
            "skip_check": True
        }
    }

payload = {
    "api_key": "${API_KEY}",
    "api_key_secret": "${API_KEY_SECRET}",
    "target_image": {
        "name": "${IMAGE_NAME}",
        "friendly_name": "${WORKSPACE_NAME}",
        "description": "${WORKSPACE_DESC}",
        "image_type": "Container",
        "cores": ${CORES},
        "memory": ${MEMORY},
        "gpu_count": ${GPU_COUNT},
        "enabled": ${ENABLED_PY},
        "docker_registry": "https://index.docker.io/v1/",
        "run_config": json.dumps(run_config),
        "exec_config": json.dumps({
            "first_launch": {
                "user": "root",
                "cmd": (
                    "chmod -R 000 /home/kasm-user/Desktop/Downloads /home/kasm-user/Desktop/Uploads"
                    " && chown -R root:root /home/kasm-user/Desktop/Downloads /home/kasm-user/Desktop/Uploads"
                    " && systemctl stop cups 2>/dev/null; systemctl disable cups 2>/dev/null"
                )
            }
        })
    }
}

persistent_profile_path = os.environ.get("PERSISTENT_PROFILE_PATH", "").strip()
if persistent_profile_path:
    payload["target_image"]["persistent_profile_path"] = persistent_profile_path

session_time_limit = os.environ.get("SESSION_TIME_LIMIT", "").strip()
if session_time_limit:
    payload["target_image"]["session_time_limit"] = int(session_time_limit)

category = os.environ.get("CATEGORY", "").strip()
if category:
    # A newline-separated string, not a list (see converge_workspace). Kasm 1.19
    # rejects "default_category" on create too, so it is not sent.
    payload["target_image"]["categories"] = category

print(json.dumps(payload))
PYEOF
)
RESPONSE=$(curl -sk -X POST "${KASM_URL}/api/public/create_image" \
  -H "Content-Type: application/json" \
  -d "${PAYLOAD}") || RESPONSE="curl failed (code $?)"

echo "Response: ${RESPONSE}"

CREATE_OK=true
if echo "$RESPONSE" | grep -q "image_id"; then
  echo "OK Workspace '${WORKSPACE_NAME}' created successfully"
  NEW_IMAGE_ID=$(echo "$RESPONSE" | python3 -c 'import sys,json; print(json.load(sys.stdin)["image"]["image_id"])' 2>/dev/null || true)
  if [ -n "$NEW_IMAGE_ID" ]; then
    # The API returns image_id without dashes; Postgres uuid columns accept
    # it as-is (Postgres normalises the format), no need to reformat it.
    configure_staging "$NEW_IMAGE_ID"
    autostart_session
  fi
else
  ERROR_DETAIL=$(echo "$RESPONSE" | python3 -c '
import sys, json
raw = sys.stdin.read().strip()
try:
    data = json.loads(raw)
    print(data.get("error_message") or data.get("message") or raw)
except Exception:
    print(raw or "empty response")
')
  echo "ERROR creating workspace '${WORKSPACE_NAME}' (image ${IMAGE_NAME}): ${ERROR_DETAIL}" >&2
  CREATE_OK=false
fi

if [ "$CREATE_OK" != "true" ]; then
  exit 1
fi
