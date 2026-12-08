#!/usr/bin/env bash
# Turns Terraform outputs into the Secrets expected by the java-service chart.
#   ./infra/terraform/create-k8s-secrets.sh <release> [namespace] [components]
# components: comma-separated list, default "rds,msk". Least privilege:
# give each service only what it uses.
#   rds -> <release>-rds (url, username, password)
#   msk -> <release>-msk (bootstrap-servers)
#   rds-iam -> <release>-rds (url, username) and <release>-aws (access-key-id,
#              secret-access-key): IAM database login, no password
# Local emulator only: on EKS the chart uses Pod Identity / IRSA and no Secret.
set -euo pipefail

RELEASE="${1:?usage: $0 <release> [namespace] [rds,rds-iam,msk]}"
NS="${2:-default}"
COMPONENTS="${3:-rds,msk}"
TF="terraform -chdir=$(dirname "$0")"

kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create ns "$NS"

secret() { # secret <name> <key=value>...
  local name=$1
  shift
  local args=()
  for kv in "$@"; do args+=(--from-literal="$kv"); done
  kubectl -n "$NS" create secret generic "$name" "${args[@]}" --dry-run=client -o yaml | kubectl apply -f -
}

# Refuse empty values: without a state, `terraform output` succeeds and prints nothing.
out() {
  local value
  value=$($TF output -raw "$1")
  if [ -z "$value" ]; then
    echo "terraform output $1 is empty: run terraform apply first (target floci)" >&2
    return 1
  fi
  printf '%s' "$value"
}

IFS=, read -ra wanted <<<"$COMPONENTS"
for c in "${wanted[@]}"; do
  case "$c" in
    rds)
      url=$(out rds_jdbc_url)
      username=$(out rds_username)
      password=$(out rds_password)
      secret "${RELEASE}-rds" url="$url" username="$username" password="$password" ;;
    rds-iam)
      url=$(out rds_iam_jdbc_url)
      username=$($TF output -json rds_iam_usernames | jq -er --arg s "$RELEASE" '.[$s]')
      keys=$($TF output -json local_access_keys | jq -ec --arg s "$RELEASE" '.[$s]')
      secret "${RELEASE}-rds" url="$url" username="$username"
      secret "${RELEASE}-aws" access-key-id="$(jq -r .id <<<"$keys")" secret-access-key="$(jq -r .secret <<<"$keys")" ;;
    msk)
      bootstrap=$(out msk_bootstrap_servers)
      secret "${RELEASE}-msk" bootstrap-servers="$bootstrap" ;;
    *)
      echo "unknown component: $c (expected rds, rds-iam or msk)" >&2
      exit 1 ;;
  esac
done

echo "Secrets for ${RELEASE} (${COMPONENTS}) ready in namespace $NS."
