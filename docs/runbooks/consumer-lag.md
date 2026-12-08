# Runbook: Kafka consumer lag

Lag is read from the broker by `kafka-lag-collector` (namespace `observability`), every 30 seconds.
**Lag** = latest offset of each partition − offset committed by the consumer group, summed per topic.
The consumer group is the service name. Rules: `platform/observability/slo/generate.py`.

Why separate alerts: a stopped consumer processes nothing, so it emits no spans and burns no SLO budget.
Only the broker can tell that messages are piling up.

| Alert | Severity | Condition | Fires after |
|---|---|---|---|
| `KafkaConsumerStalled` | page | lag > 0 during all of the last 5 min **and** committed offset unchanged for 5 min | ~7 min (5 min window + 2 min `for`) |
| `KafkaConsumerLagHigh` | ticket | lag above 1000 messages during all of the last 15 min | ~20 min (15 min window + 5 min `for`) |
| `KafkaLagMetricsMissing` | ticket | no `kafka_brokers` metric | 10 min |

Labels: `service` (= consumer group), `topic`, `severity`.

## Useful queries

```promql
kafka_consumer_group_lag_sum{group="<service>"}                     # messages waiting, per topic
changes(kafka_consumer_group_offset_sum{group="<service>"}[5m])     # 0 = offset frozen
rate(kafka_consumer_group_offset_sum{group="<service>"}[5m])        # consume rate (messages/s)
kafka_brokers                                                       # the collector reaches the broker
```

The **Consumer lag** panel of the RED dashboard shows the first one.

## Stalled

Names in this PoC: `shipping-service` runs in namespace `shipping`, Deployment
`shipping-service-java-service`.

1. `kubectl -n <namespace> get pods`: is the consumer running and ready? Zero replicas (someone scaled it down,
   or `make slo-drill MODE=lag` is running) is the simplest cause.
2. `kubectl -n <namespace> logs deploy/<service>-java-service -c app`: rebalance loop, authentication
   error, or a handler stuck on a dependency?
3. Check what changed: `helm -n <namespace> history <service>`; roll back if it started with a deploy.
4. Restarting is safe: consumption resumes from the committed offset.
   `kubectl -n <namespace> rollout restart deploy/<service>-java-service`.

## Falling behind

Compare the produce rate with the consume rate. Is the lag still growing, or slowly draining?

```promql
deriv(kafka_consumer_group_lag_sum{group="<service>"}[10m])         # > 0: producers are faster than the consumer
rate(kafka_consumer_group_offset_sum{group="<service>"}[5m])        # consume rate (messages/s)
```

Scale replicas (useful up to the partition count: the `orders` topic has 4) or fix the slow step shown by the
`process` span in Tempo (`{resource.service.name="<service>" && kind=consumer}`, sort by duration).

## Metrics missing

`kubectl -n observability logs deploy/kafka-lag-collector`:

| Log | Cause | Fix |
|---|---|---|
| connection refused / timeout to the broker | Redpanda container stopped or recreated | `docker ps`; `make down && make up` if Floci restarted |
| `secret "kafka-lag-collector-msk" not found` (pod not starting) | Secret missing | `make observability` |
| SASL / authentication error (EKS) | the collector has no IAM configuration yet | known limitation, see the reference document |

## Is it over?

The lag goes back down towards 0 and `changes(kafka_consumer_group_offset_sum[5m])` is above 0. The page
clears on the next evaluation once the offset moves.

## Not covered

- A new consumer that has never committed an offset has no lag series.
- A consumer group whose name is not the service name is not linked to the dashboard.

## Related

- Error budget alerts: [slo-burn](slo-burn.md).
- Full explanation: reference document, section 12.7
  ([Español](../informe-poc.es.md) · [Français](../rapport-poc.fr.md)).
