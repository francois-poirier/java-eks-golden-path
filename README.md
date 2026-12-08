# Golden Path · Java (Spring Boot) microservices on EKS

A paved path for Spring Boot services that use **Amazon RDS (PostgreSQL)** and **Amazon MSK (Kafka)**, with
observability **without code changes**. AWS is emulated by [Floci](https://floci.io/floci/) (`localhost:4566`)
and EKS by minikube. `orders-service` handles an HTTP request, queries PostgreSQL and publishes to Kafka;
`shipping-service` consumes the message. Tempo shows the whole flow as one trace.

**Full reference, step by step:** [Español](docs/informe-poc.es.md) · [Français](docs/rapport-poc.fr.md).
The Spanish reference is also a training guide: a learning path (section 0), file-by-file explanations,
12 hands-on exercises (section 15) and self-assessment questions (section 16).

- [Architecture](#architecture)
- [Prerequisites](#prerequisites)
- [Quick start](#quick-start)
- [Explore the telemetry](#explore-the-telemetry)
- [Identity](#identity-local-and-eks)
- [Contract with development teams](#contract-with-development-teams)
- [Guardrails](#guardrails-valuesschemajson)
- [SLOs and alerts](#slos-and-alerts)
- [Troubleshooting](#troubleshooting)
- [Limitations](#limitations)

## Architecture

```mermaid
flowchart LR
  subgraph host["Your machine (Docker)"]
    floci["Floci :4566<br/>AWS API"]
    pg[("RDS PostgreSQL :7001")]
    msk[["MSK (Redpanda) :9300"]]
  end
  subgraph k8s["minikube (profile golden-path-eks)"]
    app["orders-service<br/>+ OTel agent"]
    cons["shipping-service<br/>+ OTel agent"]
    col["OTel Collector"]
    lag["Lag collector"]
    prom["Prometheus"]
    tempo["Tempo"]
    loki["Loki"]
    graf["Grafana"]
    am["Alertmanager"]
  end
  tf["Terraform"] --> floci
  floci --> pg
  floci --> msk
  app -- JDBC --> pg
  app -- produce --> msk
  msk -- consume --> cons
  lag -- offsets --> msk
  app --> col
  cons --> col
  col --> tempo
  col --> prom
  col --> loki
  lag --> prom
  prom --> am
  graf --> prom
  graf --> tempo
  graf --> loki
```

| Path | Content | Owner |
|---|---|---|
| `infra/floci/` | local AWS emulator | platform |
| `infra/terraform/` | MSK, RDS, IAM, Pod Identity / IRSA | platform |
| `charts/java-service/` | base chart and guardrails | platform |
| `platform/observability/` | LGTM stack, lag collector, RED dashboard, SLO rules | platform |
| `charts/java-service/examples/*.yaml` | per-service values | service team |
| `examples/` | sample apps, no telemetry code | example |
| `scripts/` | smoke, IAM and chart tests, SLO drills | platform |
| `docs/runbooks/` | what to do when an alert fires | platform |

### How one request becomes one trace

1. `GET /order` reaches `orders-service`; the OTel agent (loaded through `JAVA_TOOL_OPTIONS`) opens a server span.
2. The SQL query and the Kafka send become child spans; the agent writes a `traceparent` header into the message.
3. In `shipping-service` the agent reads that header, so the `process` span joins the same trace.
4. Logs written inside a span carry its `trace_id`: Grafana jumps from the trace to its logs and back.

No line of tracing code exists in either application.

## Prerequisites

`docker` (with compose), `minikube`, `kubectl`, `helm` (3 or 4), `terraform` >= 1.7, `curl`, `jq`, `make`,
`python3`. On Fedora:

```bash
sudo dnf install helm jq make
sudo dnf install dnf-plugins-core
sudo dnf config-manager addrepo --from-repofile=https://rpm.releases.hashicorp.com/fedora/hashicorp.repo
sudo dnf install terraform
```

Ports `4566`, `7001-7010` and `9300` must be free. The cluster is given 6 CPUs and 8 GB of RAM.

## Quick start

```bash
make up      # everything below, in order
make down    # removes the cluster, the emulator, its data and the Terraform state
```

| Step | Command | What it does |
|---|---|---|
| 1 | `make cluster` | minikube profile `golden-path-eks` |
| 2-3 | `make aws` | Floci, then MSK + topic, RDS, IAM |
| 4 | `make observability` | Prometheus, Loki, Tempo, Grafana, two collectors |
| 5-6 | `make app` | builds the images, creates the Secrets, deploys with the chart |
| 7 | `make smoke` | 13 end-to-end checks |
| 8 | `make iam-test` | 8 permission checks |

Other targets: `make test` (static tests), `make slo-drill` (`MODE=http`, `event` or `lag`), `make help`.

**Floci keeps nothing across restarts.** After restarting it or your machine: `make down && make up`.

## Explore the telemetry

Each `port-forward` keeps its terminal busy.

```bash
kubectl -n observability port-forward svc/grafana 3000:80          # http://localhost:3000  admin/admin
kubectl -n orders port-forward svc/orders-service-java-service 8080:80
for i in $(seq 20); do curl -s http://localhost:8080/order; echo; done
```

- **Dashboards → Golden Path → Java service · RED**: rate, errors, duration and consumer lag.
- Explore → Tempo: `{resource.service.name="orders-service"}`
- Explore → Loki: `{service_name="shipping-service"}`
- Explore → Prometheus: `slo:sli_error:ratio_rate5m` (error ratio of every SLO), `kafka_consumer_group_lag_sum`
- Alertmanager: `kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093`

## Identity: local and EKS

| `aws.identity.mode` | Where | Credentials |
|---|---|---|
| `local-iam` | Floci | IAM user per service, same policy as its role; RDS login with an IAM token |
| `secrets` (chart default) | any | database password from a Kubernetes Secret |
| `pod-identity` | EKS | IAM role through a Pod Identity association; no Secret |
| `irsa` | EKS | IAM role through the cluster OIDC provider; no Secret |

| Service | MSK | RDS |
|---|---|---|
| `orders-service` | write to the topic | `rds-db:connect` as `orders_service` |
| `shipping-service` | read the topic, its consumer group | none |

Deploying on an existing EKS cluster (separate state; run from a machine that reaches the VPC, with `aws`,
`psql` and `jq`; Pod Identity needs the `eks-pod-identity-agent` add-on):

```bash
terraform -chdir=infra/terraform workspace new aws
terraform -chdir=infra/terraform apply -var target=aws -var vpc_id=<vpc> \
  -var 'private_subnet_ids=["<a>","<b>","<c>"]' -var eks_cluster_name=<cluster> \
  -var eks_node_security_group_id=<sg>
# IRSA instead: add -var identity_mode=irsa -var oidc_issuer_url=<issuer>

terraform -chdir=infra/terraform output -json helm_values | jq '."orders-service"' > orders-aws.json
helm upgrade --install orders-service charts/java-service -n orders --create-namespace \
  -f charts/java-service/examples/orders-service-local.yaml -f orders-aws.json \
  --set environment=aws --set image.repository=<registry>/orders-service

terraform -chdir=infra/terraform workspace select default   # back to local
```

> **Never run on real AWS.** `target=aws` is only planned with a mocked provider and the chart is only rendered
> in the EKS modes. The consumer lag collector is **not** configured for MSK IAM yet.

## Contract with development teams

A team provides `image.repository`, `image.tag` and `owner.team`. In the application:

- `spring-boot-starter-actuator` (probes), `spring-kafka`, and for database users `postgresql`.
- IAM: `aws-advanced-jdbc-wrapper` and AWS SDK `rds`; on EKS also `aws-msk-iam-auth` and `sts`.
- Let Spring Boot configure the datasource and Kafka; no URLs or credentials in code.
- No other OTel or Micrometer OTLP exporter.
- Kafka listeners let exceptions propagate, so the agent marks the span as failed. Choose the retries on
  purpose: **each attempt counts as an event** in the SLO.

## Guardrails (values.schema.json)

- `owner.team`, `image.*` and `resources.limits.memory` are required; `latest` is rejected.
- The agent version is an exact semver.
- Unknown keys are rejected at the root, in `aws` and in `observability`: a typo fails the deploy.
- `env` cannot override `JAVA_TOOL_OPTIONS`, `OTEL_*`, `AWS_*`, the datasource or the Kafka wiring.
- EKS modes require an IAM JDBC URL without password, brokers on port 9098, and a role ARN for IRSA.
- `local-iam` is rejected outside `environment: local`.
- Kill switch: `observability.enabled=false`.

## SLOs and alerts

Four SLOs over 30 days for every service, defined once in `platform/observability/slo/generate.py`:

| SLO | Objective | Bad event |
|---|---|---|
| `http-availability` | 99.5% | HTTP 5xx |
| `http-latency` | 99% | slower than 500 ms |
| `events-availability` | 99.5% | Kafka message whose `process` span failed |
| `events-latency` | 99% | processed in more than 512 ms |

Multi-window, multi-burn-rate alerts ([SRE Workbook](https://sre.google/workbook/alerting-on-slos/)):
`SLOErrorBudgetBurnFast` pages, `SLOErrorBudgetBurnSlow` opens a ticket
([runbook](docs/runbooks/slo-burn.md)).

A stopped consumer burns no budget, so lag is alerted separately: `KafkaConsumerStalled` pages,
`KafkaConsumerLagHigh` and `KafkaLagMetricsMissing` open tickets ([runbook](docs/runbooks/consumer-lag.md)).

The Alertmanager receivers are empty on purpose: wire your paging and ticketing tools. After changing an SLO,
run the generator, `make test`, then `make observability`.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `port is already allocated` | another process or emulator holds 4566, 7001-7010 or 9300 |
| Terraform cannot find its resources | Floci restarted: `make down && make up` |
| `CreateContainerConfigError` or `ImagePullBackOff` | `make app` |
| `password authentication failed` | `make iam-test` |
| No consumer lag in Grafana | `kubectl -n observability logs deploy/kafka-lag-collector` |
| Collectors log `connection refused` just after install | the backends are still starting |

## Limitations

- IAM is enforced on the AWS API and RDS logins, **not on MSK**: the local broker has no authentication.
- `local-iam` uses long-lived access keys in a Secret.
- Consumer SLIs come from traces: exact at 100% sampling, an undercount below it.
- The RDS and MSK ports listen on all host interfaces. Do not use this on an untrusted network.
- Observability settings (single replicas, `admin/admin`, 100% sampling) are for local use only.

The complete list is in the reference documents.

## License

[MIT](LICENSE)
