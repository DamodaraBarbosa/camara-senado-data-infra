# Athena workgroup and least-privilege OIDC role for the deploy job of
# camara-senado-data-transformation (dbt).
#
# Nao reutiliza github_actions_ci: aquele role tem PowerUserAccess, e o dbt so
# precisa de Athena, das tabelas dos databases da camara e de tres prefixos S3.

locals {
  dbt_bucket     = "${local.prefix}-camara-${local.environment}-db"
  dbt_glue_arn   = "arn:aws:glue:${var.aws_region}:${data.aws_caller_identity.current.account_id}"
  dbt_athena_arn = "arn:aws:athena:${var.aws_region}:${data.aws_caller_identity.current.account_id}"
  dbt_databases  = [for schema in var.schema_names : "${local.dbt_bucket}-${schema}"]
}

# Sem enforce: o profile do dbt define s3_staging_dir e s3_data_dir, e um
# workgroup impositivo sobrescreveria o local das tabelas materializadas.
resource "aws_athena_workgroup" "dbt" {
  name = "${local.prefix}-dbt-${local.environment}"

  configuration {
    enforce_workgroup_configuration    = false
    publish_cloudwatch_metrics_enabled = true

    # Cancela a query que passar de 50 GB. Vale mesmo sem enforce, que so trata
    # das configuracoes do cliente. A maior query do dbt lia ~24 GB em
    # 2026-12-24 e cresce a cada ingestao: rever se o build passar a ser cancelado.
    bytes_scanned_cutoff_per_query = 50 * pow(1024, 3)

    engine_version {
      selected_engine_version = "Athena engine version 3"
    }

    result_configuration {
      output_location = "s3://${local.dbt_bucket}/athena-results/"
    }
  }

  tags = var.tags
}

resource "aws_iam_role" "dbt" {
  name = "${local.prefix}_dbt_${local.environment}"

  # O repo dbt e publico: sub exato, sem wildcard e sem pull_request.
  # O repo usa o subject imutavel do GitHub (IDs de owner e repo no claim),
  # diferente dos repos infra e ingestion, criados antes.
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = data.aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:DamodaraBarbosa@107199898/camara-senado-data-transformation@1376544397:ref:refs/heads/main"
        }
      }
    }]
  })

  tags = var.tags
}

# Sem tags: o role de CI que aplica isto nao tem iam:TagPolicy.
resource "aws_iam_policy" "dbt" {
  name = "${local.prefix}-dbt-${local.environment}"

  lifecycle {
    create_before_destroy = true
  }

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AthenaQueries"
        Effect = "Allow"
        Action = [
          "athena:StartQueryExecution", "athena:StopQueryExecution",
          "athena:GetQueryExecution", "athena:BatchGetQueryExecution",
          "athena:GetQueryResults", "athena:GetQueryResultsStream",
          "athena:ListQueryExecutions", "athena:GetWorkGroup"
        ]
        Resource = [aws_athena_workgroup.dbt.arn]
      },
      {
        Sid    = "AthenaMetadata"
        Effect = "Allow"
        Action = [
          "athena:GetDataCatalog", "athena:GetDatabase", "athena:ListDatabases",
          "athena:GetTableMetadata", "athena:ListTableMetadata"
        ]
        Resource = ["${local.dbt_athena_arn}:datacatalog/AwsDataCatalog"]
      },
      {
        Sid      = "AthenaList"
        Effect   = "Allow"
        Action   = ["athena:ListDataCatalogs", "athena:ListWorkGroups"]
        Resource = ["*"]
      },
      {
        Sid    = "GlueListDatabases"
        Effect = "Allow"
        Action = ["glue:GetDatabase", "glue:GetDatabases"]
        Resource = [
          "${local.dbt_glue_arn}:catalog",
          "${local.dbt_glue_arn}:database/*"
        ]
      },
      {
        Sid    = "GlueProjectTables"
        Effect = "Allow"
        Action = [
          "glue:GetTable", "glue:GetTables",
          "glue:CreateTable", "glue:UpdateTable", "glue:DeleteTable",
          "glue:GetTableVersion", "glue:GetTableVersions",
          "glue:DeleteTableVersion", "glue:BatchDeleteTableVersion",
          "glue:GetPartition", "glue:GetPartitions", "glue:BatchGetPartition",
          "glue:CreatePartition", "glue:BatchCreatePartition", "glue:UpdatePartition",
          "glue:DeletePartition", "glue:BatchDeletePartition"
        ]
        Resource = concat(
          ["${local.dbt_glue_arn}:catalog"],
          [for db in local.dbt_databases : "${local.dbt_glue_arn}:database/${db}"],
          [for db in local.dbt_databases : "${local.dbt_glue_arn}:table/${db}/*"]
        )
      },
      {
        Sid    = "S3Bucket"
        Effect = "Allow"
        Action = [
          "s3:ListBucket", "s3:GetBucketLocation", "s3:ListBucketMultipartUploads"
        ]
        Resource = ["arn:aws:s3:::${local.dbt_bucket}"]
      },
      {
        Sid      = "S3ReadRaw"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["arn:aws:s3:::${local.dbt_bucket}/raw/*"]
      },
      {
        Sid    = "S3WriteDbtAndResults"
        Effect = "Allow"
        Action = [
          "s3:GetObject", "s3:PutObject", "s3:DeleteObject",
          "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"
        ]
        Resource = [
          "arn:aws:s3:::${local.dbt_bucket}/dbt/*",
          "arn:aws:s3:::${local.dbt_bucket}/athena-results/*"
        ]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "dbt" {
  role       = aws_iam_role.dbt.name
  policy_arn = aws_iam_policy.dbt.arn
}
