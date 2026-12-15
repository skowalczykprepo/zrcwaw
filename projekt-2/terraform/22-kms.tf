# KMS (punkt 11): wlasny klucz szyfrujacy dane wejsciowe przetwarzania (bucket wejsciowy).
# Klucza nie da sie usunac od razu - destroy planuje usuniecie za 7 dni (minimum w AWS);
# do tego czasu klucz jest wylaczony i niczego nie szyfruje.

resource "aws_kms_key" "main" {
  description             = "${var.project_name}: szyfrowanie plikow do przetwarzania"
  deletion_window_in_days = 7
}

# Przyjazna nazwa klucza widoczna w konsoli (KMS -> Customer managed keys)
resource "aws_kms_alias" "main" {
  name          = "alias/${var.project_name}"
  target_key_id = aws_kms_key.main.key_id
}
