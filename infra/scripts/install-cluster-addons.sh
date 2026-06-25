#!/usr/bin/env bash
# Post-`terraform apply` bootstrap: point kubectl at the cluster, install the default
# gp3 StorageClass, and install the AWS Load Balancer Controller (for ALB Ingress)
# bound to the IRSA role Terraform created.
#
# Run after `terraform apply` succeeds. Reads values from terraform outputs.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TF_DIR="${SCRIPT_DIR}/../terraform"

REGION="$(terraform -chdir="$TF_DIR" output -raw region)"
CLUSTER="$(terraform -chdir="$TF_DIR" output -raw cluster_name)"
VPC_ID="$(terraform -chdir="$TF_DIR" output -raw vpc_id)"
LB_ROLE="$(terraform -chdir="$TF_DIR" output -raw lb_controller_role_arn)"

echo ">> Updating kubeconfig for ${CLUSTER}"
aws eks update-kubeconfig --region "$REGION" --name "$CLUSTER"

echo ">> Applying default gp3 StorageClass"
kubectl apply -f "${SCRIPT_DIR}/../k8s/storageclass-gp3.yaml"

echo ">> Installing AWS Load Balancer Controller"
helm repo add eks https://aws.github.io/eks-charts >/dev/null 2>&1 || true
helm repo update eks
helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller \
  --namespace kube-system \
  --set clusterName="$CLUSTER" \
  --set region="$REGION" \
  --set vpcId="$VPC_ID" \
  --set serviceAccount.create=true \
  --set serviceAccount.name=aws-load-balancer-controller \
  --set "serviceAccount.annotations.eks\.amazonaws\.com/role-arn=${LB_ROLE}"

echo ">> Done. Verify:  kubectl -n kube-system get deploy aws-load-balancer-controller"