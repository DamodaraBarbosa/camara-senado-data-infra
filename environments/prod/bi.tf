# Read-only Athena access for Power BI: dedicated workgroup and managed policy.
# The policy is attached to the bi_users group and to the gateway role in
# global/bi.tf, because the CI role can do neither.

locals {
  bi_bucket         = "${local.prefix}-camara-${local.environment}-db"
  bi_marts_database = "${local.bi_bucket}-marts"
  bi_marts_prefix   = "dbt/${local.bi_marts_database}/"
  bi_results_prefix = "athena-results/bi/"
  bi_glue_arn       = "arn:aws:glue:${var.aws_region}:${data.aws_caller_identity.current.account_id}"
  bi_athena_arn     = "arn:aws:athena:${var.aws_region}:${data.aws_caller_identity.current.account_id}"
}

# Impositivo: o DSN do cliente nao escolhe local de saida nem criptografia.
resource "aws_athena_workgroup" "bi" {
  name = "${local.prefix}-bi-${local.environment}"

  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true

    # 1 GB: o marts inteiro tinha ~71 MB em 2026-12-29.
    bytes_scanned_cutoff_per_query = pow(1024, 3)

    engine_version {
      selected_engine_version = "Athena engine version 3"
    }

    result_configuration {
      output_location = "s3://${local.bi_bucket}/${local.bi_results_prefix}"

      encryption_configuration {
        encryption_option = "SSE_S3"
      }
    }
  }

  tags = var.tags
}

# Sem tags: o role de CI que aplica isto nao tem iam:TagPolicy.
resource "aws_iam_policy" "bi_athena" {
  name = "${local.prefix}-bi-athena-${local.environment}"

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
        Resource = [aws_athena_workgroup.bi.arn]
      },
      {
        Sid    = "AthenaMetadata"
        Effect = "Allow"
        Action = [
          "athena:GetDataCatalog", "athena:GetDatabase", "athena:ListDatabases",
          "athena:GetTableMetadata", "athena:ListTableMetadata"
        ]
        Resource = ["${local.bi_athena_arn}:datacatalog/AwsDataCatalog"]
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
          "${local.bi_glue_arn}:catalog",
          "${local.bi_glue_arn}:database/*"
        ]
      },
      {
        Sid    = "GlueReadMarts"
        Effect = "Allow"
        Action = [
          "glue:GetTable", "glue:GetTables",
          "glue:GetPartition", "glue:GetPartitions", "glue:BatchGetPartition"
        ]
        Resource = [
          "${local.bi_glue_arn}:catalog",
          "${local.bi_glue_arn}:database/${local.bi_marts_database}",
          "${local.bi_glue_arn}:table/${local.bi_marts_database}/*"
        ]
      },
      {
        Sid      = "S3BucketLocation"
        Effect   = "Allow"
        Action   = ["s3:GetBucketLocation", "s3:ListBucketMultipartUploads"]
        Resource = ["arn:aws:s3:::${local.bi_bucket}"]
      },
      {
        Sid      = "S3ListMartsAndResults"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = ["arn:aws:s3:::${local.bi_bucket}"]
        Condition = {
          StringLike = {
            "s3:prefix" = ["${local.bi_marts_prefix}*", "${local.bi_results_prefix}*"]
          }
        }
      },
      {
        Sid      = "S3ReadMarts"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["arn:aws:s3:::${local.bi_bucket}/${local.bi_marts_prefix}*"]
      },
      {
        Sid    = "S3ReadWriteResults"
        Effect = "Allow"
        Action = [
          "s3:GetObject", "s3:PutObject",
          "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"
        ]
        Resource = ["arn:aws:s3:::${local.bi_bucket}/${local.bi_results_prefix}*"]
      }
    ]
  })
}
