# Reverse proxy (nginx)

**Problem:** Grafana and Prometheus were reachable only through `kubectl port-forward`, one tunnel per app, and a tunnel ends when its terminal closes. Prometheus also has no login configured, so anyone who reaches it can read everything.

**Solution:** nginx is the one entry point. It serves both apps under `localhost:8080` and asks for a password before Prometheus.

| Address in the browser | nginx forwards to | Login |
|---|---|---|
| `localhost:8080/grafana/` | `gpu-lab-control-plane:30300` | Grafana's own |
| `localhost:8080/prometheus/` | `gpu-lab-control-plane:30090` | nginx (basic auth) |

Files: [nginx/default.conf](../nginx/default.conf) and the service `reverse-proxy` in [docker-compose.yml](../monitoring/docker-compose.yml).

## The path of one request
```
Browser  localhost:8080/grafana/
  ▼
Docker   127.0.0.1:8080 on the laptop → port 80 in the nginx container
  ▼
nginx    location /grafana/ matches → proxy_pass http://gpu-lab-control-plane:30300
  ▼
kind node   port 30300 = NodePort of the Service "grafana"
  ▼
Grafana Pod   port 3000
```
To fill a dashboard, Grafana asks Prometheus at `prometheus:9090` inside the cluster. That traffic doesn't go through nginx.

## Why NodePort 30300 and not 3000
nginx runs in its own container, outside the cluster. Port 3000 and the name `grafana` only work inside the cluster. A `NodePort` Service opens a fixed port on the node, and Kubernetes passes the traffic on to port 3000 of the Pod. Grafana itself never sees 30300.

nginx finds the node by its container name `gpu-lab-control-plane`, because both containers are on the Docker network `kind`.

## Apps under a sub-path
An app has to know the address the browser uses, or its own links and redirects point to the wrong place.

| App | What broke | Fix |
|---|---|---|
| Grafana | It sent the browser to `/login`, which nginx doesn't know → 404 | `GF_SERVER_ROOT_URL` and `GF_SERVER_SERVE_FROM_SUB_PATH` in the [Deployment](../k8s/grafana-deployment.yaml) |
| Prometheus | After the login it sent the browser to `/query` → 404 | `--web.external-url` (address for the browser) and `--web.route-prefix=/` (what arrives at Prometheus) in the [Deployment](../k8s/prometheus-deployment.yaml) |

The slash at the end of `proxy_pass` makes the difference. For Prometheus it is there, so nginx cuts `/prometheus/` off before it forwards. For Grafana it is missing, so Grafana gets the full path.

I fixed both in the app. Extra `location` rules in nginx would have to cover every link the app ever creates.

## The missing port in the redirect
**Symptom:** `localhost:8080/grafana/` worked, but without the last slash the browser lost the `8080` and the page failed.

**Cause:** without the slash, nginx doesn't forward. It answers with a redirect (301) and writes the new address itself. Inside its container nginx listens on port 80, and it knows nothing about 8080.

**Fix:** `absolute_redirect off;`. nginx now sends only the path, and the browser keeps the host and port it already uses.

```
$ curl -s -o /dev/null -w '%{http_code} -> %{redirect_url}\n' localhost:8080/grafana
301 -> http://localhost:8080/grafana/
```

## Password for Prometheus
- `nginx/.htpasswd` holds the user name and a salted hash, not the password. The file is in `.gitignore`.
- Create it from the repo folder before the first start: `echo "admin:$(openssl passwd -6)" > nginx/.htpasswd`. If the file is missing, Docker creates an empty folder with that name.

```
$ curl -s -o /dev/null -w '%{http_code}\n' localhost:8080/prometheus/query
401
```

## Limits of this lab
- **No HTTPS yet.** Basic auth sends the password almost in plain text, so nginx only listens on `127.0.0.1`.
- **The password protects the nginx address, not Prometheus itself.** From inside WSL, the NodePort 30090 still answers without a password. On a real server a firewall or a NetworkPolicy would close that way in.
- **In production** I'd use an Ingress or Gateway controller inside the cluster, with HTTPS, instead of a proxy container next to it.
