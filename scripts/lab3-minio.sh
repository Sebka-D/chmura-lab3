#!/usr/bin/env bash
# Lab 3 - IAM i prywatne dane w S3 - proba z EGZEKWOWANIEM polityk (MinIO, API S3 + STS)
# Uruchom z katalogu repo:  docker compose up -d minio && bash scripts/lab3-minio.sh
# Wynik (polecenia + odpowiedzi, bez sekretow) -> dowody/lab3-dowod.txt
set -u
export MSYS_NO_PATHCONV=1
set -a; source <(tr -d '\r' < .env); set +a
REGION=eu-central-1
BUCKET=chmura-sd-zlecenia
KEY_OWN=student-sd/input/zamowienia.csv
KEY_CTRL=kontrola/obiekt-kontrolny.csv
READER=reader-sd
POLICY=odczyt-student-sd
EP="--endpoint-url http://localhost:9000 --region $REGION"
OUT=dowody/lab3-dowod.txt
mkdir -p dowody/pobrane; rm -f dowody/pobrane/*
: > "$OUT"
log() { echo "$*" | tee -a "$OUT"; }
run() { log "\$ $*"; "$@" 2>&1 | tr -d '\r' | tee -a "$OUT"; log "[kod wyjscia: ${PIPESTATUS[0]}]"; log ""; }
# mc (MinIO Client) w kontenerze - administracja tozsamosciami (odpowiednik konsoli IAM)
mc() { docker run --rm --network chmura-lab3_default -v "$(pwd -W)/iam:/iam:ro" \
       -e MC_HOST_lab="http://$MINIO_ROOT_USER:$MINIO_ROOT_PASSWORD@minio:9000" cgr.dev/chainguard/minio-client:latest "$@"; }
deployer() { export AWS_ACCESS_KEY_ID=$MINIO_ROOT_USER AWS_SECRET_ACCESS_KEY=$MINIO_ROOT_PASSWORD; unset AWS_SESSION_TOKEN; }

log "=== Lab 3 - IAM i prywatne S3 (MinIO, polityki egzekwowane) | $(date '+%Y-%m-%d %H:%M:%S') | region $REGION | bucket $BUCKET ==="
log ""
log "##### CZESC A - przygotowanie danych tozsamoscia DEPLOYER ($MINIO_ROOT_USER, administrator) #####"
deployer
run aws $EP s3api create-bucket --bucket $BUCKET --create-bucket-configuration LocationConstraint=$REGION
run aws $EP s3api put-bucket-tagging --bucket $BUCKET --tagging 'TagSet=[{Key=projekt,Value=chmura-uwb},{Key=wlasciciel,Value=sd},{Key=lab,Value=03}]'
run aws $EP s3api put-object --bucket $BUCKET --key $KEY_OWN --body dane/zamowienia.csv --content-type text/csv
run aws $EP s3api put-object --bucket $BUCKET --key $KEY_CTRL --body dane/obiekt-kontrolny.csv --content-type text/csv
log "# Dostep publiczny (odpowiednik Block Public Access): bucket bez polityki anonimowej"
run mc anonymous get lab/$BUCKET
log "\$ curl -s http://localhost:9000/$BUCKET/$KEY_OWN    # zadanie anonimowe (bez podpisu)"
curl -s http://localhost:9000/$BUCKET/$KEY_OWN | tee -a "$OUT"; log ""; log ""
log "# Potwierdzenie, ze OBIEKT KONTROLNY ISTNIEJE (odmowa nie bedzie wynikac z blednego klucza):"
run aws $EP s3api head-object --bucket $BUCKET --key $KEY_CTRL
run aws $EP s3api list-objects-v2 --bucket $BUCKET --query 'Contents[].Key'

log "# Tozsamosc odczytujaca $READER + polityka $POLICY (iam/reader-policy.json)"
run mc admin policy create lab $POLICY /iam/reader-policy.json
log "\$ mc admin user add lab $READER ********"; mc admin user add lab $READER "$READER_SECRET" 2>&1 | tee -a "$OUT"; log ""
run mc admin policy attach lab $POLICY --user $READER
run mc admin user info lab $READER
run mc admin policy info lab $POLICY

log "##### CZESC B - proby odczytu ta sama tozsamoscia: rola przyjeta przez $READER (STS AssumeRole) #####"
export AWS_ACCESS_KEY_ID=$READER AWS_SECRET_ACCESS_KEY=$READER_SECRET; unset AWS_SESSION_TOKEN
CREDS=$(aws $EP sts assume-role --role-arn arn:aws:iam::minio:role/lab3-reader-sd --role-session-name lab3-odczyt \
        --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text | tr -d '\r')
read -r AK SK ST <<<"$CREDS"
log "\$ aws sts assume-role --role-arn arn:aws:iam::minio:role/lab3-reader-sd --role-session-name lab3-odczyt   (jako $READER)"
log "  -> klucze tymczasowe: AccessKeyId=$AK (sekret i token ukryte); uprawnienia = polityka $POLICY"
log ""
export AWS_ACCESS_KEY_ID=$AK AWS_SECRET_ACCESS_KEY=$SK AWS_SESSION_TOKEN=$ST

log ">>> ODCZYT 1 [rola lab3-reader-sd, sesja $AK]: wlasny plik s3://$BUCKET/$KEY_OWN  (oczekiwane: sukces)"
run aws $EP s3api get-object --bucket $BUCKET --key $KEY_OWN dowody/pobrane/zamowienia.csv
log "\$ cat dowody/pobrane/zamowienia.csv"
tr -d '\r' < dowody/pobrane/zamowienia.csv | tee -a "$OUT"
log "Wiersze: naglowek + $(( $(grep -c . dowody/pobrane/zamowienia.csv) - 1 )) rekordow"
log ""
log ">>> ODCZYT 2 [rola lab3-reader-sd, sesja $AK]: obiekt kontrolny s3://$BUCKET/$KEY_CTRL  (oczekiwane: AccessDenied)"
run aws $EP s3api get-object --bucket $BUCKET --key $KEY_CTRL dowody/pobrane/obiekt-kontrolny.csv

log ">>> Listowanie - osobna operacja s3:ListBucket, ograniczona warunkiem s3:prefix"
run aws $EP s3api list-objects-v2 --bucket $BUCKET --prefix student-sd/ --query 'Contents[].Key'
run aws $EP s3api list-objects-v2 --bucket $BUCKET --prefix kontrola/ --query 'Contents[].Key'
run aws $EP s3api list-objects-v2 --bucket $BUCKET --query 'Contents[].Key'
log "=== KONIEC ==="
