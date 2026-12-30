#!/bin/bash
check() {
    code=$(curl -k -s -o /dev/null --max-time 5 -w "%{http_code}" "$2")

	if [ "$code" = "200" ]; then
		echo "OK	$1"
	else
		echo "BROKEN	$1 ($code)"
	    broken=1
    fi
}

for try in {1..30}; do
    echo "Try $try"
    broken=0
    prometheusIP=$(kubectl get node gpu-lab-control-plane -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')

    check "Prometheus" 	            "http://$prometheusIP:30090/query"
    check "Grafana" 	            "http://$prometheusIP:30300/api/health"
    check "nginx" 		            "https://localhost:8443/healthz"
    check "DCGM exporter" 	        "http://localhost:9400/metrics"
    check "Grafana through nginx"   "https://localhost:8443/grafana/api/health"

    if [ "$broken" = 0 ]; then
        break
    fi
    sleep 5
done

exit $broken
