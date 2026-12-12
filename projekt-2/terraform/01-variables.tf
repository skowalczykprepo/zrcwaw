variable "aws_region" {
  description = "Region AWS (Learner Lab obsluguje us-east-1 i us-west-2)"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefiks nazw zasobow"
  type        = string
  default     = "zrcwaw-chat"
}

variable "image_tag" {
  description = "Tag obrazow Dockera w ECR, ktore uruchamiaja instancje EC2"
  type        = string
  default     = "latest"
}

variable "db_username" {
  description = "Uzytkownik bazy RDS (haslo generuje Terraform i trzyma w Secrets Manager)"
  type        = string
  default     = "chat"
}

variable "alert_email" {
  description = "Adres e-mail, na ktory CloudWatch (przez SNS) wysyla powiadomienia o alarmach"
  type        = string
}

variable "response_time_threshold_seconds" {
  description = "Prog alarmu: sredni czas odpowiedzi backendu (sekundy)"
  type        = number
  default     = 2
}

# ---------- siec ----------

variable "vpc_cidr" {
  description = "Zakres adresow wlasnego VPC"
  type        = string
  default     = "10.0.0.0/16"
}

# ---------- EC2 / Auto Scaling ----------

variable "instance_type" {
  description = "Typ instancji EC2 dla frontendu i backendu"
  type        = string
  default     = "t3.micro"
}

variable "backend_min_size" {
  description = "Minimalna liczba instancji backendu"
  type        = number
  default     = 2
}

variable "backend_max_size" {
  description = "Maksymalna liczba instancji backendu"
  type        = number
  default     = 4
}

variable "backend_cpu_target" {
  description = "Docelowe srednie uzycie CPU backendu (%) - powyzej ASG dodaje instancje, ponizej usuwa"
  type        = number
  default     = 50
}

# ---------- API Gateway ----------

variable "api_throttling_rate_limit" {
  description = "Throttling API Gateway: srednia liczba zapytan na sekunde"
  type        = number
  default     = 20
}

variable "api_throttling_burst_limit" {
  description = "Throttling API Gateway: chwilowy szczyt zapytan"
  type        = number
  default     = 40
}
