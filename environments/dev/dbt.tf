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

  # Raw de prod, somente leitura: os recursos pertencem a environments/prod,
  # aqui so o nome e referenciado.
  dbt_prod_bucket       = "${local.prefix}-camara-prod-db"
  dbt_prod_raw_database = "${local.dbt_prod_bucket}-raw"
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
          "token.actions.githubusercontent.com:sub" = "repo:DamodaraBarbosa@107199898/camara-senado-data-transformation@1376544397:ref:refs/heads/develop"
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
        Sid    = "GlueReadProdRaw"
        Effect = "Allow"
        Action = [
          "glue:GetTable", "glue:GetTables",
          "glue:GetTableVersion", "glue:GetTableVersions",
          "glue:GetPartition", "glue:GetPartitions", "glue:BatchGetPartition"
        ]
        Resource = [
          "${local.dbt_glue_arn}:catalog",
          "${local.dbt_glue_arn}:database/${local.dbt_prod_raw_database}",
          "${local.dbt_glue_arn}:table/${local.dbt_prod_raw_database}/*"
        ]
      },
      {
        Sid      = "S3ProdBucketLocation"
        Effect   = "Allow"
        Action   = ["s3:GetBucketLocation"]
        Resource = ["arn:aws:s3:::${local.dbt_prod_bucket}"]
      },
      {
        Sid      = "S3ListProdRaw"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = ["arn:aws:s3:::${local.dbt_prod_bucket}"]
        Condition = {
          StringLike = { "s3:prefix" = ["raw/", "raw/*"] }
        }
      },
      {
        Sid      = "S3ReadProdRaw"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["arn:aws:s3:::${local.dbt_prod_bucket}/raw/*"]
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

# Slim CI: role assumed by the dbt build job of pull requests in the dbt repo.
# Separate from the deploy role because PR code runs before review: it reads the
# dev and prod raw tables, but only writes to throwaway "<bucket>-ci-pr-<n>"
# databases and to the dbt/ci/ prefix.

locals {
  dbt_ci_database_prefix = "${local.dbt_bucket}-ci-pr-"
  dbt_read_databases = concat(
    [for db in local.dbt_databases : db if db != "${local.dbt_bucket}-raw"],
    [local.dbt_prod_raw_database]
  )
}

resource "aws_iam_role" "dbt_ci" {
  name = "${local.prefix}_dbt_ci_${local.environment}"

  # The dbt repo is public: exact sub, bound to the "ci" GitHub Environment,
  # which requires a reviewer before the job gets a token.
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = data.aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:DamodaraBarbosa@107199898/camara-senado-data-transformation@1376544397:environment:ci"
        }
      }
    }]
  })

  tags = var.tags
}

# No tags: the CI role that applies this has no iam:TagPolicy.
resource "aws_iam_policy" "dbt_ci" {
  name = "${local.prefix}-dbt-ci-${local.environment}"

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
        Sid    = "GlueReadDevAndProdRaw"
        Effect = "Allow"
        Action = [
          "glue:GetTable", "glue:GetTables",
          "glue:GetTableVersion", "glue:GetTableVersions",
          "glue:GetPartition", "glue:GetPartitions", "glue:BatchGetPartition"
        ]
        Resource = concat(
          ["${local.dbt_glue_arn}:catalog"],
          [for db in local.dbt_read_databases : "${local.dbt_glue_arn}:database/${db}"],
          [for db in local.dbt_read_databases : "${local.dbt_glue_arn}:table/${db}/*"]
        )
      },
      {
        # DeleteDatabase is also authorized against the database's tables and
        # user defined functions.
        Sid    = "GlueCiDatabases"
        Effect = "Allow"
        Action = [
          "glue:CreateDatabase", "glue:DeleteDatabase",
          "glue:GetTable", "glue:GetTables",
          "glue:CreateTable", "glue:UpdateTable", "glue:DeleteTable",
          "glue:GetTableVersion", "glue:GetTableVersions",
          "glue:DeleteTableVersion", "glue:BatchDeleteTableVersion",
          "glue:GetPartition", "glue:GetPartitions", "glue:BatchGetPartition",
          "glue:CreatePartition", "glue:BatchCreatePartition", "glue:UpdatePartition",
          "glue:DeletePartition", "glue:BatchDeletePartition",
          "glue:GetUserDefinedFunction", "glue:GetUserDefinedFunctions",
          "glue:DeleteUserDefinedFunction"
        ]
        Resource = [
          "${local.dbt_glue_arn}:catalog",
          "${local.dbt_glue_arn}:database/${local.dbt_ci_database_prefix}*",
          "${local.dbt_glue_arn}:table/${local.dbt_ci_database_prefix}*/*",
          "${local.dbt_glue_arn}:userDefinedFunction/${local.dbt_ci_database_prefix}*/*"
        ]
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
        Sid      = "S3ReadDevTables"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["arn:aws:s3:::${local.dbt_bucket}/dbt/*"]
      },
      {
        Sid      = "S3ProdBucketLocation"
        Effect   = "Allow"
        Action   = ["s3:GetBucketLocation"]
        Resource = ["arn:aws:s3:::${local.dbt_prod_bucket}"]
      },
      {
        Sid      = "S3ListProdRaw"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = ["arn:aws:s3:::${local.dbt_prod_bucket}"]
        Condition = {
          StringLike = { "s3:prefix" = ["raw/", "raw/*"] }
        }
      },
      {
        Sid      = "S3ReadProdRaw"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["arn:aws:s3:::${local.dbt_prod_bucket}/raw/*"]
      },
      {
        Sid    = "S3WriteCiAndResults"
        Effect = "Allow"
        Action = [
          "s3:GetObject", "s3:PutObject", "s3:DeleteObject",
          "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"
        ]
        Resource = [
          "arn:aws:s3:::${local.dbt_bucket}/dbt/ci/*",
          "arn:aws:s3:::${local.dbt_bucket}/athena-results/*"
        ]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "dbt_ci" {
  role       = aws_iam_role.dbt_ci.name
  policy_arn = aws_iam_policy.dbt_ci.arn
}

# Safety net: the CI job deletes its own files; this removes what a cancelled or
# crashed run leaves behind.
resource "aws_s3_bucket_lifecycle_configuration" "dbt_ci" {
  bucket = aws_s3_bucket.catalog[local.dbt_bucket].id

  rule {
    id     = "expire-dbt-ci"
    status = "Enabled"

    filter {
      prefix = "dbt/ci/"
    }

    expiration {
      days = 7
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  # Resultados de consulta do Power BI (bi.tf). Fica aqui porque o S3 aceita uma
  # unica configuracao de ciclo de vida por bucket.
  rule {
    id     = "expire-bi-athena-results"
    status = "Enabled"

    filter {
      prefix = local.bi_results_prefix
    }

    expiration {
      days = 7
    }
  }
}

# ---------------------------------------------------------------------------
# dbt no ECS: ultima task das DAGs de ingestao (camara-senado-data-ingestion,
# airflow/dags/camera_ingestion_dag.py). Roda no cluster da ingestao, com imagem
# propria publicada pelo job deploy de camara-senado-data-transformation.
# Nao roda dentro do Airflow porque o host tem 913 MB de RAM e ja usa swap.
# ---------------------------------------------------------------------------
resource "aws_ecr_repository" "dbt" {
  name                 = lower("${local.prefix}-dbt-${local.environment}")
  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = var.tags
}

resource "aws_ecr_lifecycle_policy" "dbt" {
  repository = aws_ecr_repository.dbt.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep only the 5 most recent images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 5
      }
      action = { type = "expire" }
    }]
  })
}

# Push separado da policy aws_iam_policy.dbt: aquela tambem e anexada ao role da
# task, que nao pode sobrescrever a propria imagem.
# Sem tags: o role de CI que aplica isto nao tem iam:TagPolicy.
resource "aws_iam_policy" "dbt_ecr_push" {
  name = "${local.prefix}-dbt-ecr-push-${local.environment}"

  lifecycle {
    create_before_destroy = true
  }

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = ["*"]
      },
      {
        Sid    = "EcrPush"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer", "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage"
        ]
        Resource = [aws_ecr_repository.dbt.arn]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "dbt_ecr_push" {
  role       = aws_iam_role.dbt.name
  policy_arn = aws_iam_policy.dbt_ecr_push.arn
}

# Role da task, separado do role OIDC do deploy, com a mesma policy de dados.
resource "aws_iam_role" "dbt_task" {
  name = "${local.prefix}_dbt_task_${local.environment}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "dbt_task" {
  role       = aws_iam_role.dbt_task.name
  policy_arn = aws_iam_policy.dbt.arn
}

# 30 dias cobrem quatro execucoes semanais, como nos logs da ingestao de prod.
resource "aws_cloudwatch_log_group" "dbt" {
  name              = "/ecs/${local.prefix}-dbt-task-${local.environment}"
  retention_in_days = 30
  tags              = var.tags
}

resource "aws_ecs_task_definition" "dbt" {
  family                   = "${local.prefix}-dbt-task-${local.environment}"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "1024"
  memory                   = "2048"
  execution_role_arn       = aws_iam_role.ecs_task_execution_role.arn
  task_role_arn            = aws_iam_role.dbt_task.arn

  container_definitions = jsonencode([
    {
      name      = "dbt-container"
      image     = "${aws_ecr_repository.dbt.repository_url}:latest"
      essential = true

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.dbt.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "ecs"
        }
      }

      # Lidas pelo profiles.yml da imagem. O comando vem do EcsRunTaskOperator.
      environment = [
        { name = "DBT_DEFAULT_TARGET", value = local.environment },
        { name = "${upper(local.environment)}_BUCKET", value = local.dbt_bucket },
        { name = "${upper(local.environment)}_REGION", value = var.aws_region },
        { name = "${upper(local.environment)}_WORKGROUP", value = aws_athena_workgroup.dbt.name }
      ]
    }
  ])

  tags = var.tags
}
