# Reverse proxy (nginx)

**Problem:** Grafana and Prometheus were reachable only through `kubectl port-forward`, one tunnel per app, and a tunnel ends when its terminal closes. Prometheus also has no login configured, so anyone who reaches it can read everything.

**Solution:** nginx is the one entry point. It serves both apps over HTTPS under `localhost:8443` and asks for a password before Prometheus.

| Address in the browser | nginx forwards to | Login |
|---|---|---|
| `https://localhost:8443/grafana/` | `gpu-lab-control-plane:30300` | Grafana's own |
| `https://localhost:8443/prometheus/` | `gpu-lab-control-plane:30090` | nginx (basic auth) |

Files: [nginx/default.conf](../nginx/default.conf) and the service `reverse-proxy` in [docker-compose.yml](../monitoring/docker-compose.yml).

## The path of one request
```
Browser  https://localhost:8443/grafana/
  ▼
Docker   127.0.0.1:8443 on the laptop → port 443 in the nginx container
  ▼
nginx    decrypts the request, location /grafana/ matches → upstream "grafana" (gpu-lab-control-plane:30300)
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
This happened before HTTPS, when the proxy still used port 8080.

**Symptom:** `localhost:8080/grafana/` worked, but without the last slash the browser lost the `8080` and the page failed.

**Cause:** without the slash, nginx doesn't forward. It answers with a redirect (301) and writes the new address itself. Inside its container nginx listened on port 80, and it knew nothing about 8080.

**Fix:** `absolute_redirect off;`. nginx now sends only the path, and the browser keeps the host and port it already uses.

```
$ curl -k -s -o /dev/null -w '%{http_code} -> %{redirect_url}\n' https://localhost:8443/grafana
301 -> https://localhost:8443/grafana/
```

## Only IPv4 for the kind node
**Symptom:** the pages worked, but the nginx log showed `connect() failed (111: Connection refused)` for some requests. The address in the error was an IPv6 address.

**Cause:** Docker gives the kind node an IPv4 and an IPv6 address, and nginx used both. The Services in this cluster are IPv4 only, so the NodePorts don't answer on the IPv6 address. nginx then tried the other address, so the page still loaded.

**Fix:** nginx asks Docker's DNS for IPv4 addresses only.
```nginx
resolver 127.0.0.11 ipv6=off;

upstream grafana {
    zone grafana 64k;
    server gpu-lab-control-plane:30300 resolve;
}
```
- `resolve` looks the name up with this resolver and keeps the address up to date.
- `zone` is memory that all nginx workers share. `resolve` needs it.

**Result:** 300 requests to Grafana after the change, no error in the log.

**Why not something else:** with the IPv4 address in the config, nginx breaks when the node gets a new address. IPv6 in Kubernetes means building the cluster again.

## Password for Prometheus
- `nginx/.htpasswd` holds the user name and a salted hash, not the password. The file is in `.gitignore`.
- Create it from the repo folder before the first start: `echo "admin:$(openssl passwd -6)" > nginx/.htpasswd`. If the file is missing, Docker creates an empty folder with that name.

```
$ curl -k -s -o /dev/null -w '%{http_code}\n' https://localhost:8443/prometheus/query
401
```

## HTTPS
**Why:** basic auth only writes the login in base64, and anyone can turn that back. I listened to my own traffic with `tcpdump` and sent a made-up login:
```
$ sudo tcpdump -i lo -A -l port 8080 | grep Authorization
Authorization: Basic Y29sbGVhZ3VlOnNlY3JldDEyMw==
$ echo 'Y29sbGVhZ3VlOnNlY3JldDEyMw==' | base64 -d
colleague:secret123
```
With HTTPS, the same test on port 8443 found no login. Without the `grep` I could see that packets were passing, but they were encrypted. nginx still got the request and answered with 401.

**Certificate:** self-signed, created from the repo folder before the first start:
```bash
mkdir -p nginx/certs
openssl req -x509 -newkey rsa:2048 -noenc -days 365 -subj '/CN=localhost' \
  -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' \
  -keyout nginx/certs/localhost.key -out nginx/certs/localhost.crt
```
- The private key stays on the laptop. `nginx/certs/` is in `.gitignore`.
- The browser shows a warning. The connection is encrypted, but no CA confirms who the server is. A public CA can't sign `localhost`, because nobody can prove that they own the name.
- The old HTTP port 8080 is closed, so the login can't be sent unencrypted by mistake.
- `curl` needs `-k` to accept the self-signed certificate.

## Limits of this lab
- **Self-signed certificate.** Clicking past a browser warning is fine on my own laptop, not for a team. nginx only listens on `127.0.0.1`.
- **The password protects the nginx address, not Prometheus itself.** From inside WSL, the NodePort 30090 still answers without a password. On a real server a firewall or a NetworkPolicy would close that way in.
- **In production** I'd use an Ingress or Gateway controller inside the cluster, with a certificate from a trusted CA, instead of a proxy container next to it.
