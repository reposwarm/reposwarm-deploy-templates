# RepoSwarm Helm Chart

Deploy RepoSwarm on any Kubernetes cluster.

## Prerequisites

- Kubernetes 1.25+
- Helm 3.x
- A DynamoDB table, named in `aws.dynamodbTable`. Required: the API and the worker keep their data in it, and the chart does not create it. Keys: partition key `repository_name` (String), sort key `analysis_timestamp` (Number)
- AWS credentials for the API and worker pods that can read and write that table (on EKS: IRSA, see below)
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
  --set temporal.postgres.tls=true \
  --set temporal.postgres.password=xxx \
  --set secrets.apiBearerToken=my-token \
  --set secrets.githubToken=ghp_xxx
```

## Configuration

### Key Values

| Parameter | Description | Default |
|-----------|-------------|---------|
| `postgres.enabled` | Deploy in-cluster Postgres | `true` |
| `postgres.dataDir` | Where the in-cluster Postgres keeps its data (`PGDATA`): the mount point `/var/lib/postgresql/data` or a folder below it. **An install made before this value must set `/var/lib/postgresql/data`, or its Postgres pod refuses to start**, see below | `/var/lib/postgresql/data/pgdata` |
| `temporal.postgres.host` | External Postgres host (when `postgres.enabled=false`) | `""` |
| `temporal.postgres.tls` | `true`: Temporal uses TLS to Postgres. Encrypted; the server certificate is not checked. Needed for RDS Postgres 15 and later, which by default refuses a connection without TLS. Leave `false` with the in-cluster Postgres, which has no TLS. Any value other than `true` or `false` stops the render | `false` |
| `aws.region` | AWS region for DynamoDB | `us-east-1` |
| `aws.dynamodbTable` | DynamoDB table name | `reposwarm-cache` |
| `secrets.apiBearerToken` | API authentication token | `""` |
| `secrets.githubToken` | GitHub PAT for worker | `""` |
| `secrets.anthropicApiKey` | Anthropic API key | `""` |
| `worker.useBedrock` | Use Bedrock instead of Anthropic | `"false"` |
| `ingress.enabled` | Enable Ingress resource | `false` |

### Upgrading an in-cluster Postgres

Read this before `helm upgrade` if your install uses the in-cluster Postgres (`postgres.enabled=true`, the default) and was made before `postgres.dataDir` existed. It does not concern an install with an external database (`postgres.enabled=false`, as the EKS template sets).

Before, Postgres kept its data in the mount point of its volume, `/var/lib/postgresql/data`. That cannot start on a new ext4 block volume (the default of the AWS EBS CSI driver): the volume has a `lost+found` folder at its root, and Postgres refuses a data directory that is not empty. So the default is now a folder below the mount point, `/var/lib/postgresql/data/pgdata`.

Your data is still in the mount point. With the new default, the Postgres pod **does not start**: its init container `data-dir-guard` finds the old database in the mount point, says so, and fails. The pod shows `Init:Error` or `Init:CrashLoopBackOff`, and `kubectl logs -n reposwarm reposwarm-postgres-0 -c data-dir-guard` prints what to set. Temporal has no database until you act, so no run can start. Nothing is deleted and nothing is written; the guard mounts the volume read-only. `helm upgrade` itself reports success unless you pass `--wait`.

To keep your database, set the old path in your values file, or pass it on every upgrade. If you deploy with Argo CD, Flux or Terraform, set it there: those never show the note that `helm upgrade` prints.

```bash
helm upgrade reposwarm . --namespace reposwarm --reuse-values \
  --set postgres.dataDir=/var/lib/postgresql/data
```

If you set it before the first upgrade, the Postgres pod restarts once, on the same data. If the pod is already stopped by the guard, run the same command and then delete the pod; a StatefulSet does not replace a pod that never became ready by itself:

```bash
kubectl delete pod -n reposwarm reposwarm-postgres-0
```

`helm upgrade --reuse-values` without the value stops earlier, with an error that names `postgres.dataDir`: that flag does not take new defaults from the chart. A plain `helm upgrade`, and one with `--reset-then-reuse-values`, take the new default and meet the guard.

The guard looks in the mount point for a `PG_VERSION` file or a `base` or `global` folder. It lets every other case start: a new volume (also one with `lost+found`), a database in the folder `postgres.dataDir` names, and the old path. For that reason `postgres.dataDir` may not start with a folder named `PG_VERSION`, `base` or `global`; such a value stops the render. The guard does not look at other folders: changing `postgres.dataDir` from one folder below the mount point to another still starts a new, empty database. To move to another folder on purpose, move the old database files out of the mount point first; if both places hold a database, the guard says so and stops.

To check where a running database is: `kubectl exec -n reposwarm reposwarm-postgres-0 -- psql -U temporal -c 'SHOW data_directory'`.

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
    alb.ingress.kubernetes.io/scheme: internal
    alb.ingress.kubernetes.io/target-type: ip
  hosts:
    - host: reposwarm.example.com
      paths:
        - path: /
          pathType: Prefix
          service: ui
  tls:
    - secretName: reposwarm-tls
      hosts:
        - reposwarm.example.com
```

Route every path to the UI. The browser calls `/v1` with no API token; the UI's `/v1` proxy adds it and passes the request to the API. A `/v1` path that points at `api` skips that proxy, and the web page then gets 401.

**The Ingress does not check the API token.** Everyone who can reach it can read all data, start investigation runs (which cost money), create API tokens and change settings. That is why the example uses `scheme: internal`: its load balancer can be reached only from inside the VPC, not from the internet. To let outside addresses in, use `internet-facing` together with `alb.ingress.kubernetes.io/inbound-cidrs` set to your own ranges (without it the AWS Load Balancer Controller allows `0.0.0.0/0`).

## Components

| Component | Default Replicas | Notes |
|-----------|-----------------|-------|
| Postgres | 1 (StatefulSet) | Disable for external RDS |
| Temporal | 1 | Workflow engine |
| Temporal UI | 1 | Dashboard |
| API | 2 | Node.js API server |
| Worker | 2 | Investigation worker. More than 1 needs a worker image at or after reposwarm a231bdf (see below) |
| UI | 2 | Next.js dashboard |

**Workers.** More than 1 worker pod needs a worker image at or after reposwarm a231bdf: since then every repo step of a run runs on the pod that holds its clone. The default `worker.image.tag: latest` is at or after it; if you pin an older tag, set `worker.replicas: 1`. Each worker pod has a `wait-for-temporal` init container that waits (up to 10 minutes) until `TEMPORAL_SERVER_URL` takes a connection, so the worker does not restart over and over while Temporal starts, and `worker.terminationGracePeriodSeconds` is 120 (Kubernetes default 30). On SIGTERM the worker stops taking work, gives steps in flight `WORKER_SHUTDOWN_GRACE_SECONDS` (default 30, at most 50), then cancels them and reports them back, so they run again on another worker. It exits within that grace plus 70 s, which fits in 120 s.

**Before you upgrade a worker from an image older than reposwarm a231bdf**, let open runs finish or stop them. Runs that are open while old workers are replaced by new ones fail (in a test on AWS, 6 of 6 such runs failed).

**A worker that is stopped hands its work back.** From reposwarm 62d2fdb on (`latest` is at or after it), a worker that gets SIGTERM stops taking work, lets steps in flight run for its grace time, then reports the rest back, so they run again on another worker after a short retry wait. A step that was cut off starts over there (the repo is cloned again). Deploys, scale-in and task restarts send SIGTERM first. A kill without SIGTERM (out of memory, a crash) or an older image still leaves each step it held waiting for its 15-minute timeout. Restarting when no run is open still saves repeated work.

Do not add a HorizontalPodAutoscaler for the worker: every scale-in stops a pod, and its steps start over on another pod.

## Uninstall

```bash
helm uninstall reposwarm -n reposwarm
kubectl delete namespace reposwarm
```
