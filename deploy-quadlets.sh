#!/usr/bin/env bash
set -euo pipefail

SRC_DIR="./quadlets"
DEST_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"
# Config files mounted into the monitoring containers. The quadlets reference
# this location as %h/.config/monitoring, so keep the two in sync.
MON_SRC_DIR="./monitoring"
MON_DEST_DIR="$HOME/.config/monitoring"
# Quadlets that were removed from this repo. They are stopped and deleted
# from DEST_DIR so that their generated units disappear on daemon-reload.
RETIRED_QUADLETS=(alloy.container)
# Podman secrets the quadlets expect to exist
REQUIRED_SECRETS=(grafana-admin-password grafana-secret-key)

for dir in "$SRC_DIR" "$MON_SRC_DIR"; do
    if [[ ! -d "$dir" ]]; then
        echo "Error: source directory '$dir' not found (run from the repo root)." >&2
        exit 1
    fi
done

# Fallback for sessions without pam_systemd (e.g. su/sudo -u); requires lingering
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"

missing_secret=0
for secret in "${REQUIRED_SECRETS[@]}"; do
    if ! podman secret exists "$secret"; then
        echo "Error: podman secret '$secret' does not exist. Create it with e.g.:" >&2
        echo "  printf '%s' \"\$(openssl rand -base64 32)\" | podman secret create $secret -" >&2
        missing_secret=1
    fi
done
if (( missing_secret )); then
    exit 1
fi

mkdir -p "$DEST_DIR" "$MON_DEST_DIR"

echo "Copying $SRC_DIR -> $DEST_DIR"
cp -Rv "$SRC_DIR"/. "$DEST_DIR"/

echo "Copying $MON_SRC_DIR -> $MON_DEST_DIR"
cp -Rv "$MON_SRC_DIR"/. "$MON_DEST_DIR"/

for f in "${RETIRED_QUADLETS[@]}"; do
    if [[ -f "$DEST_DIR/$f" ]]; then
        echo "Removing retired quadlet $f"
        systemctl --user stop "${f%.*}.service" || true
        rm -v "$DEST_DIR/$f"
    fi
done

QUADLET=""
for candidate in /usr/libexec/podman/quadlet /usr/lib/podman/quadlet; do
    if [[ -x "$candidate" ]]; then
        QUADLET="$candidate"
        break
    fi
done

if [[ -z "$QUADLET" ]]; then
    echo "Error: quadlet binary not found (is podman installed?)." >&2
    exit 1
fi

echo
echo "==> Quadlet dry run (check the generated ExecStart)"
"$QUADLET" -dryrun -user

shopt -s nullglob

echo
echo "==> Pulling images"
grep -h '^Image=' "$DEST_DIR"/*.container | cut -d= -f2- | sort -u | while read -r image; do
    podman pull "$image"
done

echo
echo "==> Reloading systemd user daemon"
systemctl --user daemon-reload

# Restart pods via their -pod.service (restarts their containers too);
# containers that belong to a pod are skipped, standalone ones restarted directly.
UNITS=()
for f in "$DEST_DIR"/*.pod; do
    UNITS+=("$(basename "$f" .pod)-pod.service")
done
for f in "$DEST_DIR"/*.container; do
    grep -q '^Pod=' "$f" && continue
    UNITS+=("$(basename "$f" .container).service")
done

echo "==> Restarting: ${UNITS[*]}"
systemctl --user restart "${UNITS[@]}"

systemctl --user --no-pager status "${UNITS[@]}" || true
