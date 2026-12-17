# RepoSwarm — AWS ECS Fargate Deployment

Deploy RepoSwarm on AWS ECS Fargate with Application Load Balancer, RDS Postgres, and DynamoDB.

## Architecture

```
Internet → ALB (HTTP/HTTPS) → UI (Next.js)
                                 └── /v1/* proxy (adds API token)
                                       → API (Node.js)    → DynamoDB + Temporal

Internal only (no ALB route):
    API              → api.reposwarm.local:3000
    Worker (Python)  → DynamoDB + Temporal + LLM
    Temporal Server  → RDS Postgres (TLS, certificate verified)
    Temporal UI      → temporal-ui.reposwarm.local:8080
```

The ALB sends every path, `/v1/*` included, to the UI. The UI's `/v1` proxy adds the API token on the server side for any request that brings none, so the web page works without the browser holding a token. It refuses writes from other sites in a browser. There is no separate direct route to the API. Tools such as the CLI use the same URL (`<api_url>/v1`); they do not need a token to get in. If they send one, the proxy passes it on and the API checks it.

### Security: the ALB is the only guard

**At the ALB the API token is not checked.** Everyone who can reach the ALB, that is everyone inside `allowed_cidrs`, can:

- read all data (repos, results, settings),
- start investigation runs, which cost money (LLM calls),
- create new API tokens,
- change settings and worker configuration.

The API's service start/stop/restart routes (`/v1/services/...`) are off on this stack: they answer 403 unless `ENABLE_HOST_CONTROL=true`, which the API task does not set.

The default `allowed_cidrs = []` allows only the VPC CIDR, so nothing outside the VPC gets in. Keep the list tight: only the addresses of the people who should have full access. The plan refuses any range wider than `/8` (such as `0.0.0.0/0`, `::/0`, or two `/1` halves) unless you set `allow_internet_open_alb = true`. Do not set it: it gives the whole internet full API access. Real sign-in on the web page is not built yet.

The ECS tasks run in the **public** subnets with public IPs for outbound internet access (image pulls, the RDS CA bundle download, LLM and git APIs). There is no NAT gateway. The **private** subnets hold only RDS; their route table has no internet route, so nothing in them can reach the internet. RDS is not publicly accessible. Inbound traffic to the tasks is allowed only from the ALB security group and from other tasks. The ALB accepts only `allowed_cidrs` (default: the VPC CIDR).

## Prerequisites

- AWS CLI configured with appropriate credentials
- Terraform >= 1.5
- An AWS account with permissions to create VPC, ECS, RDS, DynamoDB, ALB, Secrets Manager, IAM resources
- (Optional) ACM certificate for HTTPS
- GitHub or GitLab personal access token
- Anthropic API key or AWS Bedrock access

## Quick Start

```bash
# 1. Copy and edit variables
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your values

# 2. Initialize Terraform
terraform init

# 3. Review the plan
terraform plan

# 4. Deploy
terraform apply
```

## What Gets Created

| Resource | Description |
|----------|-------------|
| VPC | 3 public + 3 private subnets across 3 AZs (tasks use the public ones; RDS uses the private ones) |
| ALB | Internet-facing, HTTP/HTTPS listeners, deletion protection on |
| ECS Cluster | Fargate with Container Insights enabled |
| RDS Postgres | Temporal's database (encrypted, backed up) |
| DynamoDB | RepoSwarm cache table (PAY_PER_REQUEST) |
| Secrets Manager | API token, git tokens, LLM keys, RDS password |
| CloudWatch | Log groups for all services |
| Service Discovery | Private DNS namespace for inter-service communication |

The UI's Infrastructure panel does not show on this stack. The API task gets no `ECS_CLUSTER_NAME` and its role has no `ecs:` rights, so `GET /v1/infrastructure` answers `unavailable`.

## Configuration

### Required Variables

| Variable | Description |
|----------|-------------|
| `api_bearer_token` | Shared secret for API authentication |
| `github_token` or `gitlab_token` | At least one git provider token |
| `anthropic_api_key` or `use_bedrock = true` | LLM access for the worker |

### Optional Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `aws_region` | `us-east-1` | AWS region |
| `environment` | `prod` | Environment name (used in resource naming) |
| `acm_certificate_arn` | `""` | ACM cert ARN for HTTPS |
| `rds_instance_class` | `db.t4g.medium` | RDS instance size |
| `rds_multi_az` | `false` | Enable Multi-AZ for RDS |
| `allowed_cidrs` | `[]` | Who may reach the ALB; `[]` = VPC CIDR only |
| `allow_internet_open_alb` | `false` | Allow a range wider than `/8` in `allowed_cidrs`. Dangerous: see Security |
| `alb_deletion_protection` | `true` | Protect the ALB from deletion (see Teardown) |
| `rds_deletion_protection` | `true` | Protect the RDS instance from deletion (see Teardown) |
| `vpc_block_public_access_exclusion` | `false` | Exclude this stack's VPC from VPC Block Public Access (see below) |
| `dns_firewall_rule_group_id` | `""` | Optional Route 53 DNS Firewall rule group from your account |
| `temporal_version` | `1.29.7` | `temporalio/auto-setup` image tag |
| `temporal_ui_version` | `2.60.1` | `temporalio/ui` image tag |
| `rds_ca_bundle_sha256` | `""` | Optional sha256 pin for the RDS CA bundle (see below) |
| `api_desired_count` | `2` | Number of API tasks |
| `worker_desired_count` | `2` | Number of worker tasks. More than 1 needs a worker image at or after reposwarm a231bdf (see Scaling) |
| `ui_desired_count` | `2` | Number of UI tasks |

## LLM Access

The worker needs access to an LLM. You have two options:

### Option 1: Anthropic API Key
Set `anthropic_api_key` in your tfvars. The key is stored in Secrets Manager and injected as an environment variable.

### Option 2: AWS Bedrock
Set `use_bedrock = true`. The worker's task role will be granted Bedrock InvokeModel permissions. Make sure the Anthropic Claude models are enabled in your region.

## Scaling

Adjust `*_desired_count` variables to scale services.

The worker runs 2 tasks by default. More than 1 needs a worker image at or after reposwarm a231bdf: since then every repo step of a run runs on the worker that holds its clone. The template uses `ghcr.io/reposwarm/worker:latest`, which is at or after it. With an older image and 2 or more workers, later steps find no source and runs fail.

Each worker task has a `wait-for-temporal` container whose script tries for up to 10 minutes until `temporal.reposwarm.local:7233` takes a connection; the worker starts only after it succeeds. ECS may give up on the wait and stop the task sooner; this was not measured on real ECS. Without the wait, new stacks restarted workers many times before Temporal's name existed. The worker gets 120 s between SIGTERM and SIGKILL (`stopTimeout`, the Fargate maximum; ECS default 30 s). On SIGTERM the worker stops taking work, gives steps in flight `WORKER_SHUTDOWN_GRACE_SECONDS` (default 30, at most 50), then cancels them and reports them back, so they run again on another worker. It exits within that grace plus 70 s, which fits in 120 s.

### Upgrading workers

**Before you upgrade a worker from an image older than reposwarm a231bdf**, let open runs finish or stop them. Runs that are open while old workers are replaced by new ones fail (in a test on AWS, 6 of 6 such runs failed).

**A worker that is stopped hands its work back.** From reposwarm 62d2fdb on (`latest` is at or after it), a worker that gets SIGTERM stops taking work, lets steps in flight run for its grace time, then reports the rest back, so they run again on another worker after a short retry wait. A step that was cut off starts over there (the repo is cloned again). Deploys, scale-in and task restarts send SIGTERM first. A kill without SIGTERM (out of memory, a crash) or an older image still leaves each step it held waiting for its 15-minute timeout. Restarting when no run is open still saves repeated work.

Do not add auto-scaling to the worker service: every scale-in stops a worker, and its steps start over on another worker.

For auto-scaling of the API, add:

```hcl
resource "aws_appautoscaling_target" "api" {
  max_capacity       = 10
  min_capacity       = 2
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.api.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "api_cpu" {
  name               = "api-cpu-scaling"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.api.resource_id
  scalable_dimension = aws_appautoscaling_target.api.scalable_dimension
  service_namespace  = aws_appautoscaling_target.api.service_namespace

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
    target_value = 70
  }
}
```

## Customization

### High Availability
- Set `rds_multi_az = true` for RDS
- Increase `api_desired_count`, `ui_desired_count` and `worker_desired_count` (workers: see Scaling)
- New stacks get `availability_zone_rebalancing = ENABLED` on the ECS services (the AWS default since aws provider 6); existing stacks keep their current value.

### Custom Domain
1. Create an ACM certificate for your domain
2. Set `acm_certificate_arn` to the cert ARN
3. Create a Route 53 alias record pointing to the ALB

### ARM64
The API, Worker, and UI tasks use ARM64 (Graviton) by default for better price/performance. Temporal and Temporal UI use the default (x86_64) since they're upstream images.

## VPC Block Public Access

If your account turns on [VPC Block Public Access](https://docs.aws.amazon.com/vpc/latest/userguide/security-vpc-bpa.html) (`block-bidirectional` or `block-ingress`), this stack does not work as is: the tasks cannot reach Secrets Manager, CloudWatch or the image registries, and the ALB gets no traffic. The tasks stop with `ResourceInitializationError`. Check your account:

```bash
aws ec2 describe-vpc-block-public-access-options --region <region>
```

If `InternetGatewayBlockMode` is not `off`, set `vpc_block_public_access_exclusion = true`. Terraform then creates one exclusion (`allow-bidirectional`) for this stack's VPC only, and deletes it on destroy. Your account setting and other VPCs stay as they are. If your organization does not allow exclusions, this stack needs another network design (NAT gateway or VPC endpoints) that the template does not provide.

## Temporal UI access

The Temporal UI has no authentication, so it is not routed through the ALB. It listens only inside the VPC at `http://temporal-ui.reposwarm.local:8080` (the `temporal_ui_url` output). To open it:

1. Get a shell or tunnel into the VPC: a VPN, or a small bastion EC2 instance in one of the template's **public** subnets. The private subnets have no NAT and no SSM endpoints, so SSM cannot reach a bastion there.
2. From a bastion with the SSM agent and an instance profile with `AmazonSSMManagedInstanceCore`, forward the port to your machine:

   ```bash
   aws ssm start-session --target <bastion-instance-id> \
     --document-name AWS-StartPortForwardingSessionToRemoteHost \
     --parameters '{"host":["temporal-ui.reposwarm.local"],"portNumber":["8080"],"localPortNumber":["8080"]}'
   ```

3. Open `http://localhost:8080`.

The bastion's security group must be allowed into the tasks' security group on port 8080 (add that rule yourself; the template allows 8080 only between tasks).

## Database TLS

Temporal connects to RDS over TLS and verifies the server certificate. At start, the Temporal task downloads the regional bundle from `https://truststore.pki.rds.amazonaws.com/<region>/<region>-bundle.pem`. If the download fails, the task stops; it never falls back to unverified TLS.

To also pin the bundle's content, set `rds_ca_bundle_sha256`:

```bash
curl -fsS https://truststore.pki.rds.amazonaws.com/us-east-1/us-east-1-bundle.pem | sha256sum
```

With a pin set, the task refuses to start if the downloaded bundle differs. AWS adds CAs to the bundle from time to time; when that happens, update the pin.

## Teardown

The ALB and RDS have deletion protection, so `terraform destroy` alone fails. Turn it off first, then destroy:

```bash
terraform apply -var alb_deletion_protection=false -var rds_deletion_protection=false
terraform destroy -var alb_deletion_protection=false -var rds_deletion_protection=false
```

RDS keeps a final snapshot named `<prefix>-temporal-final-<random>`. Delete it by hand when you no longer need it.

## Cost Estimate

Approximate monthly costs (us-east-1, minimal configuration):

| Resource | Estimate |
|----------|----------|
| Public IPv4 addresses (one per task) | ~$3.60 each |
| ALB | ~$16 + LCU charges |
| ECS Fargate (all services) | ~$100-200 |
| RDS (db.t4g.medium) | ~$55 |
| DynamoDB (PAY_PER_REQUEST) | Usage-based |
| Secrets Manager | ~$3 |
| **Total** | **~$200-300/month** |
