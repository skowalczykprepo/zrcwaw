# Monitoring: czas odpowiedzi backendu (ALB), alarmy z powiadomieniem e-mail, dashboard.

# Temat SNS + subskrypcja e-mail. UWAGA: po pierwszym apply AWS wysle mail
# "Subscription Confirmation" - trzeba kliknac link, inaczej powiadomienia nie dojda.
resource "aws_sns_topic" "alerts" {
  name = "${var.project_name}-alerts"
}

# Subskrypcja e-mail do tematu SNS. Po pierwszym apply AWS wysle mail
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# Alarm: sredni czas odpowiedzi endpointow backendu (mierzony przez ALB) > prog przez 1 minute.
# Wywolanie GET /api/messages?slow=true kilkanascie razy powinno go uruchomic.
resource "aws_cloudwatch_metric_alarm" "backend_response_time" {
  alarm_name          = "${var.project_name}-backend-slow-responses"
  alarm_description   = "Sredni czas odpowiedzi API przekroczyl ${var.response_time_threshold_seconds}s"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 1
  threshold           = var.response_time_threshold_seconds
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = aws_lb.main.arn_suffix
    TargetGroup  = aws_lb_target_group.backend.arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

# Dodatkowy alarm: bledy 5xx z backendu (przydatny przy debugowaniu wdrozenia).
resource "aws_cloudwatch_metric_alarm" "backend_5xx" {
  alarm_name          = "${var.project_name}-backend-5xx"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_Target_5XX_Count"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 5
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    LoadBalancer = aws_lb.main.arn_suffix
    TargetGroup  = aws_lb_target_group.backend.arn_suffix
  }

  alarm_actions = [aws_sns_topic.alerts.arn]
}

# Dashboard: API Gateway, ALB (backend) i Auto Scaling backendu.
locals {
  backend_tg_dims = ["LoadBalancer", aws_lb.main.arn_suffix, "TargetGroup", aws_lb_target_group.backend.arn_suffix]
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.project_name}-dashboard"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 12
        height = 6
        properties = {
          title  = "API Gateway: zapytania i bledy"
          region = var.aws_region
          stat   = "Sum"
          period = 60
          metrics = [
            ["AWS/ApiGateway", "Count", "ApiId", aws_apigatewayv2_api.main.id, "Stage", "$default"],
            ["AWS/ApiGateway", "4xx", "ApiId", aws_apigatewayv2_api.main.id, "Stage", "$default"],
            ["AWS/ApiGateway", "5xx", "ApiId", aws_apigatewayv2_api.main.id, "Stage", "$default"]
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 0
        width  = 12
        height = 6
        properties = {
          title   = "Czas odpowiedzi backendu (s)"
          region  = var.aws_region
          stat    = "Average"
          period  = 60
          metrics = [concat(["AWS/ApplicationELB", "TargetResponseTime"], local.backend_tg_dims)]
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 6
        width  = 12
        height = 6
        properties = {
          title  = "Backend: srednie CPU instancji (%)"
          region = var.aws_region
          stat   = "Average"
          period = 60
          metrics = [
            ["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", aws_autoscaling_group.backend.name]
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 6
        width  = 12
        height = 6
        properties = {
          title  = "Backend: liczba instancji (ASG) i zdrowe cele ALB"
          region = var.aws_region
          stat   = "Average"
          period = 60
          metrics = [
            ["AWS/AutoScaling", "GroupDesiredCapacity", "AutoScalingGroupName", aws_autoscaling_group.backend.name],
            ["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", aws_autoscaling_group.backend.name],
            concat(["AWS/ApplicationELB", "HealthyHostCount"], local.backend_tg_dims)
          ]
        }
      }
    ]
  })
}
