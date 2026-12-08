#!/usr/bin/env bash
# Static tests for charts/java-service. Needs helm and docker (kubeconform).
set -euo pipefail
cd "$(dirname "$0")/.."
CHART=charts/java-service
VALUES=$CHART/examples/orders-service-local.yaml
CONSUMER_VALUES=$CHART/examples/shipping-service-local.yaml
KUBECONFORM=ghcr.io/yannh/kubeconform:v0.6.7
failed=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; failed=1; }

helm lint "$CHART" -f "$VALUES" --strict
helm lint "$CHART" -f "$CONSUMER_VALUES" --strict

render() { helm template orders-service "$CHART" -f "$VALUES" "$@"; }
# shellcheck disable=SC2120 # called with arguments through "$svc" below
render_consumer() { helm template shipping-service "$CHART" -f "$CONSUMER_VALUES" "$@"; }
# EKS modes, with what `terraform output -json helm_values` gives.
IAM=(--set 'aws.rds.url=jdbc:aws-wrapper:postgresql://db.x.eu-west-1.rds.amazonaws.com:5432/orders?wrapperPlugins=iam&sslmode=require'
  --set aws.rds.username=orders_service
  --set 'aws.msk.bootstrapServers=b-1.x.kafka.eu-west-1.amazonaws.com:9098')
POD=(--set aws.identity.mode=pod-identity "${IAM[@]}")
IRSA=(--set aws.identity.mode=irsa --set aws.identity.roleArn=arn:aws:iam::123456789012:role/golden-path-x "${IAM[@]}")

# Both modes must render valid Kubernetes manifests.
for enabled in true false; do
  if render --set observability.enabled=$enabled | docker run --rm -i "$KUBECONFORM" -strict -summary -; then
    pass "manifests valid (observability=$enabled)"
  else
    fail "manifests valid (observability=$enabled)"
  fi
done

if render_consumer | docker run --rm -i "$KUBECONFORM" -strict -summary -; then
  pass "manifests valid (consumer)"
else
  fail "manifests valid (consumer)"
fi

for svc in render render_consumer; do
  for mode in POD IRSA; do
    declare -n flags=$mode
    if $svc "${flags[@]}" | docker run --rm -i "$KUBECONFORM" -strict -summary -; then
      pass "manifests valid ($mode, $svc)"
    else
      fail "manifests valid ($mode, $svc)"
    fi
    unset -n flags
  done
done

agent='-javaagent:/otel-agent/opentelemetry-javaagent.jar'
out=$(render)
grep -q -- "$agent" <<<"$out" && pass "agent injected by default" || fail "agent injected by default"
out=$(render --set observability.enabled=false)
grep -q -- "$agent" <<<"$out" && fail "kill switch removes the agent" || pass "kill switch removes the agent"

# The producer gets RDS; the consumer only MSK and its own consumer group.
out=$(render --set aws.identity.mode=secrets)
grep -q SPRING_DATASOURCE_PASSWORD <<<"$out" && grep -q "name: orders-service-msk" <<<"$out" \
  && pass "producer: RDS and MSK wired" || fail "producer: RDS and MSK wired"
out=$(render_consumer)
if ! grep -q SPRING_DATASOURCE <<<"$out" && grep -q "name: shipping-service-msk" <<<"$out" \
  && grep -q '"shipping-service"' <<<"$(grep -A1 CONSUMER_GROUPID <<<"$out")"; then
  pass "consumer: MSK and own consumer group, no database"
else
  fail "consumer: MSK and own consumer group, no database"
fi

# EKS modes: the ServiceAccount Terraform trusts, IAM auth, no Secret.
out=$(render "${POD[@]}")
if grep -q "serviceAccountName: orders-service-java-service" <<<"$out" && grep -q AWS_MSK_IAM <<<"$out" \
  && ! grep -qE "secretKeyRef|eks.amazonaws.com/role-arn|DATASOURCE_PASSWORD" <<<"$out"; then
  pass "pod-identity: ServiceAccount, IAM auth, no Secret"
else
  fail "pod-identity: ServiceAccount, IAM auth, no Secret"
fi
out=$(render "${IRSA[@]}")
if grep -q 'eks.amazonaws.com/role-arn: "arn:aws:iam::123456789012:role/golden-path-x"' <<<"$out" \
  && ! grep -q secretKeyRef <<<"$out"; then
  pass "irsa: role annotation, no Secret"
else
  fail "irsa: role annotation, no Secret"
fi
out=$(render)
if grep -q AWS_ACCESS_KEY_ID <<<"$out" && grep -q software.amazon.jdbc.Driver <<<"$out" \
  && ! grep -qE "DATASOURCE_PASSWORD|kind: ServiceAccount" <<<"$out"; then
  pass "local-iam: IAM database login, no password"
else
  fail "local-iam: IAM database login, no password"
fi
out=$(render --set aws.identity.mode=secrets)
! grep -qE "kind: ServiceAccount|serviceAccountName|SASL|AWS_ACCESS_KEY_ID" <<<"$out" \
  && pass "secrets mode: no ServiceAccount, no SASL" || fail "secrets mode: no ServiceAccount, no SASL"

# Guardrails: each of these must be rejected by values.schema.json.
reject() {
  local name=$1 out
  shift
  if out=$(render "$@" 2>&1); then
    fail "rejects $name"
  elif grep -q "values don't meet the specifications" <<<"$out"; then
    pass "rejects $name"
  else
    fail "rejects $name (failed for another reason: $out)"
  fi
}
reject "missing team" --set owner.team=
reject "latest image tag" --set image.tag=latest
reject "JAVA_TOOL_OPTIONS override" --set env.JAVA_TOOL_OPTIONS=x
reject "OTEL_* override" --set env.OTEL_TRACES_SAMPLER=always_on
reject "datasource URL override" --set env.SPRING_DATASOURCE_URL=x
reject "bootstrap servers override" --set env.SPRING_KAFKA_BOOTSTRAPSERVERS=x
reject "Kafka SASL override" --set env.SPRING_KAFKA_PROPERTIES_SASL_MECHANISM=PLAIN
reject "static AWS credential" --set env.AWS_ACCESS_KEY_ID=x
reject "floating agent version" --set observability.agent.tag=latest
reject "missing memory limit" --set resources.limits.memory=null
reject "unknown top-level key (typo)" --set observabilty.enabled=false
reject "unknown aws key (typo)" --set aws.rds.enable=false
reject "local-iam outside the local environment" --set environment=prod
reject "unknown identity mode" --set aws.identity.mode=keys
reject "IRSA without role ARN" "${IRSA[@]}" --set aws.identity.roleArn=
reject "IAM mode with a plain JDBC URL" "${POD[@]}" --set 'aws.rds.url=jdbc:postgresql://x:5432/orders'
reject "IAM mode with a password in the URL" "${POD[@]}" --set 'aws.rds.url=jdbc:aws-wrapper:postgresql://x/orders?wrapperPlugins=iam&password=x'
reject "IAM mode with plaintext brokers" "${POD[@]}" --set aws.msk.bootstrapServers=x:9092
reject "IAM mode without database user" "${POD[@]}" --set aws.rds.username=

# ...while ordinary team settings must still be accepted.
render --set-string env.SPRING_DATASOURCE_HIKARI_MAXIMUMPOOLSIZE=5,env.LOG_LEVEL=debug >/dev/null \
  && pass "accepts team env variables" || fail "accepts team env variables"

exit $failed
