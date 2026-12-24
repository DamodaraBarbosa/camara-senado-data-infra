# ---------------------------------------------------------------------------
# Alarme diario de bytes lidos no Athena
#
# Em 2026-12-23 cerca de 870 GB foram lidos em um dia e nada avisou. O limite por
# query nao pega esse caso, que sao milhares de queries medias; o alarme soma o
# dia por workgroup. Um build completo le ~46 GB.
#
# Fica em prod porque o topico SNS de alertas vive aqui e os workgroups sao da
# mesma conta.
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_metric_alarm" "athena_daily_scan" {
    for_each = toset([
        "primary",
        "${local.prefix}-dbt-dev",
        "${local.prefix}-dbt-prod",
    ])

    alarm_name          = "${local.prefix}-athena-daily-scan-${each.value}"
    alarm_description   = "Mais de 100 GB lidos em 24h no workgroup ${each.value}."
    namespace           = "AWS/Athena"
    metric_name         = "ProcessedBytes"
    statistic           = "Sum"
    comparison_operator = "GreaterThanThreshold"
    threshold           = 100 * pow(1024, 3)
    period              = 86400
    evaluation_periods  = 1
    treat_missing_data  = "notBreaching"

    dimensions = {
        WorkGroup = each.value
    }

    alarm_actions = [aws_sns_topic.alerts.arn]

    tags = var.tags
}
