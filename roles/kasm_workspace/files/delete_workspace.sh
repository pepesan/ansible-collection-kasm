#!/bin/bash
# Deletes one or ALL Kasm workspaces. The catalog entry is removed with Kasm's
# public API (delete_image, verified on Kasm 1.19.0) and the workspaces are read
# with get_images, so no SQL touches the "images" table any more.
#
# Usage:
#   KASM_IMAGE=user/image:tag  bash delete_workspace.sh   # deletes only that image
#   KASM_CLEAN_ALL=true        bash delete_workspace.sh   # deletes ALL registered workspaces
#
# Before deleting the workspace record, closes (docker rm -f) any session
# currently open using that image — otherwise "docker rmi" fails because the
# image is in use, leaving an orphaned container with no workspace to belong to.
#
# By default DOES delete the persistent profile directories of users who used
# each workspace (IRREVERSIBLE, loses those users' desktop/documents for that
# image). This is the default on purpose: that profile is indexed by
# image_id, not by workspace, so leaving it alive can carry content from a
# previous image version into a new workspace that reuses the same image_id.
# To keep them:
#   KASM_DELETE_PERSISTENT_DATA=false
#
# Also always deletes each workspace's Docker image inside Kasm's DinD and
# prunes orphaned layers at the end, to free the disk space Kasm no longer
# needs after retiring the workspace(s).
#
# Needs the persistent API key that create_workspace.sh writes on this node.

set -e

CLEAN_ALL="${KASM_CLEAN_ALL:-false}"
DELETE_PERSISTENT_DATA="${KASM_DELETE_PERSISTENT_DATA:-true}"
# true (default, all-in-one): this node also runs Kasm's DinD, so session
# containers, profile directories and the image are cleaned up here. false
# (official manager): those live on the agents; only the catalog is touched.
DIND_CLEANUP="${KASM_DIND_CLEANUP:-true}"

KASM_URL="https://127.0.0.1:443"
API_KEY_FILE="${KASM_DIR:-/opt/kasm}/.kasm_api_key.json"

PSQL() {
  # Unquoted on purpose: KASM_DB_EXEC is a multi-word command prefix.
  # shellcheck disable=SC2086
  ${KASM_DB_EXEC:-docker exec kasm docker exec kasm_db} psql -U kasmapp -d kasm "$@"
}

# Public API call with the persistent key. Prints the JSON response; fails on
# an HTTP error or when the response carries an error_message. The key is read
# inside Python and never printed.
kasm_api() {
  python3 - "$1" "$2" "$API_KEY_FILE" "$KASM_URL" <<'PYEOF'
import json, os, ssl, sys, urllib.error, urllib.request
endpoint, body, keyfile, url = sys.argv[1:5]
if not os.path.isfile(keyfile):
    sys.stderr.write("ERR Kasm API key not found (%s). Nothing was deleted.\n" % keyfile)
    sys.exit(1)
creds = json.load(open(keyfile))
payload = {**creds, **json.loads(body)}
req = urllib.request.Request(url + "/api/public/" + endpoint,
                             data=json.dumps(payload).encode("utf-8"),
                             headers={"Content-Type": "application/json"})
try:
    with urllib.request.urlopen(req, context=ssl._create_unverified_context(), timeout=120) as resp:
        data = json.loads(resp.read().decode("utf-8"))
except urllib.error.HTTPError as err:
    sys.stderr.write("ERR %s answered HTTP %d\n" % (endpoint, err.code))
    sys.exit(1)
if "error_message" in data:
    sys.stderr.write("ERR %s: %s\n" % (endpoint, data["error_message"]))
    sys.exit(1)
print(json.dumps(data))
PYEOF
}

# Several workspaces may share one image (different editions). A workspace is
# identified by image AND display name; the name is optional only when the
# image has a single workspace.
delete_one() {
  local IMAGE_NAME="$1"
  local WORKSPACE_NAME="${2:-}"
  [[ "$IMAGE_NAME" != *:* ]] && IMAGE_NAME="${IMAGE_NAME}:latest"

  echo ""
  echo "======================================================================"
  echo ">> Workspace: ${IMAGE_NAME}${WORKSPACE_NAME:+ (${WORKSPACE_NAME})}"
  echo "======================================================================"

  # One fresh read per workspace: earlier deletions change the catalog.
  local IMAGES SELECTED
  IMAGES=$(kasm_api get_images '{}') || exit 1
  # Tab-separated: API image_id, image_id with dashes (the profile directory
  # name on disk), other workspaces on the same image, persistent profile path.
  SELECTED=$(printf '%s' "$IMAGES" | IMG="$IMAGE_NAME" WS="$WORKSPACE_NAME" python3 -c '
import json, os, sys, uuid
images = json.load(sys.stdin)["images"]
img, ws = os.environ["IMG"], os.environ["WS"]
if ws:
    match = [i for i in images if i.get("name") == img and i.get("friendly_name") == ws]
else:
    match = [i for i in images if i.get("name") == img]
    if len(match) > 1:
        sys.stderr.write("ERR %d workspaces use image %s. Set KASM_WORKSPACE_NAME to choose one.\n" % (len(match), img))
        sys.exit(3)
if not match:
    sys.exit(0)
target = match[0]
others = [i for i in images if i.get("name") == img and i["image_id"] != target["image_id"]]
print("\t".join([
    target["image_id"],
    str(uuid.UUID(target["image_id"])),
    str(len(others)),
    target.get("persistent_profile_path") or "",
]))
') || exit 1

  if [ -z "$SELECTED" ]; then
    echo "OK No workspace${WORKSPACE_NAME:+ named '${WORKSPACE_NAME}'} with image ${IMAGE_NAME} exists. Nothing to delete."
    return 0
  fi

  local IMAGE_ID IMAGE_ID_DASHED OTHERS_SAME_IMAGE PERSISTENT_PROFILE_PATH
  IFS=$'\t' read -r IMAGE_ID IMAGE_ID_DASHED OTHERS_SAME_IMAGE PERSISTENT_PROFILE_PATH <<< "$SELECTED"
  echo "OK Workspace found: image_id=${IMAGE_ID}"

  # Close open sessions of this workspace first: if the Docker image is
  # deleted while a session container is still running, "docker rmi" fails
  # because it's in use, and the container is left orphaned (no row in
  # "images" to point to). Deleted by "ancestor" (every container started
  # from this image), not by user_id, to avoid depending on any API key or
  # on which user opened it.
  echo ""
  echo ">> Checking for active sessions of this workspace..."
  local SESSION_CONTAINERS=""
  if [ "$DIND_CLEANUP" = "true" ] && [ "$OTHERS_SAME_IMAGE" != "0" ]; then
    echo "   (another workspace uses image ${IMAGE_NAME}: its sessions are left running)"
  elif [ "$DIND_CLEANUP" = "true" ]; then
    SESSION_CONTAINERS=$(docker exec kasm docker ps -q --filter "ancestor=${IMAGE_NAME}")
  else
    echo "   (KASM_DIND_CLEANUP=false: session containers live on the agents, not checked here)"
  fi
  if [ -n "$SESSION_CONTAINERS" ]; then
    echo ">> Closing active session(s): $(echo "$SESSION_CONTAINERS" | tr '\n' ' ')"
    docker exec kasm docker rm -f $SESSION_CONTAINERS
    echo "OK Session(s) closed."
  elif [ "$DIND_CLEANUP" = "true" ] && [ "$OTHERS_SAME_IMAGE" = "0" ]; then
    echo "OK No active sessions of this workspace."
  fi
  # Also clean up any "kasms" row still pointing at those already-removed
  # containers (same orphaned-row pattern as a RestartPolicy unless-stopped
  # surviving a restart with operational_status=running but no real
  # container behind it).
  PSQL -c "DELETE FROM kasms WHERE image_id = '${IMAGE_ID_DASHED}';" >/dev/null

  # Persistent profile directories are looked up on disk (glob inside the
  # DinD), not in the "kasms" table: that table only has ACTIVE/recent
  # session rows, and loses the row as soon as the session is destroyed — so
  # an already-closed session (the normal case when cleaning up a workspace)
  # would be invisible even though its profile is still on disk.
  local PERSISTED_DIRS=""
  if [ -n "$PERSISTENT_PROFILE_PATH" ] && [ "$DIND_CLEANUP" != "true" ]; then
    echo "   persistent_profile_path: ${PERSISTENT_PROFILE_PATH} (stored on the agents, not checked here)"
  elif [ -n "$PERSISTENT_PROFILE_PATH" ]; then
    echo "   persistent_profile_path: ${PERSISTENT_PROFILE_PATH}"
    # The real directory on disk uses the image_id WITH dashes (Postgres'
    # canonical uuid format), so the dashed form is used here.
    local GLOB_PATH="${PERSISTENT_PROFILE_PATH/\{user_id\}/*}"
    GLOB_PATH="${GLOB_PATH/\{username\}/*}"
    GLOB_PATH="${GLOB_PATH/\{image_id\}/$IMAGE_ID_DASHED}"
    echo ""
    echo ">> Persistent profile directories found on disk (${GLOB_PATH}):"
    PERSISTED_DIRS=$(docker exec kasm sh -c "ls -d ${GLOB_PATH} 2>/dev/null" || true)
    if [ -z "$PERSISTED_DIRS" ]; then
      echo "   (none yet)"
    else
      while read -r dir; do
        [ -z "$dir" ] && continue
        echo "   - ${dir}"
      done <<< "$PERSISTED_DIRS"
    fi
  else
    echo "   (this workspace did not have persistence enabled)"
  fi

  echo ""
  echo ">> Removing the workspace from Kasm's catalog (public API delete_image)..."
  kasm_api delete_image "{\"target_image\": {\"image_id\": \"${IMAGE_ID}\"}}" >/dev/null || {
    echo "ERROR Kasm did not delete workspace '${IMAGE_NAME}'${WORKSPACE_NAME:+ (${WORKSPACE_NAME})}. Nothing else was removed for it." >&2
    exit 1
  }
  # Verify through the API: a successful call must make the workspace disappear.
  if kasm_api get_images '{}' | IMAGE_ID="$IMAGE_ID" python3 -c '
import json, os, sys
gone = all(i["image_id"] != os.environ["IMAGE_ID"] for i in json.load(sys.stdin)["images"])
sys.exit(0 if gone else 1)'; then
    echo "OK Workspace '${IMAGE_NAME}'${WORKSPACE_NAME:+ (${WORKSPACE_NAME})} removed from Kasm's catalog."
  else
    echo "ERROR delete_image returned success but the workspace is still listed by get_images." >&2
    exit 1
  fi

  if [ "$DELETE_PERSISTENT_DATA" = "true" ] && [ -n "$PERSISTED_DIRS" ]; then
    echo ""
    echo ">> KASM_DELETE_PERSISTENT_DATA=true: deleting persistent profile directories..."
    while read -r dir; do
      [ -z "$dir" ] && continue
      echo "   Deleting ${dir}..."
      docker exec kasm rm -rf "${dir}"
    done <<< "$PERSISTED_DIRS"
    echo "OK Persistent profile directories deleted."
  elif [ "$DELETE_PERSISTENT_DATA" != "true" ] && [ -n "$PERSISTED_DIRS" ]; then
    echo ""
    echo "WARNING The persistent profile directories listed above were NOT deleted."
    echo "        To delete them too: -e kasm_delete_persistent_data=true"
  fi

  if [ "$DIND_CLEANUP" = "true" ] && [ "$OTHERS_SAME_IMAGE" != "0" ]; then
    echo ""
    echo "OK Docker image '${IMAGE_NAME}' kept: ${OTHERS_SAME_IMAGE} other workspace(s) use it."
  elif [ "$DIND_CLEANUP" = "true" ]; then
    echo ""
    echo ">> Deleting Docker image '${IMAGE_NAME}' from Kasm's DinD to free up space..."
    if docker exec kasm docker rmi "${IMAGE_NAME}" 2>&1; then
      echo "OK Image '${IMAGE_NAME}' deleted."
    else
      echo "WARNING Could not delete image '${IMAGE_NAME}' (it may be in use by an active session"
      echo "        or shared with another tag). The workspace is already removed from the catalog either way."
    fi
  fi
}

if [ "$CLEAN_ALL" = "true" ]; then
  echo ">> KASM_CLEAN_ALL=true: ALL registered Kasm workspaces will be deleted."
  # One "image|workspace name" line per record: an image may appear several times.
  ALL_IMAGES=$(kasm_api get_images '{}' | python3 -c '
import json, sys
for i in json.load(sys.stdin)["images"]:
    print("%s|%s" % (i.get("name", ""), i.get("friendly_name", "")))')
  if [ -z "$ALL_IMAGES" ]; then
    echo "OK No workspace is registered. Nothing to delete."
  else
    echo "Workspaces found:"
    echo "$ALL_IMAGES" | sed 's/^/   - /'
    while IFS='|' read -r img wsname; do
      [ -z "$img" ] && continue
      delete_one "$img" "$wsname"
    done <<< "$ALL_IMAGES"
  fi
else
  IMAGE_NAME="${KASM_IMAGE:?ERR: KASM_IMAGE is required (e.g. user/image:1.0), or use KASM_CLEAN_ALL=true}"
  delete_one "$IMAGE_NAME" "${KASM_WORKSPACE_NAME:-}"
fi

echo ""
echo "======================================================================"
echo ">> Cleaning up dangling layers/images no longer used by any workspace/container..."
if [ "$DIND_CLEANUP" = "true" ]; then
  docker exec kasm docker image prune -f || true
  echo "OK Disk space cleanup complete."
fi
