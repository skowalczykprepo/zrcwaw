# Bucket na pliki multimedialne czatu (z Projektu 1).
#
# UWAGA - obejscie ograniczenia Learner Lab:
# zasob "aws_s3_bucket" po utworzeniu bucketa odczytuje jego konfiguracje object lock
# (s3:GetBucketObjectLockConfiguration), a polityka SCP konta Learner Lab jawnie tego zabrania
# -> apply konczy sie bledem AccessDenied, mimo ze bucket powstal.
# Dlatego sam bucket tworzy komenda AWS CLI uruchamiana przez Terraform (local-exec),
# a pozostale zasoby odwoluja sie do niego przez data "aws_s3_bucket", ktore object locka nie czyta.

locals {
  media_bucket_name = "${var.project_name}-media-${data.aws_caller_identity.current.account_id}"
}

# tworzy bucket
resource "null_resource" "media_bucket" {
  triggers = {
    bucket = local.media_bucket_name
    region = var.aws_region
  }

  # utworz bucket, jesli jeszcze nie istnieje (head-bucket zwraca blad, gdy go nie ma)
  provisioner "local-exec" {
    command = "aws s3api head-bucket --bucket ${self.triggers.bucket} --region ${self.triggers.region} >nul 2>&1 || aws s3api create-bucket --bucket ${self.triggers.bucket} --region ${self.triggers.region}"
  }

  # przy terraform destroy: usun bucket razem z zawartoscia
  provisioner "local-exec" {
    when    = destroy
    command = "aws s3 rb s3://${self.triggers.bucket} --force --region ${self.triggers.region}"
  }
}

#Zapamiętuje bucket dla innnych zasobów.
data "aws_s3_bucket" "media" {
  bucket     = local.media_bucket_name
  depends_on = [null_resource.media_bucket]
}

# Blokada publicznego dostępu do bucketa.
resource "aws_s3_bucket_public_access_block" "media" {
  bucket                  = data.aws_s3_bucket.media.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
