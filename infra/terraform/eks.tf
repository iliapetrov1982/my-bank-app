module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.0"

  cluster_name    = "${var.name_prefix}-eks"
  cluster_version = var.cluster_version

  # Public API endpoint so kubectl/helm work from the user's laptop.
  cluster_endpoint_public_access = true

  # Grant the IAM principal running terraform cluster-admin (via EKS access entry),
  # so `aws eks update-kubeconfig` + kubectl work immediately after apply.
  enable_cluster_creator_admin_permissions = true

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.public_subnets

  # Core add-ons managed by EKS. EBS CSI driver is added in Phase 4 (for the postgres PVC).
  cluster_addons = {
    coredns    = {}
    kube-proxy = {}
    vpc-cni    = {}
  }

  eks_managed_node_groups = {
    default = {
      instance_types = [var.node_instance_type]

      min_size     = var.node_min_size
      max_size     = var.node_max_size
      desired_size = var.node_desired_size

      # Nodes in public subnets need a public IP to reach ECR / the internet (no NAT).
      subnet_ids = module.vpc.public_subnets
    }
  }
}