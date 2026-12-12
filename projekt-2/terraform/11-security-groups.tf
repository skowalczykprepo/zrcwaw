# Grupy bezpieczenstwa - lancuch, w ktorym kazda warstwa przyjmuje ruch tylko od poprzedniej:
#   API Gateway (VPC Link) -> ALB (80, 8080) -> frontend (3000) / backend (8080) -> RDS (5432)
# Zadna grupa nie przyjmuje ruchu z internetu (0.0.0.0/0).

resource "aws_security_group" "vpc_link" {
  name        = "${var.project_name}-vpc-link"
  description = "Interfejsy VPC Link API Gateway"
  vpc_id      = aws_vpc.main.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }
}

resource "aws_security_group" "alb" {
  name        = "${var.project_name}-alb"
  description = "Wewnetrzny ALB - ruch tylko z VPC Link"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "frontend"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.vpc_link.id]
  }

  ingress {
    description     = "backend"
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.vpc_link.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }
}

resource "aws_security_group" "frontend" {
  name        = "${var.project_name}-frontend"
  description = "Instancje frontendu - ruch tylko z ALB"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 3000
    to_port         = 3000
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  # wyjscie przez NAT: instalacja Dockera, obrazy z ECR, logi CloudWatch
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "backend" {
  name        = "${var.project_name}-backend"
  description = "Instancje backendu - ruch tylko z ALB"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  # wyjscie: RDS, a przez NAT - ECR, Secrets Manager, klucze Cognito, S3, CloudWatch
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "rds" {
  name        = "${var.project_name}-rds"
  description = "PostgreSQL tylko z instancji backendu"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.backend.id]
  }
}
