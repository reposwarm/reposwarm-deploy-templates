# RepoSwarm — AWS EKS Deployment

Deploy RepoSwarm on Amazon EKS with managed node groups, IRSA for IAM, and the RepoSwarm Helm chart.

## Architecture

```
kubectl port-forward → K8s Services (no Ingress is created)
                          ├── UI (Next.js)
                          ├── API (Node.js)       → DynamoDB (IRSA)
                          ├── Worker (Python)     → DynamoDB + Bedrock (IRSA)
                          ├── Temporal Server     → RDS Postgres
                          └── Temporal UI
```

## Prerequisites

- AWS CLI configured
- Terraform >= 1.5
- kubectl
- Helm >= 3.x
- GitHub or GitLab token
- Anthropic API key or Bedrock access

## Quick Start

```bash
# 1. Configure
cp terraform.tfvars.example terraform.tfvars
# Edit with your values. Set cluster_public_access_cidrs to the CIDRs that
# may reach the EKS API (Terraform's Helm step and kubectl use it), for
# example ["YOUR.PUBLIC.IP/32"]. [] keeps the endpoint VPC-only, which then
# needs Terraform to run from inside the VPC (VPN or bastion).

# 2. Deploy infrastructure + Helm chart
terraform init
terraform plan
terraform apply

# 3. Configure kubectl
aws eks update-kubeconfig --name reposwarm-prod-eks --region us-east-1

# 4. Verify
kubectl get pods -n reposwarm
```

## What Gets Created

- **VPC** with public/private subnets (EKS-tagged)
- **EKS Cluster** (Kubernetes 1.37 by default) with a managed ARM64 node group (t4g.large, AL2023). The API endpoint is reachable only from `cluster_public_access_cidrs`.
- **RDS Postgres** for Temporal (encrypted, backed up). Temporal connects to it over TLS; the server certificate is not checked
- **DynamoDB** table for RepoSwarm cache, keyed `repository_name` + `analysis_timestamp` (the same keys as AWS ECS, which the API and worker use)
- **IRSA Roles** for API and Worker pods
- **Helm Release** deploying all RepoSwarm services

## IRSA (IAM Roles for Service Accounts)

The API and the worker each get their own IAM role via IRSA. The UI gets none: it talks only to the API.

| Service | Role | Permissions |
|---------|------|-------------|
| API | `reposwarm-prod-api-irsa` | DynamoDB read/write |
| Worker | `reposwarm-prod-worker-irsa` | DynamoDB read/write + Bedrock (optional) |

## Upgrading from a table keyed `pk`

Stacks built before this change have a table keyed on `pk`. The API and worker cannot write to it, so it holds none of their data. The next `terraform apply` plans `aws_dynamodb_table.cache` as **must be replaced**: it deletes that table, with any items in it, and creates the new one with the same name. Export any items you put there yourself before you apply.

## Worker count

The chart runs 2 worker pods (`worker.replicas: 2`). More than 1 needs a worker image at or after reposwarm a231bdf; the default `latest` tag is. Before you upgrade a worker from an image older than a231bdf, let open runs finish or stop them: runs open across that upgrade fail. A stopped worker hands its steps back to run again on another pod; a killed one or an image older than reposwarm 62d2fdb leaves them waiting up to 15 minutes. See the [Helm chart README](../../helm/reposwarm/README.md#components).

## Upgrading Kubernetes

EKS upgrades one minor version at a time. Raise `kubernetes_version` by one minor per `terraform apply`. Each step upgrades the control plane, then the node group follows it. AL2 nodes (`node_ami_type = "AL2_ARM_64"`) stop at 1.32; move to the default AL2023 before going past it.

## Temporal UI access

The Temporal UI has no authentication and is not in the Ingress. Reach it with a port-forward:

```bash
kubectl port-forward svc/reposwarm-temporal-ui 8080:8080 -n reposwarm
```

## Using an Existing Cluster

If you already have an EKS cluster, you can deploy just the Helm chart:

```bash
helm install reposwarm ../../helm/reposwarm \
  --namespace reposwarm \
  --create-namespace \
  -f my-values.yaml
```

See the [Helm chart README](../../helm/reposwarm/README.md) for standalone usage.

## Ingress

This template creates no Ingress. The chart's Ingress is off by default (`ingress.enabled: false`) and the Helm release here sets no ingress value. Reach the UI with a port-forward, then open `http://localhost:3000`:

```bash
kubectl port-forward svc/reposwarm-ui 3000:3000 -n reposwarm
```

Two variables are declared but have no effect yet: `helm_values_file` (the Helm release does not read it) and `allowed_cidrs` (there is nothing for it to guard).

The chart's Ingress, once it is turned on, needs an ingress controller installed (e.g., AWS Load Balancer Controller):

```bash
# Install AWS LB Controller (via Helm)
helm repo add eks https://aws.github.io/eks-charts
helm install aws-load-balancer-controller eks/aws-load-balancer-controller \
  --namespace kube-system \
  --set clusterName=reposwarm-prod-eks
```

## Teardown

```bash
terraform destroy
```

RDS keeps a final snapshot named `<prefix>-temporal-final-<random>`. Delete it by hand when you no longer need it.
