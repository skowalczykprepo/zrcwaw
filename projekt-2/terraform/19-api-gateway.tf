# API Gateway (punkt 3) - jedyne wejscie do aplikacji z internetu.
#   /api/*            -> backend  (wymagany token Cognito)
#   GET /api/files/id -> backend  (bez tokena: <img src> nie wysyla naglowka Authorization)
#   wszystko inne     -> frontend
# Ruch idzie przez VPC Link do wewnetrznego ALB w prywatnej sieci. Frontend i API maja jeden adres,
# wiec przegladarka nie potrzebuje CORS.

resource "aws_apigatewayv2_vpc_link" "main" {
  name               = "${var.project_name}-vpc-link"
  security_group_ids = [aws_security_group.vpc_link.id]
  subnet_ids         = aws_subnet.app[*].id
}

resource "aws_apigatewayv2_api" "main" {
  name          = "${var.project_name}-api"
  protocol_type = "HTTP"
}

# ---------- integracje: po jednej na listener ALB ----------
resource "aws_apigatewayv2_integration" "backend" {
  api_id                 = aws_apigatewayv2_api.main.id
  integration_type       = "HTTP_PROXY"
  integration_method     = "ANY"
  connection_type        = "VPC_LINK"
  connection_id          = aws_apigatewayv2_vpc_link.main.id
  integration_uri        = aws_lb_listener.backend.arn
  payload_format_version = "1.0"
  timeout_milliseconds   = 30000
}

resource "aws_apigatewayv2_integration" "frontend" {
  api_id                 = aws_apigatewayv2_api.main.id
  integration_type       = "HTTP_PROXY"
  integration_method     = "ANY"
  connection_type        = "VPC_LINK"
  connection_id          = aws_apigatewayv2_vpc_link.main.id
  integration_uri        = aws_lb_listener.frontend.arn
  payload_format_version = "1.0"
  timeout_milliseconds   = 30000
}

# ---------- autoryzacja: token JWT z naszej puli Cognito ----------
# API Gateway sprawdza podpis, waznosc, issuer i audience (= klient aplikacji) zanim zapytanie
# dotrze do backendu; backend weryfikuje token jeszcze raz (obrona w glab).
resource "aws_apigatewayv2_authorizer" "cognito" {
  api_id           = aws_apigatewayv2_api.main.id
  name             = "cognito"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    audience = [aws_cognito_user_pool_client.frontend.id]
    issuer   = "https://cognito-idp.${var.aws_region}.amazonaws.com/${aws_cognito_user_pool.users.id}"
  }
}

# ---------- trasy ----------
resource "aws_apigatewayv2_route" "api" {
  api_id             = aws_apigatewayv2_api.main.id
  route_key          = "ANY /api/{proxy+}"
  target             = "integrations/${aws_apigatewayv2_integration.backend.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.cognito.id
}

resource "aws_apigatewayv2_route" "files" {
  api_id    = aws_apigatewayv2_api.main.id
  route_key = "GET /api/files/{id}"
  target    = "integrations/${aws_apigatewayv2_integration.backend.id}"
}

resource "aws_apigatewayv2_route" "frontend" {
  api_id    = aws_apigatewayv2_api.main.id
  route_key = "$default"
  target    = "integrations/${aws_apigatewayv2_integration.frontend.id}"
}

# ---------- etap: throttling + logi dostepowe ----------
resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/apigateway/${var.project_name}"
  retention_in_days = 7
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.main.id
  name        = "$default"
  auto_deploy = true

  # limit dla wszystkich tras: srednio rate zapytan/s, chwilowo do burst; nadmiar -> HTTP 429
  default_route_settings {
    throttling_rate_limit  = var.api_throttling_rate_limit
    throttling_burst_limit = var.api_throttling_burst_limit
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api.arn
    format = jsonencode({
      requestId         = "$context.requestId"
      ip                = "$context.identity.sourceIp"
      routeKey          = "$context.routeKey"
      path              = "$context.path"
      status            = "$context.status"
      integrationStatus = "$context.integrationStatus"
      latencyMs         = "$context.responseLatency"
      authorizerError   = "$context.authorizer.error"
      user              = "$context.authorizer.claims.email"
    })
  }
}
