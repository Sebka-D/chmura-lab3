#!/usr/bin/env bash
# Lab 4+5 - wdrożenie: DynamoDB + SQS (z DLQ) + 2 role + Lambda API + Lambda przetwarzająca + powiązanie SQS->Lambda + API (2 trasy)
# Uruchom z katalogu repo:  bash infra/deploy.sh      (LocalStack; dla AWS: ENDPOINT= ACCOUNT=<id> bash infra/deploy.sh)
# Numer konta i region w politykach infra/*.json są podstawiane automatycznie (build/iam/).
set -euo pipefail
export MSYS_NO_PATHCONV=1
REGION=${REGION:-eu-central-1}
ENDPOINT=${ENDPOINT-http://localhost:4566}
ACCOUNT=${ACCOUNT:-000000000000}
if [ -n "$ENDPOINT" ]; then export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test; EP="--endpoint-url $ENDPOINT"; else EP=""; fi
A="aws $EP --region $REGION"
TABLE=chmura-sd-requests; API=chmura-sd-http-api
FN=chmura-sd-api; ROLE=chmura-sd-api-role
WFN=chmura-sd-worker; WROLE=chmura-sd-worker-role
QUEUE=chmura-sd-orders; DLQ=chmura-sd-orders-dlq
FN_TIMEOUT=10; FN_MEMORY=512; VISIBILITY=60   # 512 MB: przy 128 MB zimny start (boto3) trwał 7 s; AWS zaleca visibility timeout >= 6 x timeout funkcji
TAGS='projekt=chmura-uwb,wlasciciel=sd,lab=06'
mkdir -p build/iam
for f in api-role-policy worker-role-policy; do sed "s/000000000000/$ACCOUNT/g; s/eu-central-1/$REGION/g" infra/$f.json > build/iam/$f.json; done

echo "== DynamoDB: $TABLE (klucz partycji requestId, on-demand)"
$A dynamodb describe-table --table-name $TABLE >/dev/null 2>&1 || $A dynamodb create-table --table-name $TABLE --billing-mode PAY_PER_REQUEST    --attribute-definitions AttributeName=requestId,AttributeType=S --key-schema AttributeName=requestId,KeyType=HASH    --tags Key=projekt,Value=chmura-uwb Key=wlasciciel,Value=sd Key=lab,Value=04 --query 'TableDescription.TableArn' --output text
$A dynamodb wait table-exists --table-name $TABLE

echo "== SQS: $QUEUE (standardowa, visibility $VISIBILITY s) + DLQ $DLQ (po 3 nieudanych odbiorach)"
DLQ_URL=$($A sqs create-queue --queue-name $DLQ --tags projekt=chmura-uwb,wlasciciel=sd --query QueueUrl --output text)
DLQ_ARN=$($A sqs get-queue-attributes --queue-url $DLQ_URL --attribute-names QueueArn --query Attributes.QueueArn --output text)
cat > build/queue-attrs.json <<JSON
{"VisibilityTimeout": "$VISIBILITY", "MessageRetentionPeriod": "345600",
 "RedrivePolicy": "{\\"deadLetterTargetArn\\":\\"$DLQ_ARN\\",\\"maxReceiveCount\\":\\"3\\"}"}
JSON
QUEUE_URL=$($A sqs create-queue --queue-name $QUEUE --tags projekt=chmura-uwb,wlasciciel=sd --query QueueUrl --output text)
$A sqs set-queue-attributes --queue-url $QUEUE_URL --attributes file://build/queue-attrs.json
QUEUE_ARN=$($A sqs get-queue-attributes --queue-url $QUEUE_URL --attribute-names QueueArn --query Attributes.QueueArn --output text)
echo "$QUEUE_URL"

echo "== Role wykonawcze: $ROLE (API), $WROLE (przetwarzanie)"
for pair in "$ROLE api-role-policy.json" "$WROLE worker-role-policy.json"; do
  set -- $pair
  $A iam get-role --role-name $1 >/dev/null 2>&1 ||   $A iam create-role --role-name $1 --assume-role-policy-document file://infra/lambda-trust.json --query Role.Arn --output text
  $A iam put-role-policy --role-name $1 --policy-name uprawnienia --policy-document file://build/iam/$2
done

if [ -z "$ENDPOINT" ]; then
  echo "== AWS: grupy logów z retencją 30 dni, odczekanie na propagację ról IAM"
  for f in $FN $WFN; do
    $A logs create-log-group --log-group-name /aws/lambda/$f --tags $TAGS 2>/dev/null || true
    $A logs put-retention-policy --log-group-name /aws/lambda/$f --retention-in-days 30
  done
  for r in $ROLE $WROLE; do $A iam wait role-exists --role-name $r; done
  sleep 15
fi

echo "== Kod: build/function.zip (handler, worker, decision, version)"
mkdir -p build; rm -f build/function.zip
python -c "import zipfile; z=zipfile.ZipFile('build/function.zip','w'); [z.write('app/'+f, f) for f in ('handler.py','worker.py','decision.py','version.py')]; z.close()"

deploy_fn() {  # deploy_fn nazwa rola handler zmienne
  if $A lambda get-function --function-name $1 >/dev/null 2>&1; then
    $A lambda update-function-code --function-name $1 --zip-file fileb://build/function.zip --query LastModified --output text
    $A lambda wait function-updated-v2 --function-name $1
    $A lambda update-function-configuration --function-name $1 --handler $3 --timeout $FN_TIMEOUT --memory-size $FN_MEMORY        --environment "Variables={$4}" --query LastModified --output text
  else
    $A lambda create-function --function-name $1 --runtime python3.12 --handler $3        --role arn:aws:iam::$ACCOUNT:role/$2 --zip-file fileb://build/function.zip --timeout $FN_TIMEOUT --memory-size $FN_MEMORY        --environment "Variables={$4}" --tags $TAGS --query FunctionArn --output text
  fi
  $A lambda wait function-active-v2 --function-name $1
  $A lambda wait function-updated-v2 --function-name $1
}
echo "== Lambda API: $FN"
deploy_fn $FN $ROLE handler.lambda_handler "TABLE_NAME=$TABLE,QUEUE_URL=$QUEUE_URL"
echo "== Lambda przetwarzająca: $WFN"
deploy_fn $WFN $WROLE worker.lambda_handler "TABLE_NAME=$TABLE"

echo "== Powiązanie SQS -> $WFN (partia 5, ReportBatchItemFailures)"
ESM=$($A lambda list-event-source-mappings --function-name $WFN --event-source-arn $QUEUE_ARN --query 'EventSourceMappings[0].UUID' --output text)
if [ "$ESM" = "None" ] || [ -z "$ESM" ]; then
  ESM=$($A lambda create-event-source-mapping --function-name $WFN --event-source-arn $QUEUE_ARN         --batch-size 5 --function-response-types ReportBatchItemFailures --query UUID --output text)
fi
echo "$ESM" > build/esm-uuid.txt; echo "$QUEUE_URL" > build/queue-url.txt
echo "ESM $ESM"

FN_ARN=arn:aws:lambda:$REGION:$ACCOUNT:function:$FN
# AWS: HTTP API (apigatewayv2). LocalStack (darmowa licencja nie ma apigatewayv2): REST API z integracją proxy.
API_TYPE=${API_TYPE:-$([ -n "$ENDPOINT" ] && echo rest || echo http)}
if [ "$API_TYPE" = http ]; then
  echo "== HTTP API: $API"
  API_ID=$($A apigatewayv2 get-apis --query "Items[?Name=='$API'].ApiId | [0]" --output text)
  if [ "$API_ID" = "None" ] || [ -z "$API_ID" ]; then
    API_ID=$($A apigatewayv2 create-api --name $API --protocol-type HTTP --tags $TAGS --query ApiId --output text)
    INT_ID=$($A apigatewayv2 create-integration --api-id $API_ID --integration-type AWS_PROXY --payload-format-version 2.0              --integration-uri $FN_ARN --query IntegrationId --output text)
    # Dostęp do tras: NONE (publiczne) - do zmiany na AWS_IAM, jeśli tak ustali prowadzący
    $A apigatewayv2 create-route --api-id $API_ID --route-key 'POST /requests' --target integrations/$INT_ID --authorization-type NONE --query RouteKey --output text
    $A apigatewayv2 create-route --api-id $API_ID --route-key 'GET /requests/{id}' --target integrations/$INT_ID --authorization-type NONE --query RouteKey --output text
    $A apigatewayv2 create-stage --api-id $API_ID --stage-name '$default' --auto-deploy --query StageName --output text
    $A lambda add-permission --function-name $FN --statement-id apigw-invoke --action lambda:InvokeFunction        --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:$REGION:$ACCOUNT:$API_ID/*/*" >/dev/null
  fi
  # Adres jest publiczny, więc ograniczamy ruch (koszt i nadużycia); ponad limit API Gateway zwraca 429.
  $A apigatewayv2 update-stage --api-id $API_ID --stage-name '$default' \
    --default-route-settings ThrottlingRateLimit=5,ThrottlingBurstLimit=20 --query DefaultRouteSettings --output json
  URL="https://$API_ID.execute-api.$REGION.amazonaws.com"
else
  echo "== REST API (proxy do Lambdy): $API"
  STAGE=dev
  API_ID=$($A apigateway get-rest-apis --query "items[?name=='$API'].id | [0]" --output text)
  if [ "$API_ID" = "None" ] || [ -z "$API_ID" ]; then
    API_ID=$($A apigateway create-rest-api --name $API --tags $TAGS --query id --output text)
    ROOT=$($A apigateway get-resources --rest-api-id $API_ID --query "items[?path=='/'].id | [0]" --output text)
    R_REQ=$($A apigateway create-resource --rest-api-id $API_ID --parent-id $ROOT --path-part requests --query id --output text)
    R_ID=$($A apigateway create-resource --rest-api-id $API_ID --parent-id $R_REQ --path-part '{id}' --query id --output text)
    INV=arn:aws:apigateway:$REGION:lambda:path/2015-03-31/functions/$FN_ARN/invocations
    for pair in "POST $R_REQ" "GET $R_ID"; do
      set -- $pair
      $A apigateway put-method --rest-api-id $API_ID --resource-id $2 --http-method $1 --authorization-type NONE >/dev/null
      $A apigateway put-integration --rest-api-id $API_ID --resource-id $2 --http-method $1 --type AWS_PROXY          --integration-http-method POST --uri $INV >/dev/null
      echo "trasa $1 -> $FN"
    done
    $A apigateway create-deployment --rest-api-id $API_ID --stage-name $STAGE --query id --output text
    $A lambda add-permission --function-name $FN --statement-id apigw-invoke --action lambda:InvokeFunction        --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:$REGION:$ACCOUNT:$API_ID/*/*" >/dev/null
  fi
  URL="http://$API_ID.execute-api.localhost.localstack.cloud:${ENDPOINT##*:}/$STAGE"
fi
echo "$URL" > build/api-url.txt
echo "== GOTOWE. Adres API: $URL"
