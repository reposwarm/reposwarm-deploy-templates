# RepoSwarm Deploy Templates

Production deployment templates for [RepoSwarm](https://github.com/reposwarm) — a repository analysis platform powered by AI.

## 🏗️ Deployment Options

| Template | Description | Best For |
|----------|-------------|----------|
| [Terraform — AWS ECS](./terraform/aws-ecs/) | ECS Fargate + ALB + RDS + DynamoDB | Production workloads, fully managed containers |
| [Terraform — AWS EKS](./terraform/aws-eks/) | EKS + Helm chart + IRSA + RDS + DynamoDB (keyed `repository_name` + `analysis_timestamp`, as AWS ECS) | Teams already using Kubernetes |
| [Terraform — Docker Compose (VM)](./terraform/docker-compose-prod/) | EC2 + production-hardened Docker Compose | Small teams, VPS/VM deployments |
| [Helm Chart](./helm/reposwarm/) | Kubernetes Helm chart | Existing K8s clusters |
| [CloudFormation](./cloudformation/) | **Planned** — partial ECS stack, not deployable yet. Its DynamoDB table is keyed `repository_name` + `analysis_timestamp`, as AWS ECS | AWS-native IaC preference |
| [SAM](./sam/) | **Planned** — placeholder only. Its DynamoDB table is keyed `repository_name` + `analysis_timestamp`, as AWS ECS | Future serverless components |

> **Looking for local development?** Use `reposwarm new --local` from the [RepoSwarm CLI](https://github.com/reposwarm/reposwarm-cli). It runs everything on your machine with zero restrictions — no Terraform, no cloud resources needed.

## 🔒 Security

All production templates default to **VPC-internal access only** — no public ingress. On the ECS and VM templates, to allow external access, explicitly set `allowed_cidrs` in your `terraform.tfvars`:

```hcl
# Allow access from your IP only
allowed_cidrs = ["YOUR.PUBLIC.IP/32"]
```

The EKS template declares `allowed_cidrs` too, but it has no effect there yet: that template creates no Ingress and no load balancer (see its README).

Other defaults that lock things down:

- **SSH (VM template):** closed unless you set `ssh_allowed_cidrs`.
- **Temporal UI:** never exposed through the load balancer or nginx (it has no auth). Reach it from inside the VPC or through an SSH tunnel; see each template's README.
- **EKS API endpoint:** reachable only from `cluster_public_access_cidrs` (`[]` = VPC only).
- **Deletion protection (ECS):** the ALB and RDS are protected. Before `terraform destroy`, set `alb_deletion_protection = false` and `rds_deletion_protection = false`, run `terraform apply`, then destroy.

For local development without restrictions, use `reposwarm new --local` instead of these templates.

## ⚠️ Workers and upgrades

ECS and Helm/EKS run **2 workers** by default (`worker_desired_count` on ECS, `worker.replicas` in Helm/EKS); the compose VM runs 1. More than 1 worker needs a worker image at or after reposwarm a231bdf, which keeps every repo step of a run on the worker that holds its clone. `ghcr.io/reposwarm/worker:latest`, the image these templates use, is at or after it. With an older image and 2 or more workers, runs read no source and fail.

**Before you upgrade a worker from an image older than reposwarm a231bdf**, let open runs finish or stop them. Runs that are open while old workers are replaced by new ones fail (in a test on AWS, 6 of 6 such runs failed).

**A worker that is stopped hands its work back.** From reposwarm 62d2fdb on (`latest` is at or after it), a worker that gets SIGTERM stops taking work, lets steps in flight run for its grace time, then reports the rest back, so they run again on another worker after a short retry wait. A step that was cut off starts over there (the repo is cloned again). Deploys, scale-in and task restarts send SIGTERM first. A kill without SIGTERM (out of memory, a crash) or an older image still leaves each step it held waiting for its 15-minute timeout. Restarting when no run is open still saves repeated work.

## 📦 RepoSwarm Services

| Service | Image | Port | Description |
|---------|-------|------|-------------|
| **API** | `ghcr.io/reposwarm/api:latest` | 3000 | Node.js API server |
| **Worker** | `ghcr.io/reposwarm/worker:latest` | — | Python investigation worker |
| **UI** | `ghcr.io/reposwarm/ui:latest` | 3000 | Next.js dashboard |
| **Temporal** | `temporalio/auto-setup:1.29.7` | 7233 | Workflow engine |
| **Temporal UI** | `temporalio/ui:2.60.1` | 8080 | Temporal dashboard (internal only) |
| **Postgres** | `postgres:16-alpine` | 5432 | Temporal database (use RDS in cloud) |
| **Askbox** | `ghcr.io/reposwarm/askbox:latest` | 8082 | Optional Q&A service. Not deployed by these templates |

## 🔑 Prerequisites

All deployment templates require:

1. **AWS Account** with appropriate permissions
2. **Terraform** >= 1.5 (for Terraform templates)
3. **Helm** >= 3.x (for Helm chart)
4. **GitHub/GitLab Token** — for the worker to clone repositories
5. **LLM Access** — either:
   - `ANTHROPIC_API_KEY` for direct Anthropic API access, or
   - AWS Bedrock access (set `CLAUDE_CODE_USE_BEDROCK=1`)
6. **API Bearer Token** — shared secret for API authentication
7. **(Optional) ACM Certificate** — for HTTPS on ALB/Ingress

## 🚀 Quick Start

### ECS Fargate (Recommended)

```bash
cd terraform/aws-ecs
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your values
terraform init
terraform plan
terraform apply
```

### EKS + Helm

```bash
cd terraform/aws-eks
cp terraform.tfvars.example terraform.tfvars
terraform init && terraform apply

# Or deploy Helm chart to existing cluster
helm install reposwarm ../../helm/reposwarm \
  --namespace reposwarm --create-namespace -f my-values.yaml
```

### Docker Compose on VM

```bash
cd terraform/docker-compose-prod
cp terraform.tfvars.example terraform.tfvars
# Set ssh_allowed_cidrs (and ssh_public_key) if you want SSH access
terraform init && terraform apply
# SSH into the instance and check docker compose logs
```

## 🏛️ Architecture Overview

```
                ┌──────────────┐
                │ ALB/Ingress  │
                └──────┬───────┘
              ┌────────┴────────┐
         ┌────▼───┐        ┌────▼───┐        ┌───────────┐
         │  UI    │        │  API   │───────►│Temporal UI│
         │ :3000  │        │ :3000  │        │  :8080    │
         └────────┘        └───┬────┘        │(internal) │
                               │             └─────┬─────┘
                          ┌────▼────┐              │
                          │Temporal │◄─────────────┘
                          │ :7233   │◄────┐
                          └────┬────┘ ┌───┴─────┐
                          ┌────▼────┐ │ Worker  │
                          │  RDS    │ └───┬─────┘
                          │Postgres │ ┌───▼─────┐
                          └─────────┘ │DynamoDB │
                                      │  Cache  │
                                      └─────────┘
```

On ECS the ALB routes only to the UI. `/v1/*` reaches the API through the UI's `/v1` proxy (see the [ECS README](./terraform/aws-ecs/README.md#architecture)).

The Temporal UI has no authentication, so by default no template routes it from the ALB, Ingress or nginx.

## 🔐 Updating provider lock files

Each Terraform root commits its `.terraform.lock.hcl`, and CI runs `terraform init -lockfile=readonly`, so a lock that does not match `required_providers` fails the build. To change a provider version, run this in each root you changed:

```bash
terraform init -backend=false -upgrade
terraform providers lock \
  -platform=linux_amd64 -platform=linux_arm64 \
  -platform=darwin_amd64 -platform=darwin_arm64
```

Commit the updated lock file. The second command matters: `init -upgrade` alone records only your own platform's `h1:` hashes. Dependabot opens weekly PRs for provider and GitHub Actions updates (`.github/dependabot.yml`).

### Upgrading an existing stack to aws 6 / helm 3

1. First be on commit `16414ca` (PR #5: aws provider 5.100.0, the last 5.x), with a `terraform plan` that shows no unexpected changes, as the aws v6 guide asks.
2. Pull the new `main` and run `terraform init -upgrade`.
3. Run a normal `terraform plan` (with refresh). With `-refresh=false` the plan also shows harmless noise: `~ region` on every resource and `public_ip` as known after apply on the VM.
4. EKS: expect `helm_release.reposwarm` as **one in-place update** with the `set` / `set_sensitive` entries reordered (and `set_wo_revision`, `upgrade_install` changes). Helm 3 stores `set` as a list in source order, while the old state held it in set order. Applying it runs one `helm upgrade` with the same values (a new release revision). It is not a replacement.

## 📖 Documentation

Each template directory contains its own `README.md`. The ECS, EKS, VM and Helm ones list prerequisites and a quick start.

## 🤝 Contributing

Contributions are welcome! The CloudFormation and SAM templates are planned and especially looking for community input.

## 📄 License

MIT
