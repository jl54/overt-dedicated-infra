# overt-dedicated-infra

Infrastructure for the Hetzner dedicated server (AlmaLinux). Everything runs as
rootless podman quadlets under a regular user. The one exception is Grafana
Alloy, which runs natively on the host as a root-managed systemd service.

```
host (system)                        rootless podman (user)
alloy.service ── remote write ──────▶ 127.0.0.1:9090  Prometheus ┐
  host metrics, journal logs ─ push ▶ 127.0.0.1:3100  Loki       ├ monitoring pod
  scrapes ──▶ 127.0.0.1:9882  podman-exporter      Grafana :3000 ┘ ◀── caddy
          └─▶ 127.0.0.1:9180  caddy metrics
```

- **Host metrics**: Alloy's built-in node exporter.
- **Container metrics**: [prometheus-podman-exporter](https://github.com/containers/prometheus-podman-exporter)
  reads the user's podman API socket.
- **Logs**: Alloy reads the systemd journal. Containers log through podman's
  journald driver, so host and container logs arrive the same way.
- **Caddy**: request metrics come from Caddy's `/metrics`, and access logs
  arrive through the journal like the other container logs.
- All ingest ports are bound to `127.0.0.1` only. Data is kept for 30 days
  in both Prometheus and Loki.

## Layout

| Path                 | Deployed to                       | By                       |
| -------------------- | --------------------------------- | ------------------------ |
| `quadlets/`          | `~/.config/containers/systemd/`   | `./deploy-quadlets.sh`   |
| `monitoring/`        | `~/.config/monitoring/`           | `./deploy-quadlets.sh`   |
| `alloy/config.alloy` | `/etc/alloy/config.alloy`         | `sudo ./deploy-alloy.sh` |

Grafana dashboards live in `monitoring/grafana/dashboards/` and are
provisioned read-only into the *Infrastructure* folder. To change one, edit a
copy in Grafana, export its JSON and replace the file in the repo.

Caddy's config (`~/projects/caddy/Caddyfile` and `.env`) is not in this repo
because it differs per environment.

## One-time server setup

1. Enable lingering so the user services run without a login session:
   `sudo loginctl enable-linger "$USER"`
2. Create the Grafana secrets:
   ```sh
   printf '%s' 'choose-an-admin-password' | podman secret create grafana-admin-password -
   printf '%s' "$(openssl rand -base64 32)" | podman secret create grafana-secret-key -
   ```
3. Add metrics and access logs to `~/projects/caddy/Caddyfile`. Put this at
   the top of the file:
   ```caddyfile
   {
       metrics {
           per_host
       }
   }

   (access_log) {
       log
   }

   http://:9180 {
       metrics
   }
   ```
   Then add `import access_log` to every site block.
4. Install Alloy and deploy its config: `sudo ./deploy-alloy.sh`
5. Deploy the containers: `./deploy-quadlets.sh`

`~/projects/monitoring/` is no longer used and can be deleted. The old
`alloy.container` quadlet is removed automatically by `deploy-quadlets.sh`.

## Deploying changes

- Quadlets or anything in `monitoring/`: `./deploy-quadlets.sh` (restarts all
  pods and containers)
- `alloy/config.alloy`: `sudo ./deploy-alloy.sh` (validates the config, then
  restarts Alloy)
- Alloy upgrades: `sudo dnf upgrade alloy`

## Access

- Grafana: https://grafana.jonasluethi.com. Log in as `admin` with the
  `grafana-admin-password` secret.
- Alloy UI, Prometheus, Loki: via an SSH tunnel, e.g.
  `ssh -L 12345:127.0.0.1:12345 -L 9090:127.0.0.1:9090 <server>`, then open
  http://localhost:12345.

### What's where

| Prometheus `job`                 | Source                                                           |
| -------------------------------- | ---------------------------------------------------------------- |
| `node`                           | host (CPU, memory, disks, network, systemd units)                |
| `podman`                         | containers and pods (`podman_container_*{name="caddy"}`, ...)    |
| `caddy`                          | Caddy requests (`caddy_http_*{host="..."}`)                      |
| `alloy`                          | Alloy itself                                                     |
| `prometheus`, `loki`, `grafana`  | the monitoring pod                                               |

| Loki label          | Example                                     |
| ------------------- | ------------------------------------------- |
| `container`         | `{container="jonasluethi-web"}`             |
| `user_unit`         | `{user_unit="caddy.service"}`               |
| `unit`              | `{unit="sshd.service"}`                     |
| `syslog_identifier` | `{syslog_identifier="sudo"}`                |
| `level`             | journal priority; for containers, the level from the log line |

All log streams have `job="systemd-journal"` and `instance=<hostname>`.
