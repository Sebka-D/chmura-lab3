#!/usr/bin/env bash
# Pokaz na odbiorze (POKAZ.cmd): najpierw AWS, potem Kubernetes. Nie nadpisuje dowodów z repozytorium.
cd "$(dirname "$0")/.."; export AWS_PAGER="" MSYS_NO_PATHCONV=1; mkdir -p build/lab8
KIND=$(command -v kind || ls "$HOME"/AppData/Local/Microsoft/WinGet/Packages/Kubernetes.kind*/kind.exe | head -1)
aws sts get-caller-identity >/dev/null 2>&1 || aws login || exit 1
docker info >/dev/null 2>&1 || { echo "Włącz Docker Desktop i uruchom pokaz ponownie."; exit 1; }
echo "################ CZĘŚĆ B: AWS ################"; OUT=build/lab8/pokaz-aws.txt bash scripts/lab8-aws.sh || exit 1
echo; echo "################ CZĘŚĆ A: KUBERNETES ################"
if "$KIND" get clusters 2>/dev/null | grep -q '^chmura-sd'; then docker start chmura-sd-control-plane >/dev/null
else "$KIND" create cluster --config k8s/kind-cluster.yaml --wait 180s || exit 1; fi
kubectl config use-context kind-chmura-sd >/dev/null
for _ in $(seq 1 60); do kubectl get serviceaccount default -n default >/dev/null 2>&1 && break; sleep 2; done
OUT=build/lab8/pokaz-k8s.txt bash scripts/lab8-k8s.sh
