# Buckety plikow do automatycznego przetwarzania (punkt 4):
#   wejsciowy - pliki wyslane przez uzytkownikow (PDF, JPG, PNG, CSV), szyfrowane naszym kluczem KMS,
#               kazdy nowy obiekt generuje zdarzenie w EventBridge (wykorzystywane od etapu 3)
#   wynikowy  - wyniki przetwarzania (JSON), szyfrowanie SSE-S3
# Oba: wersjonowanie, blokada dostepu publicznego, reguly cyklu zycia (lifecycle).
#
# Same buckety tworzy skrypt scripts/s3-bucket.ps1 (obejscie blokady SCP, jak w 13-s3.tf);
# przy destroy skrypt usuwa wszystkie wersje obiektow - inaczej bucketu z wersjonowaniem nie da sie skasowac.

locals {
  processing_buckets = {
    input   = "${var.project_name}-input-${data.aws_caller_identity.current.account_id}"
    results = "${var.project_name}-results-${data.aws_caller_identity.current.account_id}"
  }
}

resource "null_resource" "processing_bucket" {
  for_each = local.processing_buckets

  triggers = {
    bucket = each.value
    region = var.aws_region
  }

  provisioner "local-exec" {
    interpreter = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command"]
    command     = "& './scripts/s3-bucket.ps1' -Action create -Bucket ${self.triggers.bucket} -Region ${self.triggers.region}; exit $LASTEXITCODE"
  }

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command"]
    command     = "& './scripts/s3-bucket.ps1' -Action destroy -Bucket ${self.triggers.bucket} -Region ${self.triggers.region}; exit $LASTEXITCODE"
  }
}

data "aws_s3_bucket" "input" {
  bucket     = local.processing_buckets.input
  depends_on = [null_resource.processing_bucket]
}

data "aws_s3_bucket" "results" {
  bucket     = local.processing_buckets.results
  depends_on = [null_resource.processing_bucket]
}

# ---------- wspolne: blokada publiczna i wersjonowanie ----------

resource "aws_s3_bucket_public_access_block" "processing" {
  for_each = { input = data.aws_s3_bucket.input.id, results = data.aws_s3_bucket.results.id }

  bucket                  = each.value
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "processing" {
  for_each = { input = data.aws_s3_bucket.input.id, results = data.aws_s3_bucket.results.id }

  bucket = each.value
  versioning_configuration {
    status = "Enabled"
  }
}

# ---------- szyfrowanie ----------

resource "aws_s3_bucket_server_side_encryption_configuration" "input" {
  bucket = data.aws_s3_bucket.input.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.main.arn
    }
    # klucz bucketu ogranicza liczbe wywolan KMS (i ich koszt) przy wielu obiektach
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "results" {
  bucket = data.aws_s3_bucket.results.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# ---------- cykl zycia ----------

resource "aws_s3_bucket_lifecycle_configuration" "input" {
  bucket = data.aws_s3_bucket.input.id

  # stare wersje (po nadpisaniu/usunieciu) znikaja po 30 dniach, niedokonczone uploady po 7
  rule {
    id     = "stare-wersje"
    status = "Enabled"
    filter {
      prefix = ""
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  # pliki po 30 dniach do tanszej klasy (rzadki dostep), po roku usuwane
  rule {
    id     = "archiwizacja-uploadow"
    status = "Enabled"
    filter {
      prefix = "uploads/"
    }
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
    expiration {
      days = 365
    }
  }

  depends_on = [aws_s3_bucket_versioning.processing]
}

resource "aws_s3_bucket_lifecycle_configuration" "results" {
  bucket = data.aws_s3_bucket.results.id

  rule {
    id     = "stare-wersje"
    status = "Enabled"
    filter {
      prefix = ""
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  rule {
    id     = "archiwizacja-wynikow"
    status = "Enabled"
    filter {
      prefix = "results/"
    }
    transition {
      days          = 90
      storage_class = "STANDARD_IA"
    }
  }

  depends_on = [aws_s3_bucket_versioning.processing]
}

# ---------- zdarzenia ----------
# Kazdy nowy obiekt w buckecie wejsciowym -> zdarzenie "Object Created" w EventBridge (etap 3: reguly -> SQS).
resource "aws_s3_bucket_notification" "input" {
  bucket      = data.aws_s3_bucket.input.id
  eventbridge = true
}
