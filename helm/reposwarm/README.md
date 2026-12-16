# RepoSwarm Helm Chart

Deploy RepoSwarm on any Kubernetes cluster.

## Prerequisites

- Kubernetes 1.25+
- Helm 3.x
- (Optional) AWS credentials for DynamoDB access
- (Optional) Ingress controller for external access

## Quick Start

```bash
# Install with default values (in-cluster Postgres)
helm install reposwarm . \
  --namespace reposwarm \
  --create-namespace \
  --set secrets.apiBearerToken=my-token \
  --set secrets.githubToken=ghp_xxx \
  --set secrets.anthropicApiKey=sk-ant-xxx

# Install with external RDS
helm install reposwarm . \
  --namespace reposwarm \
  --create-namespace \
  --set postgres.enabled=false \
  --set temporal.postgres.host=my-rds.xxx.us-east-1.rds.amazonaws.com \
  --set temporal.postgres.password=xxx \
  --set secrets.apiBearerToken=my-token \
  --set secrets.githubToken=ghp_xxx
```

## Configuration

### Key Values

| Parameter | Description | Default |
|-----------|-------------|---------|
| `postgres.enabled` | Deploy in-cluster Postgres | `true` |
| `temporal.postgres.host` | External Postgres host (when `postgres.enabled=false`) | `""` |
| `aws.region` | AWS region for DynamoDB | `us-east-1` |
| `aws.dynamodbTable` | DynamoDB table name | `reposwarm-cache` |
| `secrets.apiBearerToken` | API authentication token | `""` |
| `secrets.githubToken` | GitHub PAT for worker | `""` |
| `secrets.anthropicApiKey` | Anthropic API key | `""` |
| `worker.useBedrock` | Use Bedrock instead of Anthropic | `"false"` |
| `ingress.enabled` | Enable Ingress resource | `false` |

### IRSA (AWS EKS)

For EKS with IRSA, annotate service accounts:

```yaml
api:
  serviceAccount:
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789:role/reposwarm-api-irsa

worker:
  serviceAccount:
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789:role/reposwarm-worker-irsa
```

### Ingress

```yaml
ingress:
  enabled: true
  className: alb
  annotations:
    alb.ingress.kubernetes.io/scheme: internet-facing
    alb.ingress.kubernetes.io/target-type: ip
  hosts:
    - host: reposwarm.example.com
      paths:
        - path: /v1
          pathType: Prefix
          service: api
        - path: /
          pathType: Prefix
          service: ui
  tls:
    - secretName: reposwarm-tls
      hosts:
        - reposwarm.example.com
```

## Components

| Component | Default Replicas | Notes |
|-----------|-----------------|-------|
| Postgres | 1 (StatefulSet) | Disable for external RDS |
| Temporal | 1 | Workflow engine |
| Temporal UI | 1 | Dashboard |
| API | 2 | Node.js API server |
| Worker | 2 | Investigation worker. More than 1 needs a worker image at or after reposwarm a231bdf (see below) |
| UI | 2 | Next.js dashboard |

**Workers.** More than 1 worker pod needs a worker image at or after reposwarm a231bdf: since then every repo step of a run runs on the pod that holds its clone. The default `worker.image.tag: latest` is at or after it; if you pin an older tag, set `worker.replicas: 1`. Each worker pod has a `wait-for-temporal` init container that waits (up to 10 minutes) until `TEMPORAL_SERVER_URL` takes a connection, so the worker does not restart over and over while Temporal starts, and `worker.terminationGracePeriodSeconds` is 120 (Kubernetes default 30). Today the 120 s stop time is only extra time before the kill, because the worker does not handle SIGTERM yet; it helps once the worker does.

**Before you upgrade a worker from an image older than reposwarm a231bdf**, let open runs finish or stop them. Runs that are open while old workers are replaced by new ones fail (in a test on AWS, 6 of 6 such runs failed).

**Today a stopped or replaced worker can stall its runs for about 15 minutes.** The worker keeps taking work until it is killed, and each step it held waits for its 15-minute timeout before it runs again elsewhere. Deploys, scale-in and task restarts all stop workers, so prefer to do them when no run is open.

Do not add a HorizontalPodAutoscaler for the worker: every scale-in stops a pod and can stall runs as above.

## Uninstall

```bash
helm uninstall reposwarm -n reposwarm
kubectl delete namespace reposwarm
```
