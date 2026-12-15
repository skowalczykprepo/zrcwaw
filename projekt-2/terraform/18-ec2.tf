# Uruchomienie aplikacji na EC2 (punkt 2): Launch Template + Auto Scaling Group dla kazdego modulu.
#   frontend: osobna instancja (ASG 1/1/1 - przy awarii ASG sam stawia nowa)
#   backend:  2-4 instancje, skalowanie wedlug sredniego uzycia CPU
# Aplikacja dziala w tych samych kontenerach Dockera co w Projekcie 1 - user data instaluje Dockera,
# pobiera obraz z ECR i uruchamia kontener. Logi kontenerow trafiaja do CloudWatch Logs.

resource "aws_cloudwatch_log_group" "backend" {
  name              = "/ec2/${var.project_name}-backend"
  retention_in_days = 7
}

resource "aws_cloudwatch_log_group" "frontend" {
  name              = "/ec2/${var.project_name}-frontend"
  retention_in_days = 7
}

# replace(..., "\r", "") - gdyby git na Windows zamienil konce linii w szablonie na CRLF,
# bash na instancji nie wykonalby skryptu
locals {
  ecr_registry = split("/", aws_ecr_repository.backend.repository_url)[0]
  app_url      = aws_apigatewayv2_api.main.api_endpoint
  ami_id       = data.aws_ssm_parameter.al2023.insecure_value
}

# ---------- backend ----------
resource "aws_launch_template" "backend" {
  name                   = "${var.project_name}-backend"
  image_id               = local.ami_id
  instance_type          = var.instance_type
  vpc_security_group_ids = [aws_security_group.backend.id]
  update_default_version = true

  iam_instance_profile {
    name = data.aws_iam_instance_profile.lab.name
  }

  # metryki CPU co 1 minute (zamiast 5) - szybsza reakcja skalowania
  monitoring {
    enabled = true
  }

  # IMDSv2; hop limit 2, zeby kontener Dockera mogl pobrac poswiadczenia roli instancji (S3)
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  user_data = base64encode(replace(templatefile("${path.module}/user-data/backend.sh.tftpl", {
    region         = var.aws_region
    registry       = local.ecr_registry
    image          = "${aws_ecr_repository.backend.repository_url}:${var.image_tag}"
    log_group      = aws_cloudwatch_log_group.backend.name
    secret_arn     = aws_secretsmanager_secret.db.arn
    db_url         = "jdbc:postgresql://${aws_db_instance.postgres.address}:5432/${aws_db_instance.postgres.db_name}"
    db_username    = var.db_username
    user_pool_id   = aws_cognito_user_pool.users.id
    client_id      = aws_cognito_user_pool_client.frontend.id
    media_bucket   = data.aws_s3_bucket.media.bucket
    allowed_origin = local.app_url
    input_bucket   = data.aws_s3_bucket.input.bucket
    results_bucket = data.aws_s3_bucket.results.bucket
    files_table    = aws_dynamodb_table.files.name
  }), "\r", ""))

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name    = "${var.project_name}-backend"
      Project = var.project_name
    }
  }
}

resource "aws_autoscaling_group" "backend" {
  name                = "${var.project_name}-backend"
  min_size            = var.backend_min_size
  max_size            = var.backend_max_size
  desired_capacity    = var.backend_min_size
  vpc_zone_identifier = aws_subnet.app[*].id
  target_group_arns   = [aws_lb_target_group.backend.arn]

  # instancja, ktorej ALB nie uznaje za zdrowa, jest wymieniana; 10 min na instalacje Dockera i start aplikacji
  health_check_type         = "ELB"
  health_check_grace_period = 600
  force_delete              = true
  wait_for_capacity_timeout = "0"

  enabled_metrics = ["GroupDesiredCapacity", "GroupInServiceInstances"]

  launch_template {
    id      = aws_launch_template.backend.id
    version = aws_launch_template.backend.latest_version
  }

  # zmiana Launch Template (np. user data) -> instancje wymieniane po kolei, bez przerwy w dzialaniu
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.project_name}-backend"
    propagate_at_launch = true
  }

  # liczbe instancji zmienia polityka skalowania - Terraform ma jej nie cofac
  lifecycle {
    ignore_changes = [desired_capacity]
  }

  # instancje potrzebuja przy starcie wyjscia przez NAT i gotowego sekretu
  depends_on = [
    aws_route_table_association.app,
    aws_vpc_endpoint.s3,
    aws_secretsmanager_secret_version.db,
  ]
}

# Target tracking: ASG sam dodaje/usuwa instancje, zeby srednie CPU backendu bylo blisko celu.
resource "aws_autoscaling_policy" "backend_cpu" {
  name                      = "${var.project_name}-backend-cpu"
  autoscaling_group_name    = aws_autoscaling_group.backend.name
  policy_type               = "TargetTrackingScaling"
  estimated_instance_warmup = 300

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = var.backend_cpu_target
  }
}

# ---------- frontend ----------
resource "aws_launch_template" "frontend" {
  name                   = "${var.project_name}-frontend"
  image_id               = local.ami_id
  instance_type          = var.instance_type
  vpc_security_group_ids = [aws_security_group.frontend.id]
  update_default_version = true

  iam_instance_profile {
    name = data.aws_iam_instance_profile.lab.name
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  user_data = base64encode(replace(templatefile("${path.module}/user-data/frontend.sh.tftpl", {
    region       = var.aws_region
    registry     = local.ecr_registry
    image        = "${aws_ecr_repository.frontend.repository_url}:${var.image_tag}"
    log_group    = aws_cloudwatch_log_group.frontend.name
    user_pool_id = aws_cognito_user_pool.users.id
    client_id    = aws_cognito_user_pool_client.frontend.id
  }), "\r", ""))

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name    = "${var.project_name}-frontend"
      Project = var.project_name
    }
  }
}

resource "aws_autoscaling_group" "frontend" {
  name                = "${var.project_name}-frontend"
  min_size            = 1
  max_size            = 1
  desired_capacity    = 1
  vpc_zone_identifier = aws_subnet.app[*].id
  target_group_arns   = [aws_lb_target_group.frontend.arn]

  health_check_type         = "ELB"
  health_check_grace_period = 600
  force_delete              = true
  wait_for_capacity_timeout = "0"

  launch_template {
    id      = aws_launch_template.frontend.id
    version = aws_launch_template.frontend.latest_version
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 0
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.project_name}-frontend"
    propagate_at_launch = true
  }

  depends_on = [
    aws_route_table_association.app,
    aws_vpc_endpoint.s3,
  ]
}
