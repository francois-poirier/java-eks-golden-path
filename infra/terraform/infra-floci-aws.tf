###############################################################################
# Golden Path · Data infrastructure for Java (Spring Boot) microservices on EKS
#   - Amazon MSK          (Kafka cluster + topic)
#   - Amazon RDS          (PostgreSQL)
#   - IAM                 (one least-privilege role per service)
#
# Default target: Floci at http://localhost:4566. Pods use Kubernetes Secrets.
# `target = "aws"`: no static credential anywhere. Pods get their IAM role with
# EKS Pod Identity (default) or IRSA, and use IAM auth for MSK and RDS.
# Real AWS is validated with `terraform test` (mocked provider) only.
#
#   docker compose -f infra/floci/compose.yaml up -d
#   terraform -chdir=infra/terraform init && terraform -chdir=infra/terraform apply
###############################################################################

terraform {
  required_version = ">= 1.7"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

# ----------------------------------------------------------------------------
# Variables (with validation: failing early is cheaper than failing at runtime)
# ----------------------------------------------------------------------------

variable "target" {
  description = "Where to provision: 'floci' (local emulator) or 'aws' (real account)."
  type        = string
  default     = "floci"

  validation {
    condition     = contains(["floci", "aws"], var.target)
    error_message = "target must be 'floci' or 'aws'."
  }
}

variable "region" {
  type    = string
  default = "eu-west-1"
}

variable "floci_endpoint" {
  type    = string
  default = "http://localhost:4566"
}

variable "data_plane_host" {
  description = "Floci only: host the PODS use to reach RDS and MSK. Must match FLOCI_SERVICES_MSK_BOOTSTRAP_HOSTNAME."
  type        = string
  default     = "host.minikube.internal"
}

variable "name" {
  description = "Prefix of the shared data resources."
  type        = string
  default     = "golden-path"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.name))
    error_message = "name: lowercase, digits and dashes, 3-31 characters."
  }
}

variable "team" {
  description = "Owning team (required: every piece of the golden path has an owner)."
  type        = string
  default     = "platform"
}

variable "database_name" {
  type    = string
  default = "orders"
}

variable "topic" {
  type    = string
  default = "orders"
}

variable "topic_partitions" {
  type    = number
  default = 4
}

variable "vpc_id" {
  description = "AWS only: VPC of the EKS cluster."
  type        = string
  default     = null
}

variable "private_subnet_ids" {
  description = "AWS only: private subnets (at least 2 AZs) for RDS and MSK."
  type        = list(string)
  default     = []
}

variable "eks_cluster_name" {
  description = "AWS only: existing EKS cluster."
  type        = string
  default     = null
}

variable "eks_node_security_group_id" {
  description = "AWS only: security group of the pods; the only source allowed to RDS and MSK."
  type        = string
  default     = null
}

variable "identity_mode" {
  description = "How pods get their IAM role on EKS."
  type        = string
  default     = "pod-identity"

  validation {
    condition     = contains(["pod-identity", "irsa"], var.identity_mode)
    error_message = "identity_mode must be 'pod-identity' or 'irsa'."
  }
}

variable "oidc_issuer_url" {
  description = "IRSA only: OIDC issuer of the cluster (aws eks describe-cluster --query cluster.identity.oidc.issuer)."
  type        = string
  default     = "https://oidc.eks.eu-west-1.amazonaws.com/id/LOCAL"

  validation {
    condition     = startswith(var.oidc_issuer_url, "https://")
    error_message = "oidc_issuer_url must be an https URL."
  }
}

variable "workloads" {
  description = "Services deployed with the java-service chart, and what each may use (least privilege)."
  type = map(object({
    namespace = string                   # Kubernetes namespace of the release
    rds       = optional(bool, false)    # connect to the database
    msk       = optional(string, "none") # produce | consume | none
  }))
  default = {
    "orders-service"   = { namespace = "orders", rds = true, msk = "produce" }
    "shipping-service" = { namespace = "shipping", msk = "consume" }
  }

  validation {
    condition     = alltrue([for w in values(var.workloads) : contains(["produce", "consume", "none"], w.msk)])
    error_message = "workloads[*].msk must be produce, consume or none."
  }
}

locals {
  is_emulator = var.target == "floci"
  is_aws      = var.target == "aws"

  account_id = data.aws_caller_identity.current.account_id

  tags = {
    team        = var.team
    environment = local.is_emulator ? "local" : "aws"
    managed_by  = "terraform"
    golden_path = "java-spring-boot"
  }
}

# ----------------------------------------------------------------------------
# Provider: every endpoint points at Floci locally. "test" is not a secret.
# Real AWS: your profile or the pipeline's OIDC federation; no keys in the repo.
# ----------------------------------------------------------------------------

provider "aws" {
  region     = var.region
  access_key = local.is_emulator ? "test" : null
  secret_key = local.is_emulator ? "test" : null

  skip_credentials_validation = local.is_emulator
  skip_metadata_api_check     = local.is_emulator
  skip_requesting_account_id  = false

  dynamic "endpoints" {
    for_each = local.is_emulator ? [var.floci_endpoint] : []
    content {
      ec2   = endpoints.value
      eks   = endpoints.value
      iam   = endpoints.value
      kafka = endpoints.value
      rds   = endpoints.value
      sts   = endpoints.value
    }
  }

  default_tags {
    tags = local.tags
  }
}

data "aws_caller_identity" "current" {}

# Floci ships a default VPC: use it so the same resources apply locally.
data "aws_vpc" "default" {
  count   = local.is_emulator ? 1 : 0
  default = true
}

data "aws_subnets" "default" {
  count = local.is_emulator ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default[0].id]
  }
}

locals {
  vpc_id     = local.is_emulator ? data.aws_vpc.default[0].id : var.vpc_id
  subnet_ids = local.is_emulator ? slice(sort(data.aws_subnets.default[0].ids), 0, 2) : var.private_subnet_ids
}

# ----------------------------------------------------------------------------
# Network: only the EKS pods reach the data stores.
# ----------------------------------------------------------------------------

resource "aws_security_group" "data" {
  name        = "${var.name}-data"
  description = "RDS and MSK of the golden path"
  vpc_id      = local.vpc_id

  lifecycle {
    precondition {
      condition = local.is_emulator || (
        var.vpc_id != null && var.eks_cluster_name != null &&
        var.eks_node_security_group_id != null && length(var.private_subnet_ids) >= 2
      )
      error_message = "target=aws needs vpc_id, eks_cluster_name, eks_node_security_group_id and 2+ private_subnet_ids."
    }
  }
}

resource "aws_vpc_security_group_ingress_rule" "data" {
  for_each = local.is_aws ? { postgres = 5432, kafka_iam = 9098 } : {}

  security_group_id            = aws_security_group.data.id
  referenced_security_group_id = var.eks_node_security_group_id
  from_port                    = each.value
  to_port                      = each.value
  ip_protocol                  = "tcp"
}

# ----------------------------------------------------------------------------
# Amazon MSK (Kafka)
# MSK rather than Kinesis: the OTel agent propagates the trace context in Kafka
# headers, so producer and consumer share one trace with no code change.
# ----------------------------------------------------------------------------

resource "aws_msk_cluster" "this" {
  cluster_name           = var.name
  kafka_version          = "3.9.x"
  number_of_broker_nodes = local.is_emulator ? 1 : length(local.subnet_ids)

  broker_node_group_info {
    instance_type   = "kafka.m5.large"
    client_subnets  = local.is_emulator ? slice(local.subnet_ids, 0, 1) : local.subnet_ids
    security_groups = [aws_security_group.data.id]
  }

  # Real AWS: TLS only, IAM authentication only.
  dynamic "client_authentication" {
    for_each = local.is_aws ? [1] : []
    content {
      unauthenticated = false
      sasl {
        iam = true
      }
    }
  }

  dynamic "encryption_info" {
    for_each = local.is_aws ? [1] : []
    content {
      encryption_in_transit {
        client_broker = "TLS"
        in_cluster    = true
      }
    }
  }
}

# Floci: the broker is a Redpanda container without topic auto-creation. Requires docker.
# If the broker container is recreated:
#   terraform apply -replace='terraform_data.floci_topic[0]'
resource "terraform_data" "floci_topic" {
  count = local.is_emulator ? 1 : 0

  triggers_replace = [aws_msk_cluster.this.arn, var.topic, var.topic_partitions]

  provisioner "local-exec" {
    # The container name is the first bootstrap address ("<container>:9092,<host>:<port>").
    command = <<-SH
      set -eu
      broker='${split(":", aws_msk_cluster.this.bootstrap_brokers)[0]}'
      for i in $(seq 30); do
        docker exec "$broker" rpk cluster health 2>/dev/null | grep -qE 'Healthy: +true' && break
        sleep 2
      done
      docker exec "$broker" rpk topic describe '${var.topic}' >/dev/null 2>&1 && exit 0
      docker exec "$broker" rpk topic create '${var.topic}' -p ${var.topic_partitions}
    SH
  }
}

resource "aws_msk_topic" "this" {
  count = local.is_aws ? 1 : 0

  cluster_arn        = aws_msk_cluster.this.arn
  name               = var.topic
  partition_count    = var.topic_partitions
  replication_factor = min(3, length(local.subnet_ids))
}

# ----------------------------------------------------------------------------
# Amazon RDS (PostgreSQL)
# ----------------------------------------------------------------------------

# Floci only. On AWS, RDS generates the master password into Secrets Manager.
resource "random_password" "db" {
  count   = local.is_emulator ? 1 : 0
  length  = 24
  special = false
}

resource "aws_db_subnet_group" "this" {
  count      = local.is_aws ? 1 : 0
  name       = var.name
  subnet_ids = local.subnet_ids
}

resource "aws_db_instance" "this" {
  identifier        = var.name
  engine            = "postgres"
  engine_version    = "16"
  instance_class    = "db.t4g.micro"
  allocated_storage = 20
  db_name           = var.database_name
  username          = "platform_admin"

  password                    = local.is_emulator ? random_password.db[0].result : null
  manage_master_user_password = local.is_aws ? true : null

  iam_database_authentication_enabled = true
  storage_encrypted                   = local.is_aws
  publicly_accessible                 = false
  db_subnet_group_name                = local.is_aws ? aws_db_subnet_group.this[0].name : null
  vpc_security_group_ids              = [aws_security_group.data.id]

  backup_retention_period   = local.is_aws ? 7 : 0
  deletion_protection       = local.is_aws
  skip_final_snapshot       = local.is_emulator
  final_snapshot_identifier = local.is_aws ? "${var.name}-final" : null
  apply_immediately         = local.is_emulator
}

# ----------------------------------------------------------------------------
# IAM: one role per service. Floci records roles and policies but does not
# enforce them; on EKS they are the only credential of the pod.
# ----------------------------------------------------------------------------

locals {
  oidc_host = trimsuffix(replace(var.oidc_issuer_url, "https://", ""), "/")

  # The chart names the ServiceAccount after the release: <release>-java-service.
  service_accounts = { for name, w in var.workloads : name => "${name}-java-service" }

  # PostgreSQL user of each service with database access.
  db_users = { for name, w in var.workloads : name => replace(name, "-", "_") if w.rds }

  trust_policies = { for name, w in var.workloads : name => var.identity_mode == "irsa" ? jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = "arn:aws:iam::${local.account_id}:oidc-provider/${local.oidc_host}" }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = { StringEquals = {
        "${local.oidc_host}:sub" = "system:serviceaccount:${w.namespace}:${local.service_accounts[name]}"
        "${local.oidc_host}:aud" = "sts.amazonaws.com"
      } }
    }]
    }) : jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
    }]
  }) }

  # arn:aws:kafka:<region>:<account>:cluster/<name>/<uuid> -> .../topic/<name>/<uuid>/<topic>
  topic_arn = "${replace(aws_msk_cluster.this.arn, ":cluster/", ":topic/")}/${var.topic}"
  group_arn = { for name, w in var.workloads : name => "${replace(aws_msk_cluster.this.arn, ":cluster/", ":group/")}/${name}" }

  statements = { for name, w in var.workloads : name => concat(
    w.msk == "none" ? [] : [{
      Sid      = "KafkaConnect"
      Effect   = "Allow"
      Action   = concat(["kafka-cluster:Connect"], w.msk == "produce" ? ["kafka-cluster:WriteDataIdempotently"] : [])
      Resource = [aws_msk_cluster.this.arn]
    }],
    w.msk == "none" ? [] : [{
      Sid    = "KafkaTopic"
      Effect = "Allow"
      Action = concat(["kafka-cluster:DescribeTopic"],
      [w.msk == "produce" ? "kafka-cluster:WriteData" : "kafka-cluster:ReadData"])
      Resource = [local.topic_arn]
    }],
    w.msk != "consume" ? [] : [{
      Sid      = "KafkaConsumerGroup"
      Effect   = "Allow"
      Action   = ["kafka-cluster:DescribeGroup", "kafka-cluster:AlterGroup"]
      Resource = [local.group_arn[name]]
    }],
    !w.rds ? [] : [{
      Sid      = "RdsIamConnect"
      Effect   = "Allow"
      Action   = ["rds-db:connect"]
      Resource = ["arn:aws:rds-db:${var.region}:${local.account_id}:dbuser:${aws_db_instance.this.resource_id}/${local.db_users[name]}"]
    }],
  ) }
}

resource "aws_iam_role" "workload" {
  for_each = var.workloads

  name               = "${var.name}-${each.key}"
  assume_role_policy = local.trust_policies[each.key]
}

resource "aws_iam_role_policy" "workload" {
  for_each = { for name, w in var.workloads : name => w if w.rds || w.msk != "none" }

  name = "data-access"
  role = aws_iam_role.workload[each.key].id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = local.statements[each.key]
  })
}

# IRSA: the account must trust the cluster's OIDC issuer.
resource "aws_iam_openid_connect_provider" "eks" {
  count = local.is_aws && var.identity_mode == "irsa" ? 1 : 0

  url            = var.oidc_issuer_url
  client_id_list = ["sts.amazonaws.com"]
}

# Pod Identity: binds the role to the ServiceAccount (needs the eks-pod-identity-agent add-on).
resource "aws_eks_pod_identity_association" "workload" {
  for_each = local.is_aws && var.identity_mode == "pod-identity" ? var.workloads : {}

  cluster_name    = var.eks_cluster_name
  namespace       = each.value.namespace
  service_account = local.service_accounts[each.key]
  role_arn        = aws_iam_role.workload[each.key].arn
}

# PostgreSQL user per service, allowed to log in with an IAM token. AWS only.
# Needs psql, the AWS CLI and network access to the database (run it inside the VPC).
resource "terraform_data" "db_iam_user" {
  for_each = local.is_aws ? local.db_users : {}

  triggers_replace = [aws_db_instance.this.resource_id, each.value]

  provisioner "local-exec" {
    command = <<-SH
      set -eu
      PGPASSWORD=$(aws secretsmanager get-secret-value --region '${var.region}' \
        --secret-id '${aws_db_instance.this.master_user_secret[0].secret_arn}' \
        --query SecretString --output text | jq -r .password)
      export PGPASSWORD
      psql "host=${aws_db_instance.this.address} dbname=${var.database_name} user=${aws_db_instance.this.username} sslmode=require" \
        -v ON_ERROR_STOP=1 <<'SQL'
      DO $$ BEGIN CREATE USER ${each.value}; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
      GRANT rds_iam TO ${each.value};
      GRANT USAGE, CREATE ON SCHEMA public TO ${each.value};
      SQL
    SH
  }
}

# ----------------------------------------------------------------------------
# Local IAM. Floci enforces IAM (compose.yaml), but cannot exchange the tokens of
# minikube ServiceAccounts: each service gets an IAM user with EXACTLY the policy
# of its EKS role, and logs in to RDS with IAM tokens, as on EKS.
# MSK has no IAM auth in Floci: those statements are checked by scripts/test-iam.sh.
# ----------------------------------------------------------------------------

resource "aws_iam_user" "local" {
  for_each = local.is_emulator ? var.workloads : {}
  name     = "${var.name}-${each.key}"
}

resource "aws_iam_access_key" "local" {
  for_each = aws_iam_user.local
  user     = each.value.name
}

resource "aws_iam_user_policy" "local" {
  for_each = local.is_emulator ? { for name, w in var.workloads : name => w if w.rds || w.msk != "none" } : {}

  name = "data-access"
  user = aws_iam_user.local[each.key].name
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = local.statements[each.key]
  })
}

# If the database container is recreated:
#   terraform apply -replace='terraform_data.floci_db_iam_user["orders-service"]'
resource "terraform_data" "floci_db_iam_user" {
  for_each = local.is_emulator ? local.db_users : {}

  triggers_replace = [aws_db_instance.this.resource_id, each.value]

  provisioner "local-exec" {
    command = <<-SH
      set -eu
      pg=$(docker ps -q --filter 'name=floci-aws-rds-${aws_db_instance.this.resource_id}')
      docker exec -i "$pg" psql -U '${aws_db_instance.this.username}' -d '${var.database_name}' -v ON_ERROR_STOP=1 <<'SQL'
      DO $$ BEGIN CREATE ROLE ${each.value} LOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
      GRANT rds_iam TO ${each.value};
      GRANT USAGE, CREATE ON SCHEMA public TO ${each.value};
      SQL
    SH
  }
}

# ----------------------------------------------------------------------------
# Consumer lag monitor (platform): reads offsets from the broker, no data access.
# ----------------------------------------------------------------------------

locals {
  lag_monitor = { namespace = "observability", service_account = "kafka-lag-collector" }
}

resource "aws_iam_role" "lag_monitor" {
  name = "${var.name}-kafka-lag-collector"
  assume_role_policy = var.identity_mode == "irsa" ? jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = "arn:aws:iam::${local.account_id}:oidc-provider/${local.oidc_host}" }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = { StringEquals = {
        "${local.oidc_host}:sub" = "system:serviceaccount:${local.lag_monitor.namespace}:${local.lag_monitor.service_account}"
        "${local.oidc_host}:aud" = "sts.amazonaws.com"
      } }
    }]
    }) : jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })
}

resource "aws_iam_role_policy" "lag_monitor" {
  name = "kafka-offsets-read"
  role = aws_iam_role.lag_monitor.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["kafka-cluster:Connect", "kafka-cluster:DescribeTopic", "kafka-cluster:DescribeGroup"]
      Resource = [
        aws_msk_cluster.this.arn,
        "${replace(aws_msk_cluster.this.arn, ":cluster/", ":topic/")}/*",
        "${replace(aws_msk_cluster.this.arn, ":cluster/", ":group/")}/*",
      ]
    }]
  })
}

resource "aws_eks_pod_identity_association" "lag_monitor" {
  count = local.is_aws && var.identity_mode == "pod-identity" ? 1 : 0

  cluster_name    = var.eks_cluster_name
  namespace       = local.lag_monitor.namespace
  service_account = local.lag_monitor.service_account
  role_arn        = aws_iam_role.lag_monitor.arn
}

# ----------------------------------------------------------------------------
# Outputs: exactly what the chart consumes.
#   floci -> Kubernetes Secrets (create-k8s-secrets.sh)
#   aws   -> helm_values: no secret in them
# ----------------------------------------------------------------------------

locals {
  bootstrap_local = local.is_emulator ? one([
    for b in split(",", aws_msk_cluster.this.bootstrap_brokers) : b if startswith(b, "${var.data_plane_host}:")
  ]) : null
}

output "msk_bootstrap_servers" {
  value = local.is_emulator ? local.bootstrap_local : aws_msk_cluster.this.bootstrap_brokers_sasl_iam
}

output "rds_jdbc_url" {
  value = (local.is_emulator
    ? "jdbc:postgresql://${var.data_plane_host}:${aws_db_instance.this.port}/${var.database_name}"
  : "jdbc:aws-wrapper:postgresql://${aws_db_instance.this.address}:${aws_db_instance.this.port}/${var.database_name}?wrapperPlugins=iam&sslmode=require")
}

output "rds_username" {
  value = local.is_emulator ? aws_db_instance.this.username : null
}

output "rds_password" {
  value     = local.is_emulator ? random_password.db[0].result : null
  sensitive = true
}

output "workload_role_arns" {
  value = { for name, r in aws_iam_role.workload : name => r.arn }
}

output "helm_values" {
  description = "AWS: values for the java-service chart, per service."
  value = local.is_emulator ? null : { for name, w in var.workloads : name => {
    aws = {
      region = var.region
      identity = {
        mode    = var.identity_mode
        roleArn = var.identity_mode == "irsa" ? aws_iam_role.workload[name].arn : ""
      }
      rds = {
        enabled  = w.rds
        url      = w.rds ? "jdbc:aws-wrapper:postgresql://${aws_db_instance.this.address}:${aws_db_instance.this.port}/${var.database_name}?wrapperPlugins=iam&sslmode=require" : ""
        username = w.rds ? local.db_users[name] : ""
      }
      msk = {
        enabled          = w.msk != "none"
        bootstrapServers = aws_msk_cluster.this.bootstrap_brokers_sasl_iam
        topic            = var.topic
        consumerGroup    = name
      }
    }
  } }
}

output "rds_iam_jdbc_url" {
  description = "Floci: IAM-authentication JDBC URL (no password)."
  value = local.is_emulator ? join("", [
    "jdbc:aws-wrapper:postgresql://${var.data_plane_host}:${aws_db_instance.this.port}/${var.database_name}",
    "?wrapperPlugins=iam&iamHost=${var.data_plane_host}&iamDefaultPort=${aws_db_instance.this.port}",
    "&iamRegion=${var.region}&sslmode=require",
  ]) : null
}

output "rds_iam_usernames" {
  value = local.db_users
}

output "local_access_keys" {
  description = "Floci only: access key of each service's IAM user."
  value       = { for name, k in aws_iam_access_key.local : name => { id = k.id, secret = k.secret } }
  sensitive   = true
}

output "lag_monitor_role_arn" {
  value = aws_iam_role.lag_monitor.arn
}
