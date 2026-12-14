#!/usr/bin/env bash
# Lab 4-6 na prawdziwym AWS: kontrakt, powtórne dostarczenie, transient_once, analiza próbki z S3.
# Uruchom po infra/deploy.sh (ENDPOINT= ...) i scripts/lab3-aws.sh. Dowody: dowody/aws/. Adres API i numer konta są ukryte.
set -euo pipefail
export MSYS_NO_PATHCONV=1 AWS_PAGER="" PYTHONUTF8=1 PYTHONIOENCODING=utf-8 ENDPOINT= AWS_DEFAULT_REGION=eu-central-1
API=$(tr -d '\r' < build/api-url.txt); Q=$(tr -d '\r' < build/queue-url.txt)
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')
mask() { tr -d '\r' | sed "s#$API#\$API#g; s/$ACCOUNT/<konto>/g"; }
mkdir -p dowody/aws
python scripts/kontrakt.py "$API" 2>&1 | mask | tee dowody/aws/kontrakt.txt

OUT=dowody/aws/lab5-6-proby.txt
post() { curl -s -i -X POST "$API/requests" -H 'Content-Type: application/json' -d "$1" | grep -E '^HTTP|^\{'; }
wait_done() { for _ in $(seq 1 40); do curl -s "$API/requests/$1" | grep -q COMPLETED && return; sleep 4; done; echo "Nie zakończono $1"; return 1; }
uuid() { python -c "import uuid; print(uuid.uuid4())" | tr -d '\r'; }
A=$(uuid); T=$(uuid)
{
  echo "=== AWS eu-central-1 | $(date '+%Y-%m-%d %H:%M:%S') ==="
  echo; echo ">>> Zlecenie SKU-B, 3 i odczyty"
  post '{"requestId":"'$A'","scenario":"normal","payload":{"sku":"SKU-B","quantity":3}}'
  curl -s "$API/requests/$A"; echo; wait_done $A; curl -s "$API/requests/$A"; echo
  echo; echo ">>> Powtórne dostarczenie tego samego komunikatu do SQS (zlecenie już zakończone)"
  aws sqs send-message --queue-url $Q --message-body '{"requestId":"'$A'"}' --query MessageId --output text
  echo; echo ">>> transient_once: SKU-B, 2"
  post '{"requestId":"'$T'","scenario":"transient_once","payload":{"sku":"SKU-B","quantity":2}}'
  wait_done $T; curl -s "$API/requests/$T"; echo
  sleep 12
  echo; echo ">>> CloudWatch Logs: $A"; python scripts/cw_logs.py $A
  echo; echo ">>> CloudWatch Logs: $T"; python scripts/cw_logs.py $T
  echo; echo ">>> Wynik po powtórnym dostarczeniu bez zmian:"; curl -s "$API/requests/$A"; echo
  echo; echo ">>> Kolejka błędów (DLQ), liczba komunikatów:"
  aws sqs get-queue-attributes --queue-url $Q-dlq --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text
} 2>&1 | mask | tee $OUT
echo "$A" > build/aws/known-id.txt

python scripts/lab6_analiza.py build/aws/zamowienia.csv "$API" dowody/aws 2>&1 | mask | tail -8
