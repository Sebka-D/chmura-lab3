#!/usr/bin/env bash
# Lab 4 - wdrożenie: DynamoDB + rola wykonawcza + Lambda API + HTTP API (2 trasy)
# Uruchom z katalogu repo:  bash infra/deploy.sh      (LocalStack; dla AWS: ENDPOINT= ACCOUNT=<id> bash infra/deploy.sh)
set -euo pipefail
export MSYS_NO_PATHCONV=1
REGION=${REGION:-eu-central-1}
ENDPOINT=${ENDPOINT-http://localhost:4566}
ACCOUNT=${ACCOUNT:-000000000000}
if [ -n "$ENDPOINT" ]; then export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test; EP="--endpoint-url $ENDPOINT"; else EP=""; fi
A="aws $EP --region $REGION"
TABLE=chmura-sd-requests; FN=chmura-sd-api; ROLE=chmura-sd-api-role; API=chmura-sd-http-api
TAGS='projekt=chmura-uwb,wlasciciel=sd,lab=04'

echo "== DynamoDB: $TABLE (klucz partycji requestId, on-demand)"
$A dynamodb describe-table --table-name $TABLE >/dev/null 2>&1 || \
$A dynamodb create-table --table-name $TABLE --billing-mode PAY_PER_REQUEST \
   --attribute-definitions AttributeName=requestId,AttributeType=S --key-schema AttributeName=requestId,KeyType=HASH \
   --tags Key=projekt,Value=chmura-uwb Key=wlasciciel,Value=sd Key=lab,Value=04 --query 'TableDescription.TableArn' --output text
$A dynamodb wait table-exists --table-name $TABLE

echo "== Rola wykonawcza: $ROLE"
$A iam get-role --role-name $ROLE >/dev/null 2>&1 || \
$A iam create-role --role-name $ROLE --assume-role-policy-document file://infra/lambda-trust.json --query Role.Arn --output text
$A iam put-role-policy --role-name $ROLE --policy-name dynamodb-i-logi --policy-document file://infra/api-role-policy.json

echo "== Lambda: $FN"
rm -f build/function.zip; mkdir -p build
python -c "import zipfile; z=zipfile.ZipFile('build/function.zip','w'); z.write('app/handler.py','handler.py'); z.close()"
if $A lambda get-function --function-name $FN >/dev/null 2>&1; then
  $A lambda update-function-code --function-name $FN --zip-file fileb://build/function.zip --query LastModified --output text
else
  $A lambda create-function --function-name $FN --runtime python3.12 --handler handler.lambda_handler \
     --role arn:aws:iam::$ACCOUNT:role/$ROLE --zip-file fileb://build/function.zip --timeout 10 \
     --environment "Variables={TABLE_NAME=$TABLE,API_VERSION=1.0}" --tags $TAGS --query FunctionArn --output text
fi
$A lambda wait function-active-v2 --function-name $FN
$A lambda wait function-updated-v2 --function-name $FN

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
  URL="http://$API_ID.execute-api.localhost.localstack.cloud:4566/$STAGE"
fi
echo "$URL" > build/api-url.txt
echo "== GOTOWE. Adres API: $URL"
