#!/usr/bin/env bash
# Lab 3 - wersja LocalStack (ENFORCE_IAM=1). UWAGA: darmowa licencja nie egzekwuje IAM -> odczyt kontrolny PRZECHODZI.
# Dowod oddawany: scripts/lab3-minio.sh
# Uruchom z katalogu repo:  bash scripts/lab3.sh
# Wynik (polecenia + odpowiedzi) trafia do dowody/lab3-dowod.txt
set -u
export MSYS_NO_PATHCONV=1
REGION=eu-central-1
BUCKET=chmura-sd-zlecenia
PREFIX=student-sd/input
KEY_OWN=$PREFIX/zamowienia.csv
KEY_CTRL=kontrola/obiekt-kontrolny.csv
ROLE=lab3-reader-sd
EP="--endpoint-url http://localhost:4566 --region $REGION"
OUT=dowody/lab3-localstack-bez-egzekwowania-iam.txt
mkdir -p dowody/pobrane
: > "$OUT"

log()  { echo "$*" | tee -a "$OUT"; }
run()  { log "\$ $*"; "$@" 2>&1 | tr -d '\r' | tee -a "$OUT"; local rc=${PIPESTATUS[0]}; log "[kod wyjscia: $rc]"; log ""; return 0; }

# --- Tozsamosc 1: DEPLOYER (konto root LocalStack, pelne uprawnienia) ---
deployer() { export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test; unset AWS_SESSION_TOKEN; }

log "=== Lab 3 - IAM i prywatne S3 | $(date '+%Y-%m-%d %H:%M:%S') | region $REGION | bucket $BUCKET ==="
log ""
log "##### CZESC A - przygotowanie danych tozsamoscia DEPLOYER #####"
deployer
run aws $EP sts get-caller-identity
run aws $EP s3api create-bucket --bucket $BUCKET --create-bucket-configuration LocationConstraint=$REGION
run aws $EP s3api put-public-access-block --bucket $BUCKET --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
run aws $EP s3api get-public-access-block --bucket $BUCKET
run aws $EP s3api put-bucket-tagging --bucket $BUCKET --tagging 'TagSet=[{Key=projekt,Value=chmura-uwb},{Key=wlasciciel,Value=sd},{Key=lab,Value=03}]'
run aws $EP s3api put-object --bucket $BUCKET --key $KEY_OWN --body dane/zamowienia.csv --content-type text/csv --tagging 'wlasciciel=sd'
run aws $EP s3api put-object --bucket $BUCKET --key $KEY_CTRL --body dane/obiekt-kontrolny.csv --content-type text/csv --tagging 'wlasciciel=kontrola'
log "# Potwierdzenie, ze OBIEKT KONTROLNY ISTNIEJE (odmowa nie bedzie wynikac z blednego klucza):"
run aws $EP s3api head-object --bucket $BUCKET --key $KEY_CTRL
run aws $EP s3api list-objects-v2 --bucket $BUCKET --query 'Contents[].Key'

log "# Rola z odczytem ograniczonym do prefiksu student-sd/"
run aws $EP iam create-role --role-name $ROLE --assume-role-policy-document file://iam/trust-policy.json --tags Key=wlasciciel,Value=sd --query 'Role.Arn'
run aws $EP iam put-role-policy --role-name $ROLE --policy-name odczyt-student-sd --policy-document file://iam/reader-policy.json
run aws $EP iam get-role-policy --role-name $ROLE --policy-name odczyt-student-sd --query PolicyDocument

log "##### CZESC B - proby odczytu tozsamoscia READER (rola $ROLE) #####"
CREDS=$(aws $EP sts assume-role --role-arn arn:aws:iam::000000000000:role/$ROLE --role-session-name lab3-odczyt \
        --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text | tr -d '\r')
read -r AK SK ST <<<"$CREDS"
export AWS_ACCESS_KEY_ID=$AK AWS_SECRET_ACCESS_KEY=$SK AWS_SESSION_TOKEN=$ST
log "\$ aws sts assume-role --role-arn arn:aws:iam::000000000000:role/$ROLE --role-session-name lab3-odczyt  (klucze tymczasowe ustawione)"
run aws $EP sts get-caller-identity

log ">>> ODCZYT 1: wlasny plik  s3://$BUCKET/$KEY_OWN  (oczekiwane: sukces)"
run aws $EP s3api get-object --bucket $BUCKET --key $KEY_OWN dowody/pobrane/zamowienia.csv
log "\$ cat dowody/pobrane/zamowienia.csv"
tr -d '\r' < dowody/pobrane/zamowienia.csv | tee -a "$OUT"
log "Wiersze: naglowek + $(( $(grep -c . dowody/pobrane/zamowienia.csv) - 1 )) rekordow"
log ""

log ">>> ODCZYT 2: obiekt kontrolny  s3://$BUCKET/$KEY_CTRL  (oczekiwane: AccessDenied)"
run aws $EP s3api get-object --bucket $BUCKET --key $KEY_CTRL dowody/pobrane/obiekt-kontrolny.csv

log ">>> Listowanie (osobna operacja s3:ListBucket, ograniczona warunkiem s3:prefix)"
run aws $EP s3api list-objects-v2 --bucket $BUCKET --prefix student-sd/ --query 'Contents[].Key'
run aws $EP s3api list-objects-v2 --bucket $BUCKET --prefix kontrola/ --query 'Contents[].Key'
log "=== KONIEC ==="
