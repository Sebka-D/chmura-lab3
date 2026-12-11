#!/usr/bin/env bash
# Lab 6 - (1) trzy kontrolowane przypadki: zatwierdzenie, odrzucenie, awaria przejściowa
#         (2) pobranie próbki z prywatnego S3 rolą lab3-reader-sd (MinIO, lab 3) i analiza 12 wierszy przez API
# Uruchom po:  docker compose up -d && bash infra/deploy.sh
# Wynik: dowody/lab6-przypadki.txt, dowody/lab6-pobranie-s3.txt, dowody/lab6-mapowanie.csv,
#        dowody/lab6-wyniki.csv, dowody/lab6-analiza.md
set -u
export MSYS_NO_PATHCONV=1 PYTHONUTF8=1 PYTHONIOENCODING=utf-8
set -a; source <(tr -d '\r' < .env); set +a
URL=$(cat build/api-url.txt)
uuid() { python -c "import uuid;print(uuid.uuid4())"; }
OUT=dowody/lab6-przypadki.txt; : > "$OUT"
log() { echo "$*" | tee -a "$OUT"; }
post() {  # post opis requestId scenario sku quantity
  local body='{"requestId":"'$2'","scenario":"'$3'","payload":{"sku":"'$4'","quantity":'$5'}}'
  log ">>> $1"
  log "\$ curl -s -i -X POST \$API/requests -d '$body'"
  curl -s -i -X POST "$URL/requests" -H 'Content-Type: application/json' -d "$body" | tr -d '\r' | grep -E '^HTTP/|^\{' | tee -a "$OUT"
}
get() { log "\$ curl -s -i \$API/requests/$1"; curl -s -i "$URL/requests/$1" | tr -d '\r' | grep -E '^HTTP/|^\{' | tee -a "$OUT"; }
status_of() { curl -s "$URL/requests/$1" | python -c "import json,sys; print(json.load(sys.stdin).get('status'))"; }

R_OK=$(uuid); R_NO=$(uuid); R_TR=$(uuid)
log "=== Lab 6 - kontrolowane przypadki | $(date '+%Y-%m-%d %H:%M:%S') | region eu-central-1 ==="
log "API = $URL"
log "Reguła: dostępność SKU-A=5, SKU-B=2 (włącznie -> APPROVED), więcej -> OUT_OF_STOCK, nieznany SKU -> UNKNOWN_SKU"
log ""
post "1. Zatwierdzenie na granicy limitu: SKU-A, 5 (oczekiwane APPROVED / IN_STOCK)" $R_OK normal SKU-A 5
post "2. Odrzucenie: nieznany produkt SKU-X (oczekiwane REJECTED / UNKNOWN_SKU)" $R_NO normal SKU-X 1
post "3. Awaria przejściowa: scenario=transient_once, SKU-B, 2 (1. próba błąd, potem APPROVED)" $R_TR transient_once SKU-B 2
log ""
log ">>> Odczyty stanu co 5 s (awaria przejściowa wraca do kolejki po visibility timeout 60 s)"
for i in $(seq 1 36); do
  a=$(status_of $R_OK); b=$(status_of $R_NO); c=$(status_of $R_TR)
  log "$(date +%H:%M:%S)  zatwierdzenie=$a  odrzucenie=$b  transient_once=$c"
  [ "$a$b$c" = "COMPLETEDCOMPLETEDCOMPLETED" ] && break; sleep 5
done
log ""
log ">>> Wyniki końcowe w API"
get $R_OK; get $R_NO; get $R_TR
log ""
log ">>> CloudWatch Logs dla transient_once $R_TR - kolejne próby z tym samym ID (oba moduły, wg czasu)"
sleep 2
python scripts/cw_logs.py $R_TR | tee -a "$OUT"
log ""
log ">>> CloudWatch Logs - zapis decyzji dla przypadków 1 i 2"
python scripts/cw_logs.py $R_OK $R_NO | grep -E 'DECISION_SAVED' | tee -a "$OUT"
log "=== KONIEC ==="
echo "$R_TR" > build/lab6-transient-id.txt

# ---------- (2) próbka z prywatnego S3 ----------
OUT=dowody/lab6-pobranie-s3.txt; : > "$OUT"
mkdir -p build/lab6
EP="--endpoint-url http://localhost:9000 --region eu-central-1"
log "=== Pobranie próbki z prywatnego S3 (MinIO z lab 3) rolą lab3-reader-sd | $(date '+%Y-%m-%d %H:%M:%S') ==="
export AWS_ACCESS_KEY_ID=reader-sd AWS_SECRET_ACCESS_KEY=$READER_SECRET; unset AWS_SESSION_TOKEN
read -r AK SK ST <<<"$(aws $EP sts assume-role --role-arn arn:aws:iam::minio:role/lab3-reader-sd --role-session-name lab6-analiza \
     --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text | tr -d '\r')"
export AWS_ACCESS_KEY_ID=$AK AWS_SECRET_ACCESS_KEY=$SK AWS_SESSION_TOKEN=$ST
log "\$ aws sts assume-role --role-arn arn:aws:iam::minio:role/lab3-reader-sd ...   -> sesja $AK"
log "\$ aws s3api get-object --bucket chmura-sd-zlecenia --key student-sd/input/zamowienia.csv build/lab6/zamowienia.csv"
aws $EP s3api get-object --bucket chmura-sd-zlecenia --key student-sd/input/zamowienia.csv build/lab6/zamowienia.csv \
  --query '{ETag:ETag,ContentLength:ContentLength}' --output json 2>&1 | tr -d '\r' | tee -a "$OUT"
log "wiersze danych: $(( $(grep -c . build/lab6/zamowienia.csv) - 1 ))"
unset AWS_SESSION_TOKEN
log ""
log "=== Analiza: 12 wierszy -> API (świeże UUID) -> decyzje końcowe ==="
python scripts/lab6_analiza.py build/lab6/zamowienia.csv "$URL" 2>&1 | tee -a "$OUT"
