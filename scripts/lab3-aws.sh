#!/usr/bin/env bash
# Lab 3 na prawdziwym AWS: prywatny bucket, rola lab3-reader-sd, odczyt dozwolony i odmówiony,
# potem pobranie próbki do analizy (build/aws/zamowienia.csv). Numer konta w dowodach jest ukryty.
# Wymaga zalogowanego AWS CLI (tożsamość wdrażająca). Dowód: dowody/aws/lab3-dowod.txt
set -euo pipefail
export MSYS_NO_PATHCONV=1 AWS_PAGER="" AWS_REGION=eu-central-1 AWS_DEFAULT_REGION=eu-central-1
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')
ROLE=lab3-reader-sd; CALLER=chmura-sd-reader
KEY_OWN=student-sd/input/zamowienia.csv; KEY_CTRL=kontrola/obiekt-kontrolny.csv
OUT=dowody/aws/lab3-dowod.txt; mkdir -p dowody/aws build/aws build/iam; : > $OUT
mask() { tr -d '\r' | sed "s/$ACCOUNT/<konto>/g"; }
log() { echo "$*" | mask | tee -a $OUT; }
run() { log "\$ $*"; local rc=0; "$@" > build/aws/out.txt 2>&1 || rc=$?; mask < build/aws/out.txt | grep -v '^$' | tee -a $OUT || true; log "[kod wyjścia: $rc]"; log ""; }

# Nazwy bucketów są globalne, dlatego losowy przyrostek (zapamiętany w build/aws/bucket.txt)
[ -f build/aws/bucket.txt ] || echo "chmura-sd-zlecenia-$(python -c 'import secrets; print(secrets.token_hex(4))' | tr -d '\r')" > build/aws/bucket.txt
BUCKET=$(cat build/aws/bucket.txt)

log "=== Lab 3 na AWS | $(date '+%Y-%m-%d %H:%M:%S') | $AWS_REGION | $BUCKET ==="; log ""
log "##### A. Tożsamość wdrażająca: bucket, pliki, rola #####"
aws s3api head-bucket --bucket $BUCKET >/dev/null 2>&1 || run aws s3api create-bucket --bucket $BUCKET --create-bucket-configuration LocationConstraint=$AWS_REGION
run aws s3api put-public-access-block --bucket $BUCKET --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
run aws s3api get-public-access-block --bucket $BUCKET
aws s3api put-bucket-tagging --bucket $BUCKET --tagging 'TagSet=[{Key=projekt,Value=chmura-uwb},{Key=wlasciciel,Value=sd},{Key=lab,Value=03}]'
run aws s3api put-object --bucket $BUCKET --key $KEY_OWN --body dane/zamowienia.csv --content-type text/csv --query ETag
run aws s3api put-object --bucket $BUCKET --key $KEY_CTRL --body dane/obiekt-kontrolny.csv --content-type text/csv --query ETag
log "# Obiekt kontrolny istnieje, więc odmowa nie wynika z błędnego klucza:"
run aws s3api head-object --bucket $BUCKET --key $KEY_CTRL --query ContentLength
log "# Żądanie anonimowe (bez podpisu):"
run curl -s -w '\nHTTP %{http_code}\n' https://$BUCKET.s3.$AWS_REGION.amazonaws.com/$KEY_OWN

sed "s/chmura-sd-zlecenia/$BUCKET/g" iam/reader-policy.json > build/iam/reader-policy.json
sed "s/000000000000/$ACCOUNT/g" iam/trust-policy.json > build/iam/reader-trust.json
aws iam get-role --role-name $ROLE >/dev/null 2>&1 || aws iam create-role --role-name $ROLE --assume-role-policy-document file://build/iam/reader-trust.json --tags Key=projekt,Value=chmura-uwb Key=wlasciciel,Value=sd >/dev/null
aws iam put-role-policy --role-name $ROLE --policy-name odczyt-student-sd --policy-document file://build/iam/reader-policy.json
run aws iam get-role-policy --role-name $ROLE --policy-name odczyt-student-sd --query PolicyDocument

# Konto główne nie może przyjmować ról. Użytkownik ma tylko sts:AssumeRole na tej roli, a klucz żyje przez czas skryptu.
echo '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":"sts:AssumeRole","Resource":"arn:aws:iam::'$ACCOUNT':role/'$ROLE'"}]}' > build/iam/reader-user.json
aws iam get-user --user-name $CALLER >/dev/null 2>&1 || aws iam create-user --user-name $CALLER --tags Key=projekt,Value=chmura-uwb Key=wlasciciel,Value=sd >/dev/null
aws iam put-user-policy --user-name $CALLER --policy-name przyjecie-roli --policy-document file://build/iam/reader-user.json
read -r UK US <<<"$(aws iam create-access-key --user-name $CALLER --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text | tr -d '\r')"
cleanup() { env -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY -u AWS_SESSION_TOKEN aws iam delete-access-key --user-name $CALLER --access-key-id "$UK" && echo "tymczasowy klucz użytkownika $CALLER usunięty"; }
trap cleanup EXIT
CREDS=""
for _ in $(seq 1 20); do  # nowy klucz i rola potrzebują chwili na propagację
  CREDS=$(AWS_ACCESS_KEY_ID=$UK AWS_SECRET_ACCESS_KEY=$US aws sts assume-role --role-arn arn:aws:iam::$ACCOUNT:role/$ROLE --role-session-name lab3-odczyt \
          --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text 2>/dev/null | tr -d '\r') && [ -n "$CREDS" ] && break; sleep 4
done
[ -n "$CREDS" ] || { echo "Nie udało się przyjąć roli"; exit 1; }
read -r AK SK ST <<<"$CREDS"
export AWS_ACCESS_KEY_ID=$AK AWS_SECRET_ACCESS_KEY=$SK AWS_SESSION_TOKEN=$ST

log "##### B. Rola $ROLE: oba odczyty tą samą tożsamością #####"
run aws sts get-caller-identity --query Arn --output text
log ">>> ODCZYT 1: własny plik (oczekiwane: sukces)"
run aws s3api get-object --bucket $BUCKET --key $KEY_OWN build/aws/zamowienia.csv --query '{ContentLength:ContentLength,ETag:ETag}'
log ">>> ODCZYT 2: obiekt kontrolny (oczekiwane: AccessDenied)"
run aws s3api get-object --bucket $BUCKET --key $KEY_CTRL build/aws/kontrolny.csv
log ">>> Listowanie ograniczone warunkiem s3:prefix"
run aws s3api list-objects-v2 --bucket $BUCKET --prefix student-sd/ --query 'Contents[].Key'
run aws s3api list-objects-v2 --bucket $BUCKET --prefix kontrola/ --query 'Contents[].Key'
log "=== KONIEC ==="
