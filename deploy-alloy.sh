#!/usr/bin/env bash
# Installs Grafana Alloy as a native systemd service (RPM from rpm.grafana.com)
# and deploys ./alloy/config.alloy to it. Run on the server from the repo root:
#
#   sudo ./deploy-alloy.sh
#
# Safe to re-run: it only installs what's missing, then validates the config,
# copies it into place and restarts alloy.service.
set -euo pipefail

SRC_CONFIG="./alloy/config.alloy"
DEST_CONFIG="/etc/alloy/config.alloy"
REPO_FILE="/etc/yum.repos.d/grafana.repo"

if [[ $EUID -ne 0 ]]; then
    echo "Error: must run as root (sudo $0)." >&2
    exit 1
fi

if [[ ! -f "$SRC_CONFIG" ]]; then
    echo "Error: '$SRC_CONFIG' not found (run from the repo root)." >&2
    exit 1
fi

if ! rpm -q alloy >/dev/null 2>&1; then
    if [[ ! -f "$REPO_FILE" ]]; then
        echo "==> Adding the Grafana RPM repository"
        rpm --import https://rpm.grafana.com/gpg.key
        cat > "$REPO_FILE" <<'EOF'
[grafana]
name=grafana
baseurl=https://rpm.grafana.com
repo_gpgcheck=1
enabled=1
gpgcheck=1
gpgkey=https://rpm.grafana.com/gpg.key
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
EOF
    fi

    echo "==> Installing alloy"
    dnf install -y alloy
fi

# Read access to the system journal and to the rootless user's journal, which
# holds the container logs (podman's journald log driver).
if ! grep -qw systemd-journal <<< "$(id -nG alloy)"; then
    echo "==> Adding the alloy user to the systemd-journal group"
    usermod -aG systemd-journal alloy
fi

echo "==> Validating $SRC_CONFIG"
alloy validate "$SRC_CONFIG"

echo "==> Installing $SRC_CONFIG -> $DEST_CONFIG"
install -m 0640 -o root -g alloy "$SRC_CONFIG" "$DEST_CONFIG"

echo "==> Restarting alloy.service"
systemctl enable alloy.service
systemctl restart alloy.service

systemctl --no-pager status alloy.service || true
