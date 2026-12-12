# Wewnetrzny Application Load Balancer (punkt 3) - jeden ALB, dwa listenery:
#   :80   -> target group frontendu (ASG frontendu)
#   :8080 -> target group backendu  (ASG backendu)
# O tym, ktora sciezka trafia do ktorego listenera, decyduje API Gateway; ALB rozklada ruch na instancje.
# internal = true -> adres DNS wskazuje prywatne IP, z internetu ALB jest nieosiagalny.

resource "aws_lb" "main" {
  name               = "${var.project_name}-alb"
  internal           = true
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.app[*].id
}

# ---------- backend ----------
# target_type = "instance": ASG sam dopisuje i usuwa instancje z tej grupy
resource "aws_lb_target_group" "backend" {
  name                 = "${var.project_name}-backend"
  port                 = 8080
  protocol             = "HTTP"
  target_type          = "instance"
  vpc_id               = aws_vpc.main.id
  deregistration_delay = 30

  health_check {
    path                = "/actuator/health"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "backend" {
  load_balancer_arn = aws_lb.main.arn
  port              = 8080
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.backend.arn
  }
}

# ---------- frontend ----------
resource "aws_lb_target_group" "frontend" {
  name                 = "${var.project_name}-frontend"
  port                 = 3000
  protocol             = "HTTP"
  target_type          = "instance"
  vpc_id               = aws_vpc.main.id
  deregistration_delay = 30

  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "frontend" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.frontend.arn
  }
}
