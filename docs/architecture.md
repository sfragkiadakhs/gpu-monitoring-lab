# Architecture

Snapshot of 26.12.2026 (IPs from `kubectl get svc` and `docker network inspect kind`). Laptop: Windows 11 → WSL Ubuntu → Docker network `kind` (172.22.0.0/16).

```mermaid
flowchart LR
  subgraph net["Docker network: kind"]
    nginx["nginx<br/>localhost:8443"]
    subgraph kind["Kubernetes cluster (kind)"]
      grafana[Grafana]
      prometheus[Prometheus]
      node["node-exporter<br/>CPU, RAM, disk"]
    end
    dcgm["DCGM exporter<br/>RTX 4060"]
  end
  nginx --> grafana
  nginx --> prometheus
  grafana --> prometheus
  prometheus --> node
  prometheus --> dcgm

  style net fill:#54aeff22,stroke:#54aeff
  style kind fill:#4ac26b22,stroke:#4ac26b
  %% empty space on the right for the GitHub zoom buttons
  dcgm ~~~ pad["xxxxxxxx"]
  style pad fill:none,stroke:none,color:transparent
```

| Component | Runs as | Address (Service / container) | Config from |
|---|---|---|---|
| nginx | Compose container | `reverse-proxy` · 172.22.0.3:443, on the laptop `127.0.0.1:8443` | `nginx/default.conf` |
| Grafana | Deployment + Service | `grafana` · 10.96.26.253:3000, NodePort 30300 | 3 ConfigMaps (datasource, provider, dashboard) |
| Prometheus | Deployment + Service | `prometheus` · 10.96.139.120:9090, NodePort 30090 | ConfigMap → `/etc/prometheus` |
| node-exporter | DaemonSet + Service | `node-exporter` · 10.96.88.156:9100 | – |
| DCGM exporter | Compose container (has the GPU) | `dcgm-exporter` · 172.22.0.4:9400 | – |
| CoreDNS | kube-system | `kube-dns` · 10.96.0.10:53 | – |

kind node `gpu-lab-control-plane` = 172.22.0.2.

Three networks: **10.244.x.x** = Pods (IP changes on restart) · **10.96.x.x** = Services (stable IP + DNS name) · **172.22.x.x** = Docker's `kind` network (container IPs can change on restart, the names stay).

How a browser request reaches Grafana and Prometheus: [reverse proxy](reverse-proxy.md).

| Scrape job | Target | Found via |
|---|---|---|
| `node` | `node-exporter:9100` | Kubernetes Service (CoreDNS answers) |
| `gpu` | `dcgm-exporter:9400` | Docker network alias on `kind` (CoreDNS forwards) |

DCGM stays in Compose because kind can't pass the GPU into the node container. In production I'd run it in the cluster as a DaemonSet via the NVIDIA GPU Operator.
