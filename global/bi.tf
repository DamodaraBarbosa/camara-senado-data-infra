# Power BI: attaches the per-environment Athena policies (created by CI in
# environments/<env>/bi.tf) and creates the role for the On-premises Data
# Gateway. Apply only after dev and prod have been applied.

data "aws_caller_identity" "current" {}

locals {
  bi_policy_arns = {
    for env in ["dev", "prod"] :
    env => "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/${local.prefix}-bi-athena-${env}"
  }
}

resource "aws_iam_group_policy_attachment" "bi_athena" {
  for_each   = local.bi_policy_arns
  group      = aws_iam_group.groups["bi_users"].name
  policy_arn = each.value
}

# A instancia EC2 Windows ainda nao existe; so o role e o instance profile.
resource "aws_iam_role" "bi_gateway" {
  name = "${local.prefix}_bi_gateway_prod"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = merge(var.tags, { environment = "prod" })
}

resource "aws_iam_instance_profile" "bi_gateway" {
  name = aws_iam_role.bi_gateway.name
  role = aws_iam_role.bi_gateway.name
  tags = merge(var.tags, { environment = "prod" })
}

resource "aws_iam_role_policy_attachment" "bi_gateway_athena" {
  role       = aws_iam_role.bi_gateway.name
  policy_arn = local.bi_policy_arns["prod"]
}
