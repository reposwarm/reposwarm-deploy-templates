# --------------------------------------------------
# Helm Release for RepoSwarm
# --------------------------------------------------

resource "helm_release" "reposwarm" {
  name      = "reposwarm"
  namespace = "reposwarm"
  chart     = var.helm_chart_path
  version   = "0.1.1"

  create_namespace = true

  set = [
    # Core configuration
    {
      name  = "aws.region"
      value = var.aws_region
    },
    {
      name  = "aws.dynamodbTable"
      value = aws_dynamodb_table.cache.name
    },
    # RDS configuration for Temporal
    {
      name  = "temporal.postgres.host"
      value = split(":", aws_db_instance.temporal.endpoint)[0]
    },
    {
      name  = "temporal.postgres.port"
      value = "5432"
    },
    {
      name  = "temporal.postgres.user"
      value = "temporal"
    },
    # RDS Postgres 16 refuses a connection without TLS (rds.force_ssl).
    # This turns TLS on; the server certificate is not checked.
    {
      name  = "temporal.postgres.tls"
      value = "true"
    },
    # Use external RDS — disable in-cluster postgres
    {
      name  = "postgres.enabled"
      value = "false"
    },
    # IRSA annotations
    {
      name  = "api.serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
      value = aws_iam_role.api_irsa.arn
    },
    {
      name  = "worker.serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
      value = aws_iam_role.worker_irsa.arn
    },
    {
      name  = "worker.useBedrock"
      value = tostring(var.use_bedrock)
    },
  ]

  set_sensitive = [
    {
      name  = "temporal.postgres.password"
      value = random_password.rds_password.result
    },
    # Secrets
    {
      name  = "secrets.apiBearerToken"
      value = var.api_bearer_token
    },
    {
      name  = "secrets.githubToken"
      value = var.github_token
    },
    {
      name  = "secrets.gitlabToken"
      value = var.gitlab_token
    },
    {
      name  = "secrets.anthropicApiKey"
      value = var.anthropic_api_key
    },
  ]

  depends_on = [
    aws_eks_node_group.main,
    aws_dynamodb_table.cache,
    aws_db_instance.temporal,
  ]
}
