#!/usr/bin/env bash
# Lab 8, część A: obraz 1.1 -> 1.2 -> rollback do 1.1 w lokalnym klastrze kind. Dowód: dowody/lab8-k8s.txt
# Przed uruchomieniem:  kind create cluster --config k8s/kind-cluster.yaml --wait 180s
# Wymaga obrazów z ECR w lokalnym Dockerze (docker pull) i zalogowanego AWS CLI.
set -euo pipefail
export MSYS_NO_PATHCONV=1 AWS_PAGER=""
V1=da71ac0ad6c1b86168bd7b41e721d78e7e657b80; V2=a684ab3dfb6f2797e51a9219b3a3c5c80d529032
CTX=kind-chmura-sd; URL=http://127.0.0.1:8090; IMG=chmura-sd-rules; OUT=${OUT:-dowody/lab8-k8s.txt}
KIND=$(command -v kind || ls "$HOME"/AppData/Local/Microsoft/WinGet/Packages/Kubernetes.kind*/kind.exe | head -1)
[ "$(kubectl config current-context | tr -d '\r')" = $CTX ] || { echo "Aktywny kontekst to nie $CTX - przerywam"; exit 1; }
K="kubectl --context $CTX -n chmura-sd"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r'); REG=$ACCOUNT.dkr.ecr.eu-central-1.amazonaws.com
mkdir -p build/lab8; : > $OUT
kubectl --context $CTX delete namespace chmura-sd --ignore-not-found --wait >/dev/null   # czysty start: rewizje od 1
log() { echo "$*" | tee -a $OUT; }
run() { log "\$ $*"; "$@" 2>&1 | tr -d '\r' | sed 's/[[:space:]]*$//' | tee -a $OUT; }

log "=== Lab 8 A | $(date '+%Y-%m-%d %H:%M:%S') | kontekst: $(kubectl config current-context | tr -d '\r') ==="; log ""
log "Obrazy z ECR (tag = SHA commita), załadowane do klastra bez numeru konta w nazwie:"
for v in "1.1 $V1" "1.2 $V2"; do
  set -- $v
  docker image inspect $REG/$IMG:$2 >/dev/null
  docker tag $REG/$IMG:$2 $IMG:$2
  docker save --platform linux/amd64 $IMG:$2 -o build/lab8/$1.tar
  "$KIND" load image-archive build/lab8/$1.tar --name chmura-sd >/dev/null 2>&1
  log "  $1  $IMG:$2  $(aws ecr describe-images --region eu-central-1 --repository-name $IMG --image-ids imageTag=$2 --query 'imageDetails[0].imageDigest' --output text | tr -d '\r')"
done
log ""

ready() {  # koniec rolloutu + stare pody faktycznie zniknęły
  run $K rollout status deployment/rules --timeout=120s
  for _ in $(seq 1 30); do [ "$($K get pods -l app=rules --no-headers | grep -c .)" = 2 ] && break; sleep 1; done
  run $K get pods -l app=rules -o custom-columns='POD:.metadata.name,READY:.status.containerStatuses[0].ready,IMAGE:.spec.containers[0].image'
}
ask() {  # to samo żądanie 4 razy (Service rozkłada ruch na 2 pody); każda odpowiedź musi mieć oczekiwaną wersję
  local want=$1 r
  log "\$ curl -X POST $URL/decide -d '{\"sku\":\"SKU-B\",\"quantity\":3}'   (4 razy)"
  for _ in 1 2 3 4; do
    r=$(curl -s --retry 10 --retry-delay 1 --retry-all-errors -X POST $URL/decide -d '{"sku":"SKU-B","quantity":3}'); log "$r"
    [[ $r == *"\"decision\": \"REJECTED\", \"reason\": \"OUT_OF_STOCK\", \"version\": \"$want\""* ]] || { log "BŁĄD: oczekiwano wersji $want"; exit 1; }
  done; log ""
}

log "##### 1. Pierwsza wersja: 1.1 #####"
run kubectl --context $CTX apply -f k8s/rules.yaml
ready; ask 1.1
log "##### 2. Aktualizacja do 1.2 #####"
run $K set image deployment/rules rules=$IMG:$V2
run $K annotate deployment/rules kubernetes.io/change-cause="wersja 1.2 (commit ${V2:0:7})" --overwrite
ready; ask 1.2
run $K rollout history deployment/rules
log "##### 3. Rollback do rewizji 1 #####"
run $K rollout undo deployment/rules --to-revision=1
ready; ask 1.1
run $K rollout history deployment/rules
log "Obraz przypisany do każdej rewizji (ReplicaSet):"
run $K get rs -l app=rules --sort-by=.metadata.annotations.deployment\\.kubernetes\\.io/revision -o custom-columns='REWIZJA:.metadata.annotations.deployment\.kubernetes\.io/revision,PODY:.spec.replicas,OBRAZ:.spec.template.spec.containers[0].image'
log "=== KONIEC: 1.1 -> 1.2 -> 1.1, decyzja bez zmian ==="
