# AWS EKS Deployment Guide (Terraform)

End-to-end guide for deploying the **my-bank** stack to **Amazon EKS**, fully provisioned by
**Terraform**, plus complete teardown and cost cleanup. Designed for an ephemeral
**"spin up → verify → tear down"** workflow.

> ⚠️ **Cost warning.** This brings up a real EKS cluster, an EC2 node and an ALB. It bills by the
> hour from `terraform apply` until `terraform destroy`. Always run the [Teardown](#teardown--full-cleanup)
> at the end. A rough rate is **~$0.8/hour** (see [Cost](#cost)).

---

## Table of contents

1. [What gets provisioned](#what-gets-provisioned)
2. [Cost](#cost)
3. [Prerequisites](#prerequisites)
4. [Configuration](#configuration)
5. [Deployment](#deployment)
6. [Verifying the deployment](#verifying-the-deployment)
7. [Accessing observability (port-forward)](#accessing-observability-port-forward)
8. [Switching Kafka to Amazon MSK (optional)](#switching-kafka-to-amazon-msk-optional)
9. [How the AWS-specific config works](#how-the-aws-specific-config-works)
10. [Troubleshooting](#troubleshooting)
11. [Teardown & full cleanup](#teardown--full-cleanup)

---

## What gets provisioned

Terraform (`infra/terraform/`) creates ~73 resources:

| Layer | Resources |
|-------|-----------|
| **Network** (`vpc.tf`) | VPC `10.0.0.0/16`, 3 public + 3 private subnets, Internet Gateway. **No NAT Gateway** (cost guardrail). Public subnets have `map_public_ip_on_launch = true` so nodes can reach ECR/the internet. Subnets tagged for ALB auto-discovery (`kubernetes.io/role/elb`, `internal-elb`). |
| **Cluster** (`eks.tf`) | EKS cluster (managed control plane), one managed node group (`t3.xlarge`, in public subnets), core add-ons (coredns, kube-proxy, vpc-cni). `enable_cluster_creator_admin_permissions = true` so the Terraform IAM user gets cluster-admin. |
| **Registry** (`ecr.tf`) | 6 private ECR repositories `my-bank-<module>` (`force_delete = true`). |
| **IRSA** (`addons.tf`) | IAM roles for the **EBS CSI driver** (+ the managed `aws-ebs-csi-driver` add-on) and the **AWS Load Balancer Controller**. |
| **Kafka (optional)** (`msk.tf`) | Amazon MSK Provisioned (`kafka.t3.small` ×2) + an IRSA role for Kafka IAM auth. **Gated on `enable_msk` (default `false`)** — a plain `apply` provisions no MSK and incurs no MSK cost. |

Application traffic enters through an internet-facing **ALB Ingress** created by the AWS Load
Balancer Controller: `/` → `front-ui`, `/auth` → `keycloak`.

```
Browser
  └── ALB (internet-facing, HTTP :80)
        ├── /      → front-ui :8081
        └── /auth  → keycloak :8080
front-ui → gateway → accounts / cash / transfer → Postgres / Kafka → notifications
(observability: zipkin, prometheus, grafana, ELK — in-cluster, reached via kubectl port-forward)
```

---

## Cost

| Resource | Approx. rate (eu-central-1) |
|----------|------------------------------|
| EKS control plane | **$0.10/hr** on standard support, **$0.60/hr** on *extended* support |
| `t3.xlarge` node | ~$0.16/hr |
| Application Load Balancer | ~$0.025/hr + LCU |
| EBS gp3 volumes (Postgres + Kafka PVCs, ~2 GiB) | negligible per hour |
| **Total** | **≈ $0.3–0.8/hr** depending on the EKS support tier |

> 💡 **EKS support tier matters.** Kubernetes versions move to **extended support** ~14 months
> after release, which costs **6×** the standard rate ($0.60 vs $0.10/hr). Check
> `aws eks describe-cluster-versions` and prefer a version still in **standard support** (set
> `cluster_version` in `terraform.tfvars`).

**Cost guardrails used by this setup:** no NAT Gateway, MSK off by default, and an **AWS Budgets**
alert (see prerequisites). Still — the only thing that actually stops the bill is
`terraform destroy`.

---

## Prerequisites

### 1. AWS account

A working AWS account with a valid payment method. Note your **account ID** and **region**
(default here: `eu-central-1`).

### 2. IAM user for Terraform

Terraform authenticates with a dedicated IAM user (do **not** use the root account, and enable
**MFA on root**).

1. IAM → **Users → Create user**, name e.g. `bank-app-aws-terraform`.
2. **Do not** enable "Provide user access to the AWS Management Console" — this is a programmatic
   (CLI/Terraform) user; it needs no console password.
3. Permissions → **Attach policies directly** → `AdministratorAccess` (acceptable for a learning
   project; the user is short-lived).
4. Open the user → **Security credentials → Create access key** → use case **Command Line
   Interface (CLI)** → save the **Access Key ID** and **Secret access key** securely (shown once).

> 🔒 The access key is the only credential this user has. Keep it only in `~/.aws/credentials`,
> never commit it, and delete the key (or the user) after the project. MFA does not apply to a
> static access key, so it is *not* added to this user — the important MFA is on **root**.

### 3. Local tools

| Tool | Used for | Verify |
|------|----------|--------|
| **AWS CLI v2** | auth, ECR login, EKS kubeconfig | `aws --version` |
| **Terraform** ≥ 1.5 | provisioning | `terraform -version` |
| **kubectl** | cluster operations | `kubectl version --client` |
| **Helm** 3+ (4 works) | app deployment | `helm version` |
| **Docker** | building/pushing images | `docker --version` |

Configure the CLI and confirm the identity:

```bash
aws configure          # Access Key ID, Secret, region=eu-central-1, output=json
aws sts get-caller-identity   # must return your account id and the terraform user ARN
```

### 4. Region

Default `eu-central-1` (set in `variables.tf` and `aws configure`). To change it, set `region` in
`terraform.tfvars` **and** `aws configure set region <region>`.

### 5. Service quota (vCPU)

New accounts often cap **Running On-Demand Standard vCPUs** at 5. A `t3.xlarge` node needs 4; MSK
brokers use a separate quota. Check and, if needed, request an increase early (can take a day):

```bash
aws service-quotas get-service-quota \
  --service-code ec2 --quota-code L-1216C47A --region eu-central-1 \
  --query 'Quota.Value'
```

### 6. AWS Budgets alert (recommended)

A monthly cost budget with an email alert is a cheap safety net. Example (USD):

```bash
aws budgets create-budget --account-id <ACCOUNT_ID> \
  --budget '{"BudgetName":"monthly-cost","BudgetLimit":{"Amount":"15","Unit":"USD"},"TimeUnit":"MONTHLY","BudgetType":"COST"}' \
  --notifications-with-subscribers '[{"Notification":{"NotificationType":"ACTUAL","ComparisonOperator":"GREATER_THAN","Threshold":80,"ThresholdType":"PERCENTAGE"},"Subscribers":[{"SubscriptionType":"EMAIL","Address":"you@example.com"}]}]'
```

---

## Configuration

### Terraform variables (`variables.tf`, override in `terraform.tfvars`)

| Variable | Default | Notes |
|----------|---------|-------|
| `region` | `eu-central-1` | Deployment region. |
| `cluster_version` | `1.32` | EKS K8s version. **Bump to a standard-support version** to avoid the 6× control-plane price. |
| `node_instance_type` | `t3.xlarge` | 4 vCPU / 16 GB — fits the ~8–10 GB stack on one node. |
| `node_desired_size` / `min` / `max` | 1 / 1 / 2 | One node is enough; max 2 for headroom. |
| `enable_msk` | `false` | `true` provisions Amazon MSK + the IRSA role. Leave `false` for in-cluster Kafka. |
| `msk_kafka_version` | `3.6.0` | Verify with `aws kafka list-kafka-versions` before enabling MSK. |
| `k8s_namespace` | `default` | Namespace the app runs in (used by the MSK IRSA trust policy). |

Copy `terraform.tfvars.example` to `terraform.tfvars` to customize.

### Helm AWS overlay (`helm/my-bank/values-aws.yaml`)

Turns on the ALB Ingress and holds the public base URL placeholder. Passed on top of the base
`values.yaml`:

```yaml
global:
  ingress:
    enabled: true
  publicBaseUrl: "http://REPLACE_WITH_ALB_DNS"   # filled in after the ALB DNS is known
```

Per-service image repositories/tags come from `infra/helm/images-aws.generated.yaml`, which is
produced by `build-push.sh` (git-ignored).

---

## Deployment

All commands run from the repository root unless noted. End-to-end this takes ~30–40 minutes
(most of it the EKS control plane in step 1).

### Step 0 — pre-flight

```bash
git branch --show-current                     # the working branch
aws sts get-caller-identity --query '[Account,Arn]' --output text
aws configure get region                      # eu-central-1
aws eks describe-cluster-versions --query 'clusterVersions[].clusterVersion' --output text
```
Confirm: correct account/region, and that `cluster_version` is in the returned list.

### Step 1 — provision infrastructure (Terraform)

```bash
cd infra/terraform
terraform init
terraform plan -out=tfplan        # review: ~73 to add, 0 to change/destroy; no MSK unless enable_msk=true
terraform apply tfplan            # ~15–20 min (the EKS control plane is the slow part)
```

The EKS control plane shows `Still creating... [10m elapsed]` — this is normal. When done you get
the **Outputs** (`cluster_name`, `ecr_registry`, `vpc_id`, role ARNs, …).

> `terraform apply tfplan` applies the exact reviewed plan without re-prompting. A deprecation
> warning about `resolve_conflicts` from the EKS module is harmless (a warning, not an error).

### Step 2 — cluster add-ons

```bash
cd ../..                                       # back to repo root
bash infra/scripts/install-cluster-addons.sh
```

This reads the Terraform outputs and: points `kubectl` at the cluster (`aws eks
update-kubeconfig` — **this switches your current kubectl context to EKS**), installs the default
**gp3 StorageClass**, and installs the **AWS Load Balancer Controller** (bound to its IRSA role).

Verify:

```bash
kubectl get nodes                                              # 1 node, STATUS Ready
kubectl -n kube-system get deploy aws-load-balancer-controller # READY 2/2
kubectl get storageclass                                       # gp3 (default)
```

### Step 3 — build & push images to ECR

```bash
AWS_REGION=eu-central-1 bash infra/scripts/build-push.sh
```

Builds the 6 jars, logs in to ECR, builds each image **`--platform linux/amd64`** (the nodes are
x86; a dev Mac is arm64 — wrong arch ⇒ `CrashLoopBackOff`), pushes to `my-bank-<module>`, and
writes `infra/helm/images-aws.generated.yaml`. This is the slowest manual step (amd64 emulation on
Apple Silicon).

### Step 4 — deploy the stack (Helm)

```bash
helm install my-bank ./helm/my-bank \
  -f helm/my-bank/values-aws.yaml \
  -f infra/helm/images-aws.generated.yaml
```

The ALB controller sees the new Ingress and provisions an ALB (~2–3 min). Watch the rollout:

```bash
kubectl get pods                 # all 15 pods → 1/1 Running (ELK is the slowest)
kubectl get ingress my-bank      # ADDRESS fills in with the ALB DNS name
```

### Step 5 — wire the public URL and re-apply

The `publicBaseUrl` placeholder must become the real ALB DNS so Keycloak redirects, the realm
redirect URIs and the front-ui authorization endpoint all point at the ALB:

```bash
ALB=$(kubectl get ingress my-bank -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
echo "$ALB"

helm upgrade my-bank ./helm/my-bank \
  -f helm/my-bank/values-aws.yaml \
  -f infra/helm/images-aws.generated.yaml \
  --set-string global.publicBaseUrl=http://$ALB
```

> ⚠️ **ConfigMap changes do not restart pods.** If `front-ui` / `keycloak` were already running,
> restart them so they pick up the new URL:
> ```bash
> kubectl rollout restart deployment front-ui keycloak gateway accounts cash transfer
> ```

### Step 6 — done

Open `http://<ALB_DNS>/` in a browser (a fresh/incognito window). See [Verifying](#verifying-the-deployment).

---

## Verifying the deployment

1. **Login:** open `http://<ALB_DNS>/` → you are redirected to the Keycloak login page (with CSS).
   Sign in as **`ivan` / `password`** (or `petrov` / `password`).
2. **Dashboard:** after login you land on the front-ui dashboard with accounts.
   > First request to a cold service may return a one-off **503** ("Сервис временно
   > недоступен"); retry — see [Troubleshooting](#troubleshooting).
3. **Deposit:** make a deposit. This exercises the full chain
   `front-ui → gateway → accounts → Postgres → Kafka → notifications`.
4. **Kafka end-to-end:** `kubectl logs deploy/notifications --tail=20` — the deposit event should
   appear (proves the in-cluster Kafka path works).
5. **Trace:** see the request in Zipkin (next section).

---

## Accessing observability (port-forward)

The observability UIs are **not** exposed through the ALB (only front-ui + Keycloak are). Reach
them through the Kubernetes API with `kubectl port-forward` (each command blocks — run in its own
terminal, `Ctrl-C` to stop):

```bash
kubectl port-forward svc/grafana    3000:3000   # http://localhost:3000  (admin/admin) → "My Bank Overview"
kubectl port-forward svc/prometheus 9090:9090   # http://localhost:9090  → Graph
kubectl port-forward svc/zipkin     9411:9411   # http://localhost:9411  → traces
kubectl port-forward svc/kibana     5601:5601   # http://localhost:5601  → logs (data view my-bank-*)
```

Useful Prometheus queries: `up`, `cash_withdraw_failed_total`, `transfer_failed_total`,
`notification_send_failed_total`, `http_server_requests_seconds_count`.

---

## Switching Kafka to Amazon MSK (optional)

In-cluster Kafka is the default (cheapest). To run against **Amazon MSK** (provisioned, IAM auth):

```bash
# 1. provision MSK + the IRSA role (adds ~30 min; verify msk_kafka_version first)
cd infra/terraform
terraform apply -var enable_msk=true

# 2. read the outputs
terraform output -raw msk_bootstrap_brokers_sasl_iam
terraform output -raw msk_irsa_role_arn

# 3. point Helm at MSK (back in repo root)
helm upgrade my-bank ./helm/my-bank \
  -f helm/my-bank/values-aws.yaml -f infra/helm/images-aws.generated.yaml \
  --set-string global.publicBaseUrl=http://$ALB \
  --set global.kafka.mode=msk \
  --set global.kafka.topicReplicas=2 \
  --set-string global.kafka.bootstrapServers="<msk_bootstrap_brokers_sasl_iam>" \
  --set-string global.kafka.roleArn="<msk_irsa_role_arn>"
```

`mode=msk` skips the in-cluster Kafka StatefulSet, switches the apps to `SASL_SSL` + `AWS_MSK_IAM`,
and binds them to the `my-bank-msk` ServiceAccount (IRSA). No application code changes — it is pure
config (`software.amazon.msk:aws-msk-iam-auth` is already on the classpath).

---

## How the AWS-specific config works

The Helm charts contain a handful of AWS-only tweaks. **All are gated on
`global.ingress.enabled`, so local (Rancher Desktop) behavior is unchanged.** They exist because
real cloud building blocks are stricter than local-path storage / NodePort:

| Area | Local | AWS | Why |
|------|-------|-----|-----|
| Kafka volume perms | local-path is permissive | `securityContext.fsGroup: 1000` on the kafka StatefulSet | EBS mounts root-owned; `apache/kafka` runs as uid/gid 1000 → can't write `meta.properties`. |
| Kafka log dir | mount root is fine | `KAFKA_LOG_DIRS=/var/lib/kafka/data/logs` (a subdir) | ext4 puts a `lost+found` dir at the volume root; Kafka rejects non-topic dirs in its log dir. |
| ALB health checks | n/a | Ingress `success-codes: "200-499"` | Default health check wants `200` on `/`, but front-ui `302`s to login and Keycloak `404`s at `/`. |
| Keycloak frontend URL | `localhost:30180` | realm `frontendUrl` → `<publicBaseUrl>/auth` | Otherwise Keycloak generates login form/asset URLs at `localhost`. |
| front-ui OAuth endpoints | all internal/NodePort | `authorization-uri` = public ALB; `token`/`jwk`/`userinfo` = internal `keycloak:8080/auth` | The browser endpoint must be public, but back-channel calls must stay internal (a pod can't reach the internet-facing ALB → 504). |
| Backend JWKS path | `keycloak:8080/realms/...` | `keycloak:8080/auth/realms/...` | On AWS Keycloak runs with `KC_HTTP_RELATIVE_PATH=/auth`. |

---

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| Node not `Ready`, pods can't pull images | Nodes in public subnets without public IPs | `map_public_ip_on_launch = true` (already set in `vpc.tf`). |
| `kafka-0` CrashLoop, `AccessDeniedException` | EBS root-owned vs uid 1000 | `fsGroup: 1000` (already in chart). If a pod is stuck, `kubectl delete pod kafka-0` (StatefulSet does not auto-roll a CrashLooping pod). |
| `kafka-0` CrashLoop, `lost+found ... not in the form of topic-partition` | log dir = mount root | `KAFKA_LOG_DIRS` subdir (already in chart). |
| ALB returns `503`, targets `Unhealthy [302]` | health check expects `200` | `success-codes: 200-499` (already in chart). Check **EC2 → Target Groups → Targets**. |
| Login page has no CSS / posts to `localhost:30180` | realm `frontendUrl` not rewritten | already handled; restart Keycloak after a config change. |
| `504 Gateway Time-out` after entering credentials | front-ui back-channel via public ALB | token/jwk/userinfo → internal `keycloak:8080/auth` (already in chart). |
| `401` / blank dashboard after login | backend JWKS URL missing `/auth` | already handled; restart the backend pods after a config change. |
| One-off `503` on the **first** request to a service, OK on retry | cold start (lazy DispatcherServlet init + first JWKS fetch) exceeds the gateway Resilience4j time-limiter | benign; retry. Optionally raise the gateway timeout or eager-init the servlet. |
| `terraform destroy` hangs on the VPC / subnets | the ALB (and its ENIs) still exist | run `helm uninstall my-bank` first and confirm the ALB is gone before destroying. |

---

## Teardown & full cleanup

> 🧨 Run this every time you finish. Order matters.

```bash
# 1. Remove the application. Deleting the Ingress makes the LB controller delete the ALB.
helm uninstall my-bank

# 2. Delete the StatefulSet PVCs (kafka, postgres). Helm does NOT delete them, and the gp3
#    StorageClass has reclaimPolicy=Delete, so removing the PVCs (while the cluster + EBS CSI
#    driver are still alive) deletes the backing EBS volumes. Skipping this leaves orphaned,
#    billing EBS volumes after terraform destroy.
kubectl delete pvc --all

# 3. Confirm the ALB and volumes are gone before destroying the cluster (~1–2 min to propagate).
kubectl get ingress                 # No resources found
kubectl get pvc                     # No resources found

# 4. Destroy all infrastructure (EKS, VPC, ECR + images via force_delete, IAM roles, [MSK]).
cd infra/terraform
terraform destroy                   # review, type "yes"  (~10–15 min)
```

### Final verification (AWS console / CLI, region eu-central-1)

Confirm nothing billable remains:

```bash
aws eks list-clusters --region eu-central-1                                   # []
aws ec2 describe-instances --region eu-central-1 \
  --filters Name=instance-state-name,Values=running --query 'Reservations[]'  # []
aws ec2 describe-volumes --region eu-central-1 --query 'Volumes[]'            # []
aws elbv2 describe-load-balancers --region eu-central-1 --query 'LoadBalancers[]'  # []
aws ecr describe-repositories --region eu-central-1 --query 'repositories[]'  # []
```

Or in the console: **EC2** (Instances, Volumes, Load Balancers, Target Groups), **EKS** (Clusters),
**ECR** (Repositories), **VPC** (NAT Gateways), and **Billing → Cost Explorer** for the day.

> The default VPC security group and the account-level IAM user/budget are **not** created by this
> Terraform and remain. Only resources from this stack are removed. If you enabled MSK, confirm the
> MSK cluster is gone too.
