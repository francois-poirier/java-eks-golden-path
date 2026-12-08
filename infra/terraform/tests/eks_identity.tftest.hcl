# terraform -chdir=infra/terraform test
# Plans target=aws with a mocked provider: no AWS account and no emulator needed,
# so CI runs it. It checks the configuration, not AWS's behaviour.

mock_provider "aws" {
  override_during = plan

  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_resource "aws_msk_cluster" {
    defaults = {
      arn                        = "arn:aws:kafka:eu-west-1:123456789012:cluster/golden-path/uuid"
      bootstrap_brokers_sasl_iam = "b-1.x.kafka.eu-west-1.amazonaws.com:9098"
    }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      resource_id = "db-ABC"
      address     = "golden-path.x.eu-west-1.rds.amazonaws.com"
      port        = 5432
      master_user_secret = [{
        secret_arn = "arn:aws:secretsmanager:eu-west-1:123456789012:secret:rds"
      }]
    }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/golden-path-x" }
  }
}

variables {
  target                     = "aws"
  vpc_id                     = "vpc-1"
  private_subnet_ids         = ["subnet-1", "subnet-2", "subnet-3"]
  eks_cluster_name           = "demo"
  eks_node_security_group_id = "sg-1"
}

run "pod_identity_by_default" {
  command = plan

  assert {
    condition     = aws_eks_pod_identity_association.workload["orders-service"].service_account == "orders-service-java-service"
    error_message = "The association must target the chart's ServiceAccount."
  }
  assert {
    condition     = jsondecode(aws_iam_role.workload["orders-service"].assume_role_policy).Statement[0].Principal.Service == "pods.eks.amazonaws.com"
    error_message = "Pod Identity trust policy expected."
  }
  assert {
    condition     = length(aws_iam_openid_connect_provider.eks) == 0
    error_message = "No OIDC provider with Pod Identity."
  }
}

run "irsa_trusts_one_service_account" {
  command = plan

  variables {
    identity_mode   = "irsa"
    oidc_issuer_url = "https://oidc.eks.eu-west-1.amazonaws.com/id/ABC"
  }

  assert {
    condition     = jsondecode(aws_iam_role.workload["shipping-service"].assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.eu-west-1.amazonaws.com/id/ABC:sub"] == "system:serviceaccount:shipping:shipping-service-java-service"
    error_message = "IRSA must trust exactly this ServiceAccount."
  }
  assert {
    condition     = length(aws_eks_pod_identity_association.workload) == 0
    error_message = "No Pod Identity association with IRSA."
  }
}

run "least_privilege_and_no_static_credentials" {
  command = plan

  assert {
    condition = !anytrue([
      for s in jsondecode(aws_iam_role_policy.workload["shipping-service"].policy).Statement :
      contains(s.Action, "rds-db:connect") || contains(s.Action, "kafka-cluster:WriteData")
    ])
    error_message = "The consumer gets no database access and cannot produce."
  }
  assert {
    condition = !anytrue([
      for s in jsondecode(aws_iam_role_policy.workload["orders-service"].policy).Statement :
      contains(s.Action, "kafka-cluster:ReadData") || contains(s.Resource, "*")
    ])
    error_message = "The producer cannot consume, and no wildcard resource."
  }
  assert {
    condition     = aws_db_instance.this.manage_master_user_password && aws_db_instance.this.iam_database_authentication_enabled && aws_db_instance.this.storage_encrypted && !aws_db_instance.this.publicly_accessible
    error_message = "RDS: managed master secret, IAM auth, encrypted, private."
  }
  assert {
    condition     = length(random_password.db) == 0 && output.rds_password == null
    error_message = "No password generated or output on AWS."
  }
  assert {
    condition     = !aws_msk_cluster.this.client_authentication[0].unauthenticated && aws_msk_cluster.this.client_authentication[0].sasl[0].iam
    error_message = "MSK: IAM authentication only."
  }
}

run "aws_requires_the_cluster_inputs" {
  command = plan

  variables {
    vpc_id = null
  }

  expect_failures = [aws_security_group.data]
}

run "lag_monitor_reads_offsets_only_and_no_local_users" {
  command = plan

  assert {
    condition = toset(jsondecode(aws_iam_role_policy.lag_monitor.policy).Statement[0].Action) == toset([
      "kafka-cluster:Connect", "kafka-cluster:DescribeTopic", "kafka-cluster:DescribeGroup",
    ])
    error_message = "The lag monitor must not read or write messages."
  }
  assert {
    condition     = length(aws_iam_user.local) == 0 && length(aws_iam_access_key.local) == 0
    error_message = "No IAM user or access key on AWS."
  }
}
