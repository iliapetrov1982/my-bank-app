# Cluster add-ons that need IAM (IRSA): EBS CSI driver (for PVCs) and the
# AWS Load Balancer Controller (for ALB Ingress). The controller itself is
# installed via Helm by infra/scripts/install-cluster-addons.sh using the role below.

# ----- EBS CSI driver: IRSA role + the managed EKS add-on -----

module "ebs_csi_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name             = "${var.name_prefix}-ebs-csi"
  attach_ebs_csi_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:ebs-csi-controller-sa"]
    }
  }
}

# Defined as a standalone add-on (not inside the eks module's cluster_addons) to avoid
# a dependency cycle: the add-on needs the IRSA role, which needs the cluster's OIDC provider.
resource "aws_eks_addon" "ebs_csi" {
  cluster_name             = module.eks.cluster_name
  addon_name               = "aws-ebs-csi-driver"
  service_account_role_arn = module.ebs_csi_irsa.iam_role_arn
}

# ----- AWS Load Balancer Controller: IRSA role (Helm install consumes the ARN) -----

module "lb_controller_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name                              = "${var.name_prefix}-lb-controller"
  attach_load_balancer_controller_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-load-balancer-controller"]
    }
  }
}