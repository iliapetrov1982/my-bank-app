output "region" {
  description = "AWS region."
  value       = var.region
}

output "cluster_name" {
  description = "EKS cluster name."
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "EKS API server endpoint."
  value       = module.eks.cluster_endpoint
}

output "configure_kubectl" {
  description = "Run this to point kubectl at the new cluster."
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

output "ecr_registry" {
  description = "ECR registry host (docker login target)."
  value       = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.region}.amazonaws.com"
}

output "ecr_repository_urls" {
  description = "Map of module name -> ECR repository URL to push images to."
  value       = { for name, repo in aws_ecr_repository.app : name => repo.repository_url }
}

output "vpc_id" {
  description = "VPC id (needed by the AWS Load Balancer Controller Helm install)."
  value       = module.vpc.vpc_id
}

output "lb_controller_role_arn" {
  description = "IAM role ARN for the aws-load-balancer-controller ServiceAccount (used by install-cluster-addons.sh)."
  value       = module.lb_controller_irsa.iam_role_arn
}

output "ebs_csi_role_arn" {
  description = "IAM role ARN for the EBS CSI driver ServiceAccount."
  value       = module.ebs_csi_irsa.iam_role_arn
}

output "msk_bootstrap_brokers_sasl_iam" {
  description = "MSK IAM bootstrap servers — pass to helm as global.kafka.bootstrapServers. Empty unless enable_msk=true."
  value       = var.enable_msk ? aws_msk_cluster.this[0].bootstrap_brokers_sasl_iam : ""
}

output "msk_irsa_role_arn" {
  description = "IAM role ARN for the MSK ServiceAccount — pass to helm as global.kafka.roleArn. Empty unless enable_msk=true."
  value       = var.enable_msk ? aws_iam_role.msk_irsa[0].arn : ""
}

data "aws_caller_identity" "current" {}