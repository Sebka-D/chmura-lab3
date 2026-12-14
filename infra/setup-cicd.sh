#!/usr/bin/env bash
# Lab 7 - jednorazowa konfiguracja AWS dla GitHub Actions: prywatne ECR + dostawca OIDC + rola wdrożeniowa.
# Wymaga prawdziwego konta AWS (aws login / aws configure) i wcześniejszego:  ENDPOINT= ACCOUNT=<id> bash infra/deploy.sh
set -euo pipefail
export MSYS_NO_PATHCONV=1 AWS_PAGER=""
REGION=${REGION:-eu-central-1}; REPO=chmura-sd-rules; ROLE=chmura-sd-github-deploy
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')
PROVIDER=arn:aws:iam::$ACCOUNT:oidc-provider/token.actions.githubusercontent.com
mkdir -p build/iam
for f in github-trust github-role-policy; do sed "s/000000000000/$ACCOUNT/g; s/eu-central-1/$REGION/g" infra/$f.json > build/iam/$f.json; done

aws ecr describe-repositories --region $REGION --repository-names $REPO >/dev/null 2>&1 || \
aws ecr create-repository --region $REGION --repository-name $REPO --image-tag-mutability IMMUTABLE \
  --tags Key=projekt,Value=chmura-uwb Key=wlasciciel,Value=sd Key=lab,Value=07 --query repository.repositoryUri --output text
aws iam get-open-id-connect-provider --open-id-connect-provider-arn $PROVIDER >/dev/null 2>&1 || \
aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com --client-id-list sts.amazonaws.com
if aws iam get-role --role-name $ROLE >/dev/null 2>&1; then
  aws iam update-assume-role-policy --role-name $ROLE --policy-document file://build/iam/github-trust.json
else
  aws iam create-role --role-name $ROLE --assume-role-policy-document file://build/iam/github-trust.json \
    --tags Key=projekt,Value=chmura-uwb Key=wlasciciel,Value=sd --query Role.Arn --output text
fi
aws iam put-role-policy --role-name $ROLE --policy-name wdrozenie --policy-document file://build/iam/github-role-policy.json

echo "Konfiguracja repozytorium GitHub (numer konta i adres API jako sekrety, żeby nie było ich w publicznych logach):"
echo "  gh secret set AWS_ACCOUNT_ID            # numer konta AWS"
echo "  gh secret set API_URL < build/api-url.txt"
echo "  gh variable set AWS_REGION --body $REGION"
echo "  gh variable set KNOWN_REQUEST_ID --body <UUID zakończonego zlecenia>"
echo "  gh variable set AWS_DEPLOY --body true  # włącza wdrożenie na AWS"
