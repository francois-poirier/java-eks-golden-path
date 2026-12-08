#!/usr/bin/env bash
# SLO drill: causes a real incident and checks that it pages.
#   ./scripts/slo-drill.sh [http|event|lag]
# lag   -> shipping-service is scaled to 0 while orders keep arriving (KafkaConsumerStalled)
# http  -> orders-service answers 500 to half of its requests (SLO http-availability)
# event -> shipping-service fails half of the events it processes (SLO events-availability)
# Passes when Alertmanager receives SLOErrorBudgetBurnFast for that service, routed to
# the "page" receiver. It refuses to run while that page is already firing (it would
# prove nothing). The page clears by itself 5 to 30 minutes after the drill (short
# windows); the slow-burn ticket stays for hours, as it would after a real incident.
set -euo pipefail
MODE="${1:-http}"
case "$MODE" in
  http) SVC=orders-service; SLO=http-availability ;;
  event) SVC=shipping-service; SLO=events-availability ;;
  lag) SVC=shipping-service; SLO=lag ;;
  *) echo "usage: $0 [http|event|lag]" >&2; exit 2 ;;
esac

if [[ "$MODE" == lag ]]; then
  deploy=deploy/shipping-service-java-service
  replicas=$(kubectl -n shipping get "$deploy" -o jsonpath='{.spec.replicas}')
  # Whatever happens, put the consumer back.
  trap 'kubectl -n shipping scale "$deploy" --replicas="$replicas"' EXIT
  kubectl -n shipping scale "$deploy" --replicas=0
  kubectl -n orders run "slo-drill-$$" -i --rm --quiet --restart=Never --image=curlimages/curl:8.11.1 -- sh -s <<'EOF'
for i in $(seq 20); do curl -s -o /dev/null http://orders-service-java-service/order; done
echo "Waiting for the page (up to 12 minutes)..."
for i in $(seq 1 144); do
  if curl -s -G http://prometheus-alertmanager.observability.svc.cluster.local:9093/api/v2/alerts \
    --data-urlencode 'filter=alertname="KafkaConsumerStalled"' --data-urlencode 'filter=service="shipping-service"' \
    | grep -q '"receivers":\[{"name":"page"}\]'; then
    echo "PASS  shipping-service paged for consumer stall after ~$((i * 5))s"; exit 0
  fi
  sleep 5
done
echo "FAIL  no page for the stalled consumer"; exit 1
EOF
  exit
fi

kubectl -n orders run "slo-drill-$$" -i --rm --quiet --restart=Never --image=curlimages/curl:8.11.1 \
  --env="MODE=$MODE" --env="SVC=$SVC" --env="SLO=$SLO" -- sh -s <<'EOF'
URL=http://orders-service-java-service/order
AM=http://prometheus-alertmanager.observability.svc.cluster.local:9093
paging() {
  curl -s -G "$AM/api/v2/alerts" --data-urlencode 'filter=alertname="SLOErrorBudgetBurnFast"' \
    --data-urlencode "filter=service=\"$SVC\"" --data-urlencode "filter=slo=\"$SLO\"" \
    | grep -q '"receivers":\[{"name":"page"}\]'
}

if paging; then
  echo "SKIP  $SVC is already paging for $SLO: wait until it clears (up to 30 minutes), then retry"
  exit 1
fi

# 200 requests, every other one failing: above the 100 events/hour needed to page.
echo "Injecting failures ($MODE) into $SVC..."
for i in $(seq 1 100); do
  curl -s -o /dev/null "$URL?fail=$MODE"
  curl -s -o /dev/null "$URL"
done

echo "Waiting for the page (up to 6 minutes)..."
for i in $(seq 1 72); do
  if paging; then
    echo "PASS  $SVC paged for $SLO after ~$((i * 5))s (receiver: page)"
    exit 0
  fi
  sleep 5
done
echo "FAIL  no page for $SVC / $SLO"
exit 1
EOF
