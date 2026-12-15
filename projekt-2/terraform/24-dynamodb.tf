# DynamoDB (punkt 8): informacje o plikach, ich status i lokalizacja wynikow.
#   klucz glowny: userId (sub z Cognito) + fileId -> jedno zapytanie zwraca "moje pliki"
#   pozostale atrybuty (bez schematu): fileName, fileType, sizeBytes, inputBucket, inputKey,
#   status (UPLOADING -> UPLOADED -> PROCESSING -> DONE / FAILED), createdAt, updatedAt,
#   a od etapu 4: resultKey, error.

resource "aws_dynamodb_table" "files" {
  name         = "${var.project_name}-files"
  billing_mode = "PAY_PER_REQUEST" # placimy za zapytania, nie za zarezerwowana przepustowosc
  hash_key     = "userId"
  range_key    = "fileId"

  attribute {
    name = "userId"
    type = "S"
  }

  attribute {
    name = "fileId"
    type = "S"
  }
}
