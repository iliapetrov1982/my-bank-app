variable "region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "eu-central-1"
}

variable "name_prefix" {
  description = "Prefix for all resource names (cluster, ECR repos, tags)."
  type        = string
  default     = "my-bank"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of Availability Zones to spread subnets across."
  type        = number
  default     = 3
}

variable "cluster_version" {
  description = "EKS Kubernetes control plane version. Bump if AWS deprecates this one."
  type        = string
  default     = "1.32"
}

variable "node_instance_type" {
  description = "EC2 instance type for the EKS managed node group. t3.xlarge = 4 vCPU / 16 GB, fits the ~8-10 GB stack."
  type        = string
  default     = "t3.xlarge"
}

variable "node_desired_size" {
  description = "Desired number of worker nodes."
  type        = number
  default     = 1
}

variable "node_min_size" {
  description = "Minimum number of worker nodes."
  type        = number
  default     = 1
}

variable "node_max_size" {
  description = "Maximum number of worker nodes."
  type        = number
  default     = 2
}

variable "ecr_repositories" {
  description = "Application modules that get a container image / ECR repository (infra images come from public registries)."
  type        = list(string)
  default     = ["accounts", "cash", "transfer", "notifications", "gateway", "front-ui"]
}

# ----- Amazon MSK (Phase 3) -----

variable "enable_msk" {
  description = "Provision Amazon MSK + the IRSA role. Leave false to run with in-cluster Kafka only (no MSK cost)."
  type        = bool
  default     = false
}

variable "msk_kafka_version" {
  description = "MSK Kafka version. Verify availability with: aws kafka list-kafka-versions."
  type        = string
  default     = "3.6.0"
}

variable "msk_instance_type" {
  description = "MSK broker instance type."
  type        = string
  default     = "kafka.t3.small"
}

variable "msk_broker_count" {
  description = "Number of MSK broker nodes (must be a multiple of the number of AZs / client subnets)."
  type        = number
  default     = 2
}

variable "msk_ebs_size" {
  description = "EBS volume size per MSK broker, in GiB."
  type        = number
  default     = 10
}

variable "k8s_namespace" {
  description = "Kubernetes namespace the app pods run in (for the IRSA trust policy)."
  type        = string
  default     = "default"
}

variable "msk_service_account" {
  description = "Name of the Kubernetes ServiceAccount bound to the MSK IAM role (matches global.kafka.serviceAccount in Helm)."
  type        = string
  default     = "my-bank-msk"
}