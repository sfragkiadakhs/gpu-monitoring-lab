# Monitoring stack

This is the first version, with everything in Docker Compose. I built it first to learn the tools, then moved it to [Kubernetes](kubernetes.md) to learn how it runs in production.

All files are in [monitoring/](../monitoring/). Prometheus, node-exporter and Grafana have the Compose profile `compose-only`, so a plain `docker compose up -d` doesn't start them next to the ones in the cluster. To run this version: `docker compose --profile compose-only up -d`.

| Service | Port | Job |
|---|---|---|
| `dcgm-exporter` | 9400 | GPU metrics via NVIDIA DCGM (`gpus: all` → NVIDIA Container Toolkit) |
| `node-exporter` | 9100 | CPU, RAM, disk, network of the machine |
| `prometheus` | 9090 | Scrapes both exporters every 15 s and stores the time series ([config](../monitoring/prometheus.yml)) |
| `grafana` | 3000 | Dashboards, provisioned from git (see below) |

- Prometheus **pulls** (scrapes) from the exporters. Targets are service names (`dcgm-exporter:9400`), resolved by Docker's internal DNS.
- WSL note: node-exporter's usual `/:/host:ro,rslave` mount fails because `/` is not a shared mount in WSL, so it uses `/:/host:ro`.

## Pinned image versions
Every image has an exact tag, so `docker compose up` starts the same software next month as today (`latest` can silently change).

| Image | Tag |
|---|---|
| `prom/prometheus` | `v3.15.0` |
| `prom/node-exporter` | `v1.12.1` |
| `grafana/grafana` | `13.1.1` |
| `nvcr.io/nvidia/k8s/dcgm-exporter` | `4.5.2-4.8.1-ubuntu22.04` |

- Versions taken from the running containers (`docker exec <container> prometheus --version`), so the pin locks in what already worked.
- Tag names ≠ version numbers: Prometheus and node-exporter tags start with `v`, Grafana's don't. Checked on Docker Hub. `docker compose pull` fails if a tag doesn't exist.
- A tag can still be re-pushed: the local `grafana:latest` and `grafana:13.1.1` were the same version but different builds (one day apart). Only a digest (`image@sha256:…`) is fully immutable.
- `docker compose up -d` recreated only the 3 changed services, `dcgm-exporter` kept running. Dashboard still loads.

## Load test
`nbody` CUDA sample (1M bodies, ~40 s):

![GPU utilization and temperature in Grafana](../monitoring/screenshots/grafana-gpu-load.png)

Utilization 0 → 100 %, temperature 46 → 68 °C and back to 53 °C within a minute after the load, power ~45 W (= the GPU's power limit). In an earlier run the idle readings were not trustworthy: see [troubleshooting #4](troubleshooting.md#4-impossible-gpu-metrics).

## Dashboard as code
**Problem:** a dashboard imported in the UI lives only inside the Grafana container and is lost when the container is recreated.
**Solution:** the dashboard is a JSON file in git that Grafana loads at startup (provisioning). That gives the three R's: **rebuild** it anywhere, every change has a **revision** in git, and changes can be **reviewed** like code.

```
git repo (monitoring/grafana/)        Grafana container
datasource.yml  ───────────────────►  /etc/grafana/provisioning/datasources/   where the data comes from
dashboards.yml  ───────────────────►  /etc/grafana/provisioning/dashboards/    where to find dashboards
dashboards/gpu.json  ──────────────►  /var/lib/grafana/dashboards/             the dashboard itself
```

- [dashboards.yml](../monitoring/grafana/dashboards.yml) is a provider: "load every JSON in `/var/lib/grafana/dashboards` into the folder GPU". New dashboards only need a new JSON file.
- All mounts are read-only (`:ro`), so the container cannot change the files in git.
- Dashboard: NVIDIA DCGM Exporter Dashboard (Grafana ID 12239). Making it work from a file needed one fix: [troubleshooting #5](troubleshooting.md#5-provisioned-dashboard-datasource-not-found).
- Test: `docker compose up -d --force-recreate grafana` → the dashboard comes back with data, no clicks.
