#!/usr/bin/env bash
# Runs the real eureka job against a real Eureka server and checks the target labels. Needs Docker and PyYAML.
set -euo pipefail
cd "$(dirname "$0")/../.."

NET="tpivariant-prom-$$"
WORK="$(mktemp -d ./.prom-test.XXXXXX)"; ABS="$PWD/${WORK#./}"
cleanup() { docker rm -f "$NET-eureka" "$NET-prom" >/dev/null 2>&1 || true; docker network rm "$NET" >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT

# Keep only the eureka job of the real file and point it at the test Eureka.
python3 - "$WORK/prometheus.yml" "$NET-eureka" <<'PY'
import sys, yaml
cfg = yaml.safe_load(open("monitoring/prometheus.yml"))
jobs = [j for j in cfg["scrape_configs"] if j["job_name"] == "eureka"]
assert len(jobs) == 1, "the eureka job is missing"
jobs[0]["eureka_sd_configs"][0]["server"] = f"http://{sys.argv[2]}:8761/eureka"
jobs[0]["eureka_sd_configs"][0]["refresh_interval"] = "5s"
yaml.safe_dump({"global": {"scrape_interval": "5s"}, "scrape_configs": jobs}, open(sys.argv[1], "w"))
PY

docker network create "$NET" >/dev/null
docker run -d --name "$NET-eureka" --network "$NET" -p 127.0.0.1::8761 steeltoeoss/eureka-server:4.1.1 >/dev/null
EU="http://127.0.0.1:$(docker port "$NET-eureka" 8761/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 90); do curl -fs "$EU/actuator/health" 2>/dev/null | grep -q UP && break; sleep 1; done
curl -fs "$EU/actuator/health" | grep -q UP || { echo "FAIL Eureka did not start"; exit 1; }

register() { # app instanceId ip hint(optional)
  local meta="\"management.port\":\"8091\""
  [ -n "${4:-}" ] && meta="$meta,\"hint\":\"$4\""
  curl -fs -X POST -H 'Content-Type: application/json' "$EU/eureka/apps/$1" -d "{\"instance\":{\"instanceId\":\"$2\",\"hostName\":\"$2\",\"app\":\"$1\",\"ipAddr\":\"$3\",\"status\":\"UP\",\"port\":{\"\$\":8090,\"@enabled\":\"true\"},\"dataCenterInfo\":{\"@class\":\"com.netflix.appinfo.InstanceInfo\$DefaultDataCenterInfo\",\"name\":\"MyOwn\"},\"metadata\":{$meta}}}"
}
register X-SERVICE x-stable 100.64.0.1
register X-SERVICE x-ramiro 100.64.0.2 ramiro
register X-SERVICE x-multi  100.64.0.3 qa,martina
register X-SERVICE x-typo   100.64.0.4 Ramiro

docker run -d --name "$NET-prom" --network "$NET" -p 127.0.0.1::9090 -v "$ABS/prometheus.yml:/etc/prometheus/prometheus.yml:ro" prom/prometheus:v3.13.3 >/dev/null
PR="http://127.0.0.1:$(docker port "$NET-prom" 9090/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 90); do
  n="$(curl -fs "$PR/api/v1/targets?state=active" 2>/dev/null | python3 -c 'import sys,json;print(len(json.load(sys.stdin)["data"]["activeTargets"]))' 2>/dev/null || echo 0)"
  [ "$n" -ge 4 ] && break; sleep 1
done

curl -fs "$PR/api/v1/targets?state=active" | python3 -c '
import sys, json
targets = json.load(sys.stdin)["data"]["activeTargets"]
by_ip = {t["discoveredLabels"]["__meta_eureka_app_instance_ip_addr"]: t["labels"] for t in targets}
expect = {
    "100.64.0.1": ("x-service", None),
    "100.64.0.2": ("x-service-variant", "ramiro"),
    "100.64.0.3": ("x-service-variant", "qa"),
    "100.64.0.4": ("x-service-variant", None),
}
bad = 0
for ip, (job, variant) in expect.items():
    got = by_ip.get(ip)
    if got is None:
        print(f"FAIL {ip} is not a target"); bad = 1; continue
    job_got = got.get("job")
    variant_got = got.get("variant")
    ok = job_got == job and variant_got == variant
    print(("ok   " if ok else "FAIL ") + f"{ip}: job={job_got} variant={variant_got} (expected job={job} variant={variant})")
    bad |= 0 if ok else 1
sys.exit(bad)
'
