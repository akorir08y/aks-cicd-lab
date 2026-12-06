#!/usr/bin/env bash
# Creates the whole lab: resource group, ACR, AKS (free tier, 1 small node, autoscaler 1-2),
# namespaces, and the Traefik ingress controller.
# Run from the repo root in a shell where `az login` has been done (Cloud Shell works well).
set -euo pipefail

LOCATION="${LOCATION:-southafricanorth}"     # fall back to westeurope / northeurope if capacity is short
NODE_SIZE="${NODE_SIZE:-Standard_B2s}"       # ~2 vCPU / 4 GiB burstable. Use Standard_B2ms if scheduling is tight.
RG="${RG:-rg-aks-lab}"
CLUSTER="${CLUSTER:-aks-lab}"
SUB_ID="$(az account show --query id -o tsv)"
ACR_NAME="${ACR_NAME:-acraks$(echo "$SUB_ID" | tr -d '-' | cut -c1-10)}"

echo ">> Subscription: $SUB_ID | region: $LOCATION | node size: $NODE_SIZE | ACR: $ACR_NAME"

echo ">> Checking that $NODE_SIZE is available in $LOCATION"
RESTRICTIONS="$(az vm list-skus --location "$LOCATION" --size "$NODE_SIZE" --resource-type virtualMachines --query "[0].restrictions" -o json 2>/dev/null || echo null)"
if [ "$RESTRICTIONS" != "[]" ]; then
  echo "WARNING: $NODE_SIZE may be restricted in $LOCATION (restrictions: $RESTRICTIONS)."
  echo "         Try another LOCATION or NODE_SIZE (e.g. Standard_B2s_v2). Continuing in 10s, Ctrl+C to stop."
  sleep 10
fi

echo ">> Registering resource providers (first use on a new subscription)"
for p in Microsoft.ContainerService Microsoft.ContainerRegistry Microsoft.Network Microsoft.Compute; do
  az provider register --namespace "$p" --wait
done

echo ">> Resource group + Container Registry (Basic)"
az group create -n "$RG" -l "$LOCATION" -o none
az acr create -g "$RG" -n "$ACR_NAME" --sku Basic -o none

echo ">> AKS cluster (Free tier control plane, ~5-10 minutes)"
if az aks show -g "$RG" -n "$CLUSTER" >/dev/null 2>&1; then
  echo "Cluster $CLUSTER already exists, skipping creation."
else
  az aks create -g "$RG" -n "$CLUSTER" -l "$LOCATION" \
    --tier free \
    --node-count 1 --node-vm-size "$NODE_SIZE" --node-osdisk-size 32 \
    --enable-cluster-autoscaler --min-count 1 --max-count 2 \
    --cluster-autoscaler-profile scan-interval=20s scale-down-unneeded-time=5m \
    --network-plugin azure --network-plugin-mode overlay --network-dataplane cilium \
    --enable-aad --enable-azure-rbac \
    --enable-oidc-issuer --enable-workload-identity \
    --attach-acr "$ACR_NAME" \
    --generate-ssh-keys -o none
fi

AKS_ID="$(az aks show -g "$RG" -n "$CLUSTER" --query id -o tsv)"

echo ">> Giving you cluster-admin through Azure RBAC"
ME="$(az ad signed-in-user show --query id -o tsv)"
az role assignment create --assignee-object-id "$ME" --assignee-principal-type User \
  --role "Azure Kubernetes Service RBAC Cluster Admin" --scope "$AKS_ID" -o none

echo ">> Fetching kubeconfig"
command -v kubelogin >/dev/null || sudo az aks install-cli
az aks get-credentials -g "$RG" -n "$CLUSTER" --overwrite-existing
kubelogin convert-kubeconfig -l azurecli

echo ">> Waiting for the role assignment to propagate"
for i in $(seq 1 30); do
  kubectl get ns >/dev/null 2>&1 && break
  sleep 10
done

echo ">> Namespaces, quotas, Pod Security"
kubectl apply -f infra/namespaces.yaml

echo ">> Traefik ingress controller"
helm repo add traefik https://traefik.github.io/charts >/dev/null
helm repo update >/dev/null
helm upgrade --install traefik traefik/traefik -n traefik --create-namespace \
  -f infra/traefik-values.yaml --wait --timeout 5m

echo ">> Waiting for the public IP"
INGRESS_IP=""
for i in $(seq 1 40); do
  INGRESS_IP="$(kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
  [ -n "$INGRESS_IP" ] && break
  sleep 10
done

cat > .lab-env <<ENV
RG=$RG
CLUSTER=$CLUSTER
ACR_NAME=$ACR_NAME
LOCATION=$LOCATION
INGRESS_IP=$INGRESS_IP
ENV

echo
echo "================ DONE ================"
echo "Resource group : $RG"
echo "Cluster        : $CLUSTER"
echo "ACR            : $ACR_NAME"
echo "Ingress IP     : ${INGRESS_IP:-<not ready yet: kubectl -n traefik get svc traefik>}"
echo "Saved to .lab-env. Next: ./infra/github-oidc.sh <owner/repo>"
