#!/usr/bin/env bash
# IAM checks against Floci (needs the stack from `make aws`, docker, jq, terraform).
#   1. RDS: an IAM token of the service's user logs in; one without rds-db:connect is refused.
#   2. AWS API: the service's keys cannot call anything else.
#   3. Policies: Floci has no IAM auth on MSK, so Kafka permissions are simulated.
set -euo pipefail
cd "$(dirname "$0")/.."
TF="terraform -chdir=infra/terraform"
failed=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; failed=1; }

REGION=eu-west-1
# aws_as <key id> <secret> <args...>
aws_as() {
  local id=$1 secret=$2
  shift 2
  docker run --rm --network host -e AWS_ACCESS_KEY_ID="$id" -e AWS_SECRET_ACCESS_KEY="$secret" \
    -e AWS_REGION=$REGION amazon/aws-cli:2.43.4 --endpoint-url http://localhost:4566 "$@"
}
admin() { aws_as test test "$@"; }

url=$($TF output -raw rds_iam_jdbc_url)
port=$(sed -E 's#.*://[^:]+:([0-9]+)/.*#\1#' <<<"$url")
keys=$($TF output -json local_access_keys)
id=$(jq -er '."orders-service".id' <<<"$keys")
secret=$(jq -er '."orders-service".secret' <<<"$keys")

login() { # login <key id> <secret> <db user>
  local token
  token=$(aws_as "$1" "$2" rds generate-db-auth-token --hostname host.minikube.internal --port "$port" --username "$3")
  PGPASSWORD=$token docker run --rm --add-host host.minikube.internal:host-gateway -e PGPASSWORD postgres:16-alpine \
    psql "host=host.minikube.internal port=$port dbname=orders user=$3 sslmode=require" -tAc 'select current_user' 2>&1
}

[[ $(login "$id" "$secret" orders_service) == orders_service ]] \
  && pass "RDS: orders-service logs in with its IAM token" || fail "RDS: orders-service logs in with its IAM token"

ship_id=$(jq -er '."shipping-service".id' <<<"$keys")
ship_secret=$(jq -er '."shipping-service".secret' <<<"$keys")
out=$(login "$ship_id" "$ship_secret" orders_service || true)
grep -q "authentication failed" <<<"$out" \
  && pass "RDS: shipping-service is refused (no rds-db:connect)" || fail "RDS: shipping-service is refused: $out"

out=$(aws_as "$id" "$secret" iam list-users 2>&1 || true)
grep -q AccessDenied <<<"$out" && pass "API: a service key cannot list IAM users" || fail "API: IAM not enforced: $out"

cluster=$(admin kafka list-clusters --query 'ClusterInfoList[0].ClusterArn' --output text)
topic="${cluster/:cluster\//:topic/}/orders"
expect() { # expect <role> <action> <allowed|implicitDeny>
  local got
  got=$(admin iam simulate-principal-policy --policy-source-arn "arn:aws:iam::000000000000:role/golden-path-$1" \
    --action-names "$2" --resource-arns "$topic" --query 'EvaluationResults[0].EvalDecision' --output text)
  [[ $got == "$3" ]] && pass "MSK policy: $1 $2 -> $3" || fail "MSK policy: $1 $2 -> $got, expected $3"
}
expect orders-service kafka-cluster:WriteData allowed
expect orders-service kafka-cluster:ReadData implicitDeny
expect shipping-service kafka-cluster:ReadData allowed
expect shipping-service kafka-cluster:WriteData implicitDeny
expect kafka-lag-collector kafka-cluster:ReadData implicitDeny

exit $failed
