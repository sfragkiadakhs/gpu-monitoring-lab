# Health check script

**Problem:** to know if the lab works, I had to open each service myself.

**Solution:** [scripts/check.sh](../scripts/check.sh) asks every service for one page with `curl`. Status 200 means OK, anything else is reported with its number.

```
$ bash scripts/check.sh
OK      Prometheus
OK      Grafana
OK      nginx
OK      DCGM exporter
OK      Grafana through nginx
```

## Decisions
- **It checks all five, even if the first one is broken.** Several failures at once point to one common cause.
- **It checks the address, not the Pod status.** `Running` only means that the program was started. The address shows if it answers.
- **nginx has its own page, `/healthz`.** So the line `nginx` says something about nginx only.
- **Grafana is checked twice, directly and through nginx.** If only the second one fails, the problem is on the way through the proxy.
- **The IP of the kind node is looked up on every run,** because Docker can give the node a different one after a restart.

## Exit code
The script ends with 0 if everything is fine and with 1 if at least one check failed, so another tool can react to it. I tested it with a wrong port for the DCGM exporter:

```
$ sed 's/9400/9499/' scripts/check.sh | bash; echo "exit code: $?"
...
BROKEN  DCGM exporter (000)
...
exit code: 1
```
`000` means that `curl` got no answer at all.

## Limits
- Prometheus is not checked through nginx. nginx asks for the password first, and I don't want a password in the script.
- I start the script by hand. In production, Prometheus and Alertmanager would check all the time and send a message.
