# Health check script

**Problem:** to know if the lab works, I had to open each service myself.

**Solution:** [scripts/check.sh](../scripts/check.sh) asks every service for one page with `curl`. Status 200 means OK, anything else is reported with its number.

```
$ bash scripts/check.sh
Try 1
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
- **The IP of the kind node is looked up in every round.** Right after a start the node doesn't answer yet, so the first lookup can be empty.

## Waiting for the lab
After a restart the lab needs about a minute. The script repeats all checks until everything answers, up to 30 times with 5 seconds between the rounds. Each request may take 5 seconds at most, so a service that hangs can't block the script.

For a quick check I give the number of rounds: `bash scripts/check.sh 1`. Without a number it stays at 30.

**Tested with a real failure:** I stopped the kind node, started the script, and started the node again while it was running. The script found the lab ready after about 6 rounds and ended with exit code 0.

## Exit code
The script ends with 0 as soon as everything is fine, and with 1 if something is still broken after the last round. Another tool can react to that. I tested the broken case with a wrong port for the DCGM exporter:

```
$ sed 's/9400/9499/' scripts/check.sh | bash -s 2; echo "exit code: $?"
...
BROKEN  DCGM exporter (000)
...
exit code: 1
```
`000` means that `curl` got no answer at all.

**A bug I found while testing:** with a word instead of a number (`check.sh once`) the loop never ran, and the script still ended with 0. So it said "everything is fine" without checking anything. Now `broken` starts with 1, so a run without any check counts as a failure.

## Limits
- Prometheus is not checked through nginx. nginx asks for the password first, and I don't want a password in the script.
- I start the script by hand. In production, Prometheus and Alertmanager would check all the time and send a message.
