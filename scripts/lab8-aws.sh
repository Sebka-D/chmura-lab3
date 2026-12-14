#!/usr/bin/env bash
# Lab 8, część B: jedno zlecenie na AWS - 202, wynik, logi obu funkcji, ponowienie, wdrożona wersja.
# Dowód: dowody/aws/lab8-pokaz.txt (adres API i numer konta ukryte). Na odbiorze uruchom ponownie: wszystko na nowym ID.
set -euo pipefail
export MSYS_NO_PATHCONV=1 AWS_PAGER="" PYTHONUTF8=1 PYTHONIOENCODING=utf-8 ENDPOINT= AWS_DEFAULT_REGION=eu-central-1
API=$(tr -d '\r' < build/api-url.txt); OUT=${OUT:-dowody/aws/lab8-pokaz.txt}
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')
mask() { tr -d '\r' | sed "s#$API#\$API#g; s/$ACCOUNT/<konto>/g"; }
http() { curl -s -i "$@" | tr -d '\r' | grep -E '^HTTP|^\{'; }
ID=$(python -c "import uuid; print(uuid.uuid4())" | tr -d '\r')
BODY='{"requestId":"'$ID'","scenario":"normal","payload":{"sku":"SKU-A","quantity":5}}'
{
  echo "=== Lab 8 B na AWS | $(date '+%Y-%m-%d %H:%M:%S') | eu-central-1 ==="
  echo "Nowe ID: $ID"; echo
  echo ">>> POST /requests"; echo "$BODY"; http -X POST "$API/requests" -H 'Content-Type: application/json' -d "$BODY"
  echo; echo ">>> GET /requests/$ID"
  for _ in $(seq 1 30); do R=$(http "$API/requests/$ID"); [[ $R == *COMPLETED* ]] && break; sleep 2; done; echo "$R"
  [[ $R == *COMPLETED* ]] || { echo "Zlecenie nie zostało zakończone"; exit 1; }
  echo; echo ">>> Ponowienie tego samego zlecenia: 200 i zachowany wynik"; http -X POST "$API/requests" -H 'Content-Type: application/json' -d "$BODY"
  sleep 12
  echo; echo ">>> CloudWatch Logs dla tego ID (API i funkcja przetwarzająca)"; python scripts/cw_logs.py $ID
  echo; echo ">>> Role funkcji"
  for f in chmura-sd-api chmura-sd-worker; do echo "$f -> $(aws lambda get-function-configuration --function-name $f --query Role --output text | tr -d '\r' | sed 's#.*/##')"; done
  echo; echo ">>> Rekord w DynamoDB (stan końcowy)"
  aws dynamodb get-item --table-name chmura-sd-requests --key '{"requestId":{"S":"'$ID'"}}' --query 'Item.{status:status.S,decision:result.M.decision.S,reason:result.M.reason.S}' --output json | tr -d '\r\n '; echo
  echo; echo ">>> Wdrożona wersja: apiVersion $(grep -o '"apiVersion": "[^"]*"' <<<"$R" | cut -d'"' -f4)"
  gh run list --workflow ci-cd.yml --branch main --event push --status success --limit 1 --json url,headSha,displayTitle --jq '.[0] | "Przebieg: \(.url)\nCommit:   \(.headSha)"'
} 2>&1 | mask | tee $OUT
