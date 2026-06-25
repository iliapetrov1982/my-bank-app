# Amazon MSK (Provisioned) + IRSA role for Kafka IAM auth.
# All resources are gated on var.enable_msk so the default `apply` (in-cluster Kafka)
# provisions nothing here and incurs no MSK cost.

# ----- Broker security group: allow Kafka IAM (SASL_SSL, port 9098) from EKS nodes -----

resource "aws_security_group" "msk" {
  count       = var.enable_msk ? 1 : 0
  name        = "${var.name_prefix}-msk"
  description = "MSK brokers - allow Kafka IAM access from EKS worker nodes"
  vpc_id      = module.vpc.vpc_id
}

resource "aws_security_group_rule" "msk_from_nodes" {
  count                    = var.enable_msk ? 1 : 0
  type                     = "ingress"
  from_port                = 9098
  to_port                  = 9098
  protocol                 = "tcp"
  security_group_id        = aws_security_group.msk[0].id
  source_security_group_id = module.eks.node_security_group_id
  description              = "Kafka IAM (SASL_SSL) from EKS worker nodes"
}

# ----- MSK cluster: brokers in private (NAT-less) subnets, IAM auth, TLS in transit -----

resource "aws_msk_cluster" "this" {
  count = var.enable_msk ? 1 : 0

  cluster_name           = "${var.name_prefix}-msk"
  kafka_version          = var.msk_kafka_version
  number_of_broker_nodes = var.msk_broker_count

  broker_node_group_info {
    instance_type   = var.msk_instance_type
    client_subnets  = slice(module.vpc.private_subnets, 0, var.msk_broker_count)
    security_groups = [aws_security_group.msk[0].id]

    storage_info {
      ebs_storage_info {
        volume_size = var.msk_ebs_size
      }
    }
  }

  client_authentication {
    sasl {
      iam = true
    }
  }

  encryption_info {
    encryption_in_transit {
      client_broker = "TLS"
      in_cluster    = true
    }
  }
}

# ----- IRSA: IAM role assumable by the my-bank-msk ServiceAccount via the EKS OIDC provider -----

data "aws_iam_policy_document" "msk_assume" {
  count = var.enable_msk ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [module.eks.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${module.eks.oidc_provider}:sub"
      values   = ["system:serviceaccount:${var.k8s_namespace}:${var.msk_service_account}"]
    }

    condition {
      test     = "StringEquals"
      variable = "${module.eks.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "msk_irsa" {
  count              = var.enable_msk ? 1 : 0
  name               = "${var.name_prefix}-msk-irsa"
  assume_role_policy = data.aws_iam_policy_document.msk_assume[0].json
}

data "aws_iam_policy_document" "msk_access" {
  count = var.enable_msk ? 1 : 0

  statement {
    sid       = "Connect"
    actions   = ["kafka-cluster:Connect", "kafka-cluster:DescribeCluster"]
    resources = [aws_msk_cluster.this[0].arn]
  }

  statement {
    sid = "Topics"
    actions = [
      "kafka-cluster:CreateTopic",
      "kafka-cluster:DescribeTopic",
      "kafka-cluster:WriteData",
      "kafka-cluster:ReadData",
    ]
    resources = ["arn:aws:kafka:${var.region}:${data.aws_caller_identity.current.account_id}:topic/${var.name_prefix}-msk/*"]
  }

  statement {
    sid       = "Groups"
    actions   = ["kafka-cluster:AlterGroup", "kafka-cluster:DescribeGroup"]
    resources = ["arn:aws:kafka:${var.region}:${data.aws_caller_identity.current.account_id}:group/${var.name_prefix}-msk/*"]
  }
}

resource "aws_iam_role_policy" "msk_access" {
  count  = var.enable_msk ? 1 : 0
  name   = "msk-access"
  role   = aws_iam_role.msk_irsa[0].id
  policy = data.aws_iam_policy_document.msk_access[0].json
}