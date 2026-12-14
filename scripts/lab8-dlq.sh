#!/usr/bin/env bash
# Lab 8, rozszerzenie: trwały błąd -> DLQ po 3 próbach -> naprawa -> ponowienie z DLQ -> wynik dla tego samego ID.
# Awaria: funkcja przetwarzająca dostaje nazwę nieistniejącej tabeli. Konfiguracja wraca także po przerwaniu skryptu.
set -euo pipefail
export MSYS_NO_PATHCONV=1 AWS_PAGER="" PYTHONUTF8=1 PYTHONIOENCODING=utf-8 ENDPOINT= AWS_DEFAULT_REGION=eu-central-1
API=$(tr -d '\r' < build/api-url.txt); DLQ=$(tr -d '\r' < build/queue-url.txt)-dlq; W=chmura-sd-worker; OUT=dowody/aws/lab8-dlq.txt
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')
mask() { tr -d '\r' | sed "s#$API#\$API#g; s/$ACCOUNT/<konto>/g"; }
table() { aws lambda update-function-configuration --function-name $W --environment "Variables={TABLE_NAME=$1}" --query 'Environment.Variables.TABLE_NAME' --output text; aws lambda wait function-updated-v2 --function-name $W; }
depth() { aws sqs get-queue-attributes --queue-url $DLQ --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text | tr -d '\r'; }
trap 'table chmura-sd-requests >/dev/null' EXIT
ID=$(python -c "import uuid; print(uuid.uuid4())" | tr -d '\r')
main() {
  echo "=== Lab 8, rozszerzenie DLQ | $(date '+%Y-%m-%d %H:%M:%S') ==="; echo "ID: $ID"; echo
  echo ">>> 1. Awaria: worker dostaje tabelę $(table chmura-sd-brak)"
  curl -s -i -X POST "$API/requests" -H 'Content-Type: application/json' -d '{"requestId":"'$ID'","scenario":"normal","payload":{"sku":"SKU-A","quantity":1}}' | grep -E '^HTTP|^\{'
  echo; echo ">>> 2. Czekam na 3 nieudane próby (co 60 s)"
  for _ in $(seq 1 36); do n=$(depth); [ "$n" != 0 ] && break; sleep 10; done
  echo "$(date +%H:%M:%S) komunikaty w DLQ: $n"; [ "$n" != 0 ] || exit 1
  curl -s "$API/requests/$ID"; echo
  echo; echo ">>> 3. Naprawa: worker dostaje tabelę $(table chmura-sd-requests)"
  echo ">>> 4. Przeniesienie komunikatów z DLQ do kolejki głównej"
  aws sqs start-message-move-task --source-arn arn:aws:sqs:$AWS_DEFAULT_REGION:$ACCOUNT:chmura-sd-orders-dlq --query TaskHandle --output text >/dev/null && echo "zadanie uruchomione"
  for _ in $(seq 1 40); do R=$(curl -s "$API/requests/$ID"); [[ $R == *COMPLETED* ]] && break; sleep 3; done
  echo; echo ">>> 5. Wynik dla tego samego ID"; echo "$R"; [[ $R == *COMPLETED* ]] || exit 1
  sleep 12; echo; echo ">>> CloudWatch Logs"; python scripts/cw_logs.py $ID
}
main 2>&1 | mask | tee $OUT
