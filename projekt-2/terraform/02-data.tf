# Zasoby, ktore JUZ istnieja w koncie Learner Lab i ktorych nie mozemy tworzyc sami.

# W Learner Lab nie wolno tworzyc rol IAM - uzywamy gotowej roli LabRole
# (Lambda) i gotowego profilu LabInstanceProfile (instancje EC2, ta sama rola LabRole).
data "aws_iam_role" "lab" {
  name = "LabRole"
}

data "aws_iam_instance_profile" "lab" {
  name = "LabInstanceProfile"
}

data "aws_caller_identity" "current" {}

# Strefy dostepnosci regionu - siec budujemy w dwoch pierwszych.
data "aws_availability_zones" "available" {
  state = "available"
}

# Najnowszy obraz Amazon Linux 2023 publikowany przez AWS w Parameter Store.
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}
