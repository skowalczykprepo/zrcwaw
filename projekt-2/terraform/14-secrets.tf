# Secrets Manager (punkt 11): haslo do bazy nie jest juz wpisywane w terraform.tfvars.
# Terraform losuje je raz, RDS dostaje je przy tworzeniu, a instancje backendu odczytuja je
# z sekretu przy starcie (uprawnienia z roli LabRole) - haslo nie trafia do kodu, repo ani Launch Template.

resource "random_password" "db" {
  length  = 24
  special = false
}

resource "aws_secretsmanager_secret" "db" {
  name        = "${var.project_name}/db"
  description = "Dane logowania do bazy RDS czatu"

  # usuwanie bez 7-30 dniowego okresu odzyskiwania - inaczej kolejny apply po destroy
  # nie moglby utworzyc sekretu o tej samej nazwie
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "db" {
  secret_id = aws_secretsmanager_secret.db.id
  secret_string = jsonencode({
    username = var.db_username
    password = random_password.db.result
    host     = aws_db_instance.postgres.address
    port     = aws_db_instance.postgres.port
    dbname   = aws_db_instance.postgres.db_name
  })
}
