output "app_url" {
  description = "Adres aplikacji - jedyne wejscie z internetu (API Gateway): frontend pod /, API pod /api/*"
  value       = aws_apigatewayv2_api.main.api_endpoint
}

output "alb_internal_dns" {
  description = "Wewnetrzny ALB - adres rozwiazuje sie na prywatne IP, z internetu niedostepny"
  value       = aws_lb.main.dns_name
}

output "backend_asg_name" {
  value = aws_autoscaling_group.backend.name
}

output "frontend_asg_name" {
  value = aws_autoscaling_group.frontend.name
}

output "ecr_backend_repository" {
  value = aws_ecr_repository.backend.repository_url
}

output "ecr_frontend_repository" {
  value = aws_ecr_repository.frontend.repository_url
}

output "s3_media_bucket" {
  value = data.aws_s3_bucket.media.bucket
}

output "rds_endpoint" {
  value = aws_db_instance.postgres.address
}

output "rds_identifier" {
  value = aws_db_instance.postgres.identifier
}

output "db_secret_arn" {
  description = "Sekret z danymi do bazy (Secrets Manager)"
  value       = aws_secretsmanager_secret.db.arn
}

output "input_bucket" {
  description = "Bucket wejsciowy plikow do przetwarzania (KMS, wersjonowanie, zdarzenia do EventBridge)"
  value       = data.aws_s3_bucket.input.bucket
}

output "results_bucket" {
  description = "Bucket na wyniki przetwarzania"
  value       = data.aws_s3_bucket.results.bucket
}

output "files_table" {
  description = "Tabela DynamoDB ze statusami plikow"
  value       = aws_dynamodb_table.files.name
}

output "kms_key_arn" {
  value = aws_kms_key.main.arn
}

output "cognito_user_pool_id" {
  value = aws_cognito_user_pool.users.id
}

output "cognito_client_id" {
  value = aws_cognito_user_pool_client.frontend.id
}

output "cloudwatch_dashboard" {
  value = "https://${var.aws_region}.console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards:name=${aws_cloudwatch_dashboard.main.dashboard_name}"
}
