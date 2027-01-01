# Troubleshooting

Real problems I hit while building this lab, written as short incident reports.

- [1. GPU not visible inside Docker](#1-gpu-not-visible-inside-docker)
- [2. No DNS inside WSL](#2-no-dns-inside-wsl)
- [3. DNS broken again: the VPN](#3-dns-broken-again-the-vpn)
- [4. Impossible GPU metrics](#4-impossible-gpu-metrics)
- [5. Provisioned dashboard: "datasource not found"](#5-provisioned-dashboard-datasource-not-found)
- [6. kind cluster gone after a Docker restart](#6-kind-cluster-gone-after-a-docker-restart)
- [7. Empty GPU dashboard after a laptop restart](#7-empty-gpu-dashboard-after-a-laptop-restart)

---

## 1. GPU not visible inside Docker

**Symptom**
```
docker run --rm --gpus all nvidia/cuda:12.6.0-base-ubuntu24.04 nvidia-smi
→ nvidia-container-cli: load library failed: libnvidia-ml.so.1: cannot open shared object file
```

**Diagnosis**
- Checked which Docker installation was actually running: `docker info`, `snap list`, `dpkg -l`.
- Two engines were installed: `docker.io` (apt) and `docker` (snap). The snap engine was serving the Docker socket.

**Root cause:** the snap runs in a sandbox, so its NVIDIA hook could not reach the driver library in `/usr/lib/wsl/lib`.

**Fix**
- Before removing anything, checked what would be lost: all images, containers and volumes lived in the snap's storage (`/var/snap/docker/...`). Images are rebuildable and no volume held data worth keeping.
- Removed the snap engine (`snap remove --purge docker`) and kept apt `docker.io`.
- The removal also deleted `/run/docker.sock`: the daemon was running, but the client could not connect. Fixed with `systemctl restart docker.socket docker`.
- Installed the NVIDIA Container Toolkit and registered it: `nvidia-ctk runtime configure --runtime=docker`.

**Result:** `nvidia-smi` runs inside the CUDA container ([output](../hardware/docker-gpu-test.txt)).

**Lesson:** confirm which installation is really running before debugging deeper.

---

## 2. No DNS inside WSL

**Symptom:** `docker pull` failed because image names did not resolve.

**Diagnosis**
- `ping 8.8.8.8` worked, so the network was fine and only DNS was broken.
- `/etc/resolv.conf` pointed to a DNS proxy on the Windows host (`172.17.176.1`), which did not answer.

**Root cause:** `dnsTunneling=false` in the Windows file `%USERPROFILE%\.wslconfig`.

**Fix:** `dnsTunneling=true` + `wsl --shutdown`. DNS queries now go through Windows' own network stack.

**Lesson:** test by IP first, then by name. That separates "network down" from "DNS down".

---

## 3. DNS broken again: the VPN

**Symptom:** same as #2: ping by IP works, `getent hosts` fails.

**Diagnosis**
- `.wslconfig` was still correct.
- Windows itself could resolve names, so the problem was between WSL and Windows.

**Root cause:** an active VPN. WSL's DNS tunnel (`nameserver 10.255.255.254`) could not get through it.

**Fix:** VPN off → names resolve again.

**Lesson:** when Windows resolves but WSL doesn't, check for a VPN first.

---

## 4. Impossible GPU metrics

**Symptom:** the Grafana dashboard showed **590 W** and **1 W** idle power on a GPU with a 45 W limit.

**Diagnosis**
- Values under load were realistic (~45 W = the power limit), so only the idle readings were wrong.
- After that load test, temperature stayed flat at 63 °C for 7 minutes and utilization had gaps.

**Root cause (likely):** the GPU's deep power-saving state in WSL. While it sleeps, the exporter reports invalid or repeated values.

**Fix:** none needed for the lab. I treat idle readings as unreliable.

**Lesson:** sanity-check metrics against physical limits. On a real server, compare with `nvidia-smi` and the BMC's power reading before trusting a dashboard.

---

## 5. Provisioned dashboard: "datasource not found"

**Symptom:** after loading the dashboard from a file (provisioning), the panels could not find their datasource.

**Diagnosis:** dashboards exported from grafana.com contain the placeholder `${DS_PROMETHEUS}` (10× in this one). The UI import asks which datasource to use and fills it in. Provisioning loads the file as it is.

**Fix**
- Gave the datasource a fixed `uid: prometheus` in [datasource.yml](../monitoring/grafana/datasource.yml).
- Replaced the placeholder: `sed -i 's/\${DS_PROMETHEUS}/prometheus/g' gpu.json`.

**Test:** `docker compose up -d --force-recreate grafana` → logs show `finished to provision dashboards`, and the dashboard is back with data.

**Lesson:** a file that works through the UI is not automatically ready for automation. Check for import-time placeholders.

---

## 6. kind cluster gone after a Docker restart

**Symptom**
```
kubectl get nodes
→ The connection to the server 127.0.0.1:46615 was refused
```

**Diagnosis**
- First attempt with `sudo kubectl` failed differently: `localhost:8080`. That is kubectl's default when it has **no kubeconfig**. sudo runs as root, and root has no `~/.kube/config`. A red herring: kubectl never needs sudo here.
- Without sudo, kubectl tried the right address (from the kind context), but nothing answered.
- In kind each node is a container: `docker ps -a` → `gpu-lab-control-plane  Exited`.
- `systemctl show docker --property=ActiveEnterTimestamp` → the Docker daemon had restarted 2 s after the container stopped.

**Root cause:** the Docker daemon restarted (trigger unknown) and stopped all containers. The kind node has restart policy `on-failure`, which does not restart a container when the daemon restarts.

**Fix:** `docker start gpu-lab-control-plane`. After ~20 s the node was `Ready` and the Prometheus Pod was running again (same Pod, restart count +1, **new IP**).

**Lesson:** on a laptop, a kind cluster lives only as long as its node container. Check the container first (`docker ps -a`). The new Pod IP is also why Prometheus now has a Service in front of it.

**It happened again (19.12), so `docker start` was only a workaround.** After a laptop restart the node was `Exited` again, while the DCGM container (restart policy `unless-stopped`, see #7) came back by itself.

**Permanent fix:** give the node the same restart policy.
```
docker update --restart=unless-stopped gpu-lab-control-plane
docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' gpu-lab-control-plane
→ unless-stopped
```
**Verified:** `wsl --shutdown`, then WSL started again. The node was up by itself and `kubectl get nodes` showed `Ready`.

**Note:** `docker update` changes only this container. A cluster created again with `kind create cluster` gets kind's default policy back, so the command has to be run again.

## 7. Empty GPU dashboard after a laptop restart

**Symptom:** Grafana on kind showed "No data" on every GPU panel.

**Diagnosis**
- `kubectl get pods`: Grafana, Prometheus and node-exporter were `Running` (RESTARTS +1, 5 h ago). Kubernetes had brought them back by itself.
- `docker ps`: only the kind node. The DCGM exporter, which runs in Compose, was not there.
- `docker-compose.yml`: the DCGM service had no `restart:` policy.

**Root cause:** the laptop restart also restarted Docker. Without a restart policy, Compose containers stay stopped.

**Fix:** `restart: unless-stopped` on the DCGM service, then `docker compose up -d dcgm-exporter`. Checked with `docker inspect -f '{{.HostConfig.RestartPolicy.Name}}'` → `unless-stopped`. GPU panels filled again after ~1 min.

**Lesson:** Pods come back by themselves, plain containers only with a restart policy. And nothing told me the exporter was down. That needs an alert on targets that go down.

**Found on the way:** the Prometheus graph `up{job="node"}` over 1 week started 5 h ago. Prometheus has no data volume, so every container restart starts the history from zero (→ PersistentVolume, see the README's "In production" section).

---

## 8. kind node down again: WSL shuts Ubuntu down when idle

**Symptom:** the node went down three times (14.12, 19.12, 20.12), even with the restart policy from #6.
```
kubectl get nodes
→ The connection to the server 127.0.0.1:46615 was refused
docker ps -a
→ gpu-lab-control-plane  Exited (128)
```

**Diagnosis**
- `docker inspect --format '{{json .State}}' gpu-lab-control-plane` → the restart had failed with a cgroup error.
- `journalctl --since … --until … | grep -i -E "scope|cgroup|fail"` → the node got signal 37. `kill -l 37` = SIGRTMIN+3, the node's stop signal. So Docker was **stopping** it, not a crash.
- `journalctl -b -u docker` → docker.service started, stopped 20 s later, then started again, and the node's restore failed.
- The lines before the stop: `systemd-logind: The system will power off now!`, 26 s after boot (`journalctl --list-boots`).

**Root cause:** WSL stops a distro after it has been idle for 15 s (`instanceIdleTimeout`, default 15000 ms). A short command from Windows (`wsl -e …`) started Ubuntu, ended, and 15 s later Ubuntu powered off with Docker and kind in it. Running containers don't count as activity.

**Proof:**
```
wsl -e true            # starts Ubuntu, runs nothing, exits
wsl -l --running       # right away: Ubuntu
                       # ~30 s later: There are no running distributions.
Get-Process vmmemWSL   # still there: the VM runs, only the distro stopped
```
`.wslconfig` already had `vmIdleTimeout=-1` under `[wsl2]`. That keeps the **VM** up, not the distro, so it didn't help.

**Fix:** in `%USERPROFILE%\.wslconfig`
```
[general]
instanceIdleTimeout=-1
```
then `wsl --shutdown`.

**Verified:** opened and closed a WSL terminal, waited ~30 s: `wsl -l --running` → Ubuntu still running. After the `wsl --shutdown` the node came back by itself: `kubectl get nodes` → `Ready`.

**Lesson:** WSL 2 has two idle timers: one for the VM (`[wsl2] vmIdleTimeout`) and one per distro (`[general] instanceIdleTimeout`). A real server never stops because it's idle, so the lab now behaves the same.

**Reboot test (22.12):** after `wsl --shutdown` the kind node came back `Ready` by itself. After `wsl --terminate Ubuntu`, where only the distro restarts and the VM keeps running, it failed with `Exited (128)` and the cgroup error "Device or resource busy". Recovery: `docker start gpu-lab-control-plane`. Likely cause, not proven: leftovers of the old node's cgroup, because the kernel was not restarted. To restart the lab, use `wsl --shutdown`, not `--terminate`.

**Second test (26.12):** after `wsl --terminate Ubuntu` the node came back by itself this time. The failure doesn't happen on every restart.

**Third test (30.12):** after `wsl --terminate Ubuntu` the node failed again. In three tests it failed twice and came back once, so after `--terminate` I check the node before I use the lab. Recovery: `docker start gpu-lab-control-plane`, then `scripts/check.sh`.
