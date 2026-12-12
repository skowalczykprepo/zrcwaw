#!/bin/sh
# Jednorazowa inicjalizacja lokalnego emulatora Cognito (cognito-local).
# Tworzy pule uzytkownikow i klienta aplikacji TYMI SAMYMI parametrami, co terraform/14-cognito.tf,
# i zapisuje ich ID do plikow czytanych przez backend (cognito.properties) i frontend (cognito.json).
set -e

ENDPOINT="http://cognito:9229"
OUT_DIR="/shared"

# cognito-local nie sprawdza poswiadczen, ale AWS CLI wymaga jakichkolwiek
export AWS_ACCESS_KEY_ID=local
export AWS_SECRET_ACCESS_KEY=local
export AWS_DEFAULT_REGION=us-east-1

if [ -s "$OUT_DIR/cognito.properties" ]; then
  echo "Cognito juz zainicjalizowane:"
  cat "$OUT_DIR/cognito.properties"
  exit 0
fi

echo "Czekam na cognito-local..."
until aws --endpoint-url "$ENDPOINT" cognito-idp list-user-pools --max-results 1 >/dev/null 2>&1; do
  sleep 1
done

POOL_ID=$(aws --endpoint-url "$ENDPOINT" cognito-idp create-user-pool \
  --pool-name zrcwaw-chat-users \
  --username-attributes email \
  --auto-verified-attributes email \
  --policies 'PasswordPolicy={MinimumLength=8,RequireLowercase=true,RequireNumbers=true,RequireSymbols=false,RequireUppercase=false}' \
  --query 'UserPool.Id' --output text)

CLIENT_ID=$(aws --endpoint-url "$ENDPOINT" cognito-idp create-user-pool-client \
  --user-pool-id "$POOL_ID" \
  --client-name zrcwaw-chat-frontend \
  --no-generate-secret \
  --explicit-auth-flows ALLOW_USER_PASSWORD_AUTH ALLOW_REFRESH_TOKEN_AUTH \
  --query 'UserPoolClient.ClientId' --output text)

printf 'app.auth.cognito.user-pool-id=%s\napp.auth.cognito.client-id=%s\n' "$POOL_ID" "$CLIENT_ID" > "$OUT_DIR/cognito.properties"
printf '{"COGNITO_USER_POOL_ID":"%s","COGNITO_CLIENT_ID":"%s"}\n' "$POOL_ID" "$CLIENT_ID" > "$OUT_DIR/cognito.json"

echo "Utworzono pule $POOL_ID i klienta $CLIENT_ID"
