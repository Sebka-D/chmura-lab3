#!/usr/bin/env bash
# Usuwa z konta AWS WSZYSTKIE zasoby projektu chmura-sd. Uruchom dopiero po odbiorze projektu:
#   POTWIERDZAM=tak bash infra/sprzatanie-aws.sh
set -uo pipefail
[ "${POTWIERDZAM:-}" = tak ] || { echo "To usunie cały projekt z AWS. Uruchom z POTWIERDZAM=tak"; exit 1; }
export MSYS_NO_PATHCONV=1 AWS_PAGER="" AWS_DEFAULT_REGION=${REGION:-eu-central-1}
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r') || exit 1
q() { "$@" --output text | tr -d '\r' | sed 's/^None$//'; }
gh variable set AWS_DEPLOY --body false || true   # pipeline wraca do wariantu lokalnego

for id in $(q aws apigatewayv2 get-apis --query "Items[?Name=='chmura-sd-http-api'].ApiId"); do aws apigatewayv2 delete-api --api-id $id; done
for id in $(q aws lambda list-event-source-mappings --function-name chmura-sd-worker --query 'EventSourceMappings[].UUID'); do aws lambda delete-event-source-mapping --uuid $id >/dev/null; done
for f in chmura-sd-api chmura-sd-worker; do aws lambda delete-function --function-name $f; aws logs delete-log-group --log-group-name /aws/lambda/$f; done
for n in chmura-sd-orders chmura-sd-orders-dlq; do aws sqs delete-queue --queue-url "$(q aws sqs get-queue-url --queue-name $n --query QueueUrl)"; done
aws dynamodb delete-table --table-name chmura-sd-requests >/dev/null
aws ecr delete-repository --repository-name chmura-sd-rules --force >/dev/null
for b in $(q aws s3api list-buckets --query "Buckets[?starts_with(Name,'chmura-sd-zlecenia-')].Name"); do aws s3 rb "s3://$b" --force; done
for r in chmura-sd-api-role chmura-sd-worker-role chmura-sd-github-deploy lab3-reader-sd; do
  for p in $(q aws iam list-role-policies --role-name $r --query PolicyNames); do aws iam delete-role-policy --role-name $r --policy-name $p; done
  aws iam delete-role --role-name $r
done
for k in $(q aws iam list-access-keys --user-name chmura-sd-reader --query 'AccessKeyMetadata[].AccessKeyId'); do aws iam delete-access-key --user-name chmura-sd-reader --access-key-id $k; done
aws iam delete-user-policy --user-name chmura-sd-reader --policy-name przyjecie-roli; aws iam delete-user --user-name chmura-sd-reader
aws iam delete-open-id-connect-provider --open-id-connect-provider-arn arn:aws:iam::$ACCOUNT:oidc-provider/token.actions.githubusercontent.com
echo "Gotowe. Alarm kosztów zostaje; usuń go na końcu w Billing -> Budgets. Sprawdź też rachunek w Billing."
