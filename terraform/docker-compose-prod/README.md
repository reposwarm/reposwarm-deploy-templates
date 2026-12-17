# RepoSwarm — Docker Compose Production (VM/VPS)

Deploy RepoSwarm on a single EC2 instance with Docker Compose. Ideal for small teams, demos, and VPS deployments.

> **🏠 Local Development?** Don't use this template — run `reposwarm new --local` instead. It spins up everything on your machine with no security restrictions, no Terraform, and no cloud resources. This template is for **production VM deployments** where services are locked down by default.

## Security

By default, HTTP/HTTPS access is restricted to the VPC CIDR (internal only). To allow external access, set `allowed_cidrs` in your `terraform.tfvars`:

```hcl
# Allow access from your IP only
allowed_cidrs = ["YOUR.PUBLIC.IP/32"]

# Or from a specific CIDR range (e.g. office network)
allowed_cidrs = ["203.0.113.0/24"]
```

The plan refuses any range wider than `/8` (such as `0.0.0.0/0`) unless you set `allow_internet_open_http = true`. Do not set it: it opens the VM to a large part of the internet, over plain HTTP.

SSH is **closed by default**. To open port 22, set both:

```hcl
ssh_public_key    = "ssh-ed25519 AAAA..."
ssh_allowed_cidrs = ["YOUR.PUBLIC.IP/32"]
```

To attach a Route 53 Resolver DNS Firewall rule group from your account to the VPC, set `dns_firewall_rule_group_id` (`rslvr-frg-...`). Empty (default) attaches none.

## Architecture

```
Internet → Nginx (port 80)
              └── /          → UI (Next.js :3000)
                                 └── /v1/* proxy (adds API token) → API (Node.js :3000)

Internal:
  Temporal UI (127.0.0.1:8080 on the instance; no nginx route, it has no auth)
  Temporal Server (:7233) → Postgres (local container)
  Worker → Temporal + DynamoDB (AWS) + LLM
```

Nginx sends `/v1/*` to the UI. The browser holds no API token; the UI's `/v1` proxy adds it on the server side and passes the request to the API. Tools such as the CLI use the same URL (`http://<IP>/v1`).

**Nginx does not check the API token.** Everyone who can reach it, that is everyone inside `allowed_cidrs` (default: the VPC CIDR), can read all data, start investigation runs (which cost money), create API tokens and change settings. Keep `allowed_cidrs` tight.

> **Note:** This template uses a local Postgres container for Temporal (simpler VM setup). For production-critical deployments, use the [ECS](../aws-ecs/) or [EKS](../aws-eks/) templates with RDS.

## Prerequisites

- AWS CLI configured
- Terraform >= 1.5
- SSH key pair
- GitHub token
- Anthropic API key or Bedrock access

## Quick Start

```bash
# 1. Configure
cp terraform.tfvars.example terraform.tfvars
# Edit with your values

# 2. Deploy
terraform init
terraform plan
terraform apply

# 3. Access (needs ssh_public_key + ssh_allowed_cidrs, see Security)
# The output shows the public IP and SSH command
ssh ubuntu@<IP>

# Temporal UI through an SSH tunnel, then open http://localhost:8080
ssh -L 8080:127.0.0.1:8080 ubuntu@<IP>

# 4. Check services
ssh ubuntu@<IP> "cd /opt/reposwarm && docker compose ps"
```

## What Gets Created

- **VPC** with a single public subnet
- **EC2 Instance** (t4g.xlarge by default, Ubuntu 24.04)
- **Elastic IP** for stable public access
- **DynamoDB** table for RepoSwarm cache
- **IAM Instance Profile** with DynamoDB + Secrets Manager access
- **Secrets Manager** secrets for tokens and keys
- **Security Group** allowing HTTP + HTTPS from `allowed_cidrs` (default: VPC CIDR), and SSH only from `ssh_allowed_cidrs` (default: none)

## Upgrading an existing VM

The compose file and nginx config are written into the instance's user data. Changing them (for example the Temporal image tags) changes the user data, so the next `terraform apply` **stops and starts the instance**. Plan for a short outage.

The apply does not rewrite the files already on disk: the user-data script runs only on the first boot. To move an existing VM to new image tags, update it by hand:

```bash
ssh ubuntu@<IP>
cd /opt/reposwarm
sudo sed -i 's|temporalio/auto-setup:latest|temporalio/auto-setup:1.29.7|; s|temporalio/ui:latest|temporalio/ui:2.60.1|' docker-compose.yml
sudo docker compose pull && sudo docker compose up -d
```

## Services on the VM

All services run via Docker Compose with:
- **Restart policies** (`unless-stopped`)
- **Resource limits** (memory + CPU caps)
- **Health checks** on critical services
- **Named volumes** for data persistence
- **Nginx reverse proxy** for routing

## TLS/HTTPS

This template does not set up HTTPS. Nginx runs in a container, listens only on port 80 (`nginx.conf`) and mounts its config read-only. Port 443 is published, but nothing listens on it.

`certbot --nginx` on the instance does not work: there is no nginx on the host for it to configure. To serve HTTPS you have to add it yourself, for example a service in front that ends TLS (Cloudflare, Caddy). The template provides and tests none.

## Monitoring

SSH into the instance and use:

```bash
# Service status
docker compose ps

# Logs
docker compose logs -f api
docker compose logs -f worker

# Resource usage
docker stats
```

## Backup

Postgres data is stored in a Docker volume. Back it up with:

```bash
docker compose exec postgres pg_dump -U temporal temporal > backup.sql
```

## Scaling

This is a single-instance deployment. For scaling:
- **Vertical:** Change `instance_type` to a larger instance
- **Horizontal:** Use the [ECS](../aws-ecs/) or [EKS](../aws-eks/) templates

The VM runs 1 worker. It starts after a one-time `wait-for-temporal` container (same image) has reached Temporal, for up to 10 minutes; if Temporal is not reachable by then, the worker does not start (`docker compose logs wait-for-temporal` says why). The worker gets 120 s between SIGTERM and SIGKILL (`stop_grace_period`; Compose default 10 s). `docker compose up --scale worker=N` needs a worker image at or after reposwarm a231bdf; the compose file uses `ghcr.io/reposwarm/worker:latest`, but a VM keeps the image it last pulled.

Before `docker compose pull` moves the worker from an image older than a231bdf, let open runs finish or stop them: runs open across that upgrade fail. With a worker image at or after reposwarm 62d2fdb, `docker compose stop` or a restart sends SIGTERM and the worker gets 120 s (`stop_grace_period`) to hand its steps back; with 1 worker they wait until it is back, then start over. A kill or an older image leaves each step it held waiting up to 15 minutes, so restart the worker when no run is open.

## Teardown

```bash
terraform destroy
```

## Cost Estimate

| Resource | Estimate |
|----------|----------|
| EC2 (t4g.xlarge) | ~$95/month |
| Elastic IP | Free (when attached) |
| DynamoDB (PAY_PER_REQUEST) | Usage-based |
| Secrets Manager | ~$2 |
| **Total** | **~$100/month** |
