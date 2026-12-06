#!/usr/bin/env bash
# Lets GitHub Actions log in to Azure with OIDC (no stored passwords or keys) and gives it
# only what it needs: push to ACR, fetch cluster credentials, write to the two app namespaces.
# Usage: ./infra/github-oidc.sh <github-owner/repo>
set -euo pipefail

REPO="${1:?usage: $0 <github-owner/repo>}"
# shellcheck disable=SC1091
source .lab-env
SUB_ID="$(az account show --query id -o tsv)"
TENANT_ID="$(az account show --query tenantId -o tsv)"
AKS_ID="$(az aks show -g "$RG" -n "$CLUSTER" --query id -o tsv)"
ACR_ID="$(az acr show -g "$RG" -n "$ACR_NAME" --query id -o tsv)"

echo ">> App registration + service principal"
APP_ID="$(az ad app create --display-name "gh-${CLUSTER}" --query appId -o tsv)"
az ad sp create --id "$APP_ID" -o none

echo ">> Federated credentials for $REPO"
for SUBJECT in "ref:refs/heads/main" "environment:staging" "environment:production"; do
  NAME="gh-$(echo "$SUBJECT" | tr ':/' '--')"
  az ad app federated-credential create --id "$APP_ID" --parameters "{
    \"name\": \"$NAME\",
    \"issuer\": \"https://token.actions.githubusercontent.com\",
    \"subject\": \"repo:${REPO}:${SUBJECT}\",
    \"audiences\": [\"api://AzureADTokenExchange\"]
  }" -o none
done

echo ">> Role assignments (least privilege)"
assign() { az role assignment create --assignee "$APP_ID" --role "$1" --scope "$2" -o none; }
assign "AcrPush" "$ACR_ID"
assign "Azure Kubernetes Service Cluster User Role" "$AKS_ID"
assign "Azure Kubernetes Service RBAC Writer" "${AKS_ID}/namespaces/staging"
assign "Azure Kubernetes Service RBAC Writer" "${AKS_ID}/namespaces/production"

echo "APP_ID=$APP_ID" >> .lab-env

echo
echo "Add these as GitHub repository VARIABLES (Settings > Secrets and variables > Actions > Variables):"
echo "  AZURE_CLIENT_ID       = $APP_ID"
echo "  AZURE_TENANT_ID       = $TENANT_ID"
echo "  AZURE_SUBSCRIPTION_ID = $SUB_ID"
echo "  ACR_NAME              = $ACR_NAME"
echo "  AZ_RESOURCE_GROUP     = $RG"
echo "  AKS_CLUSTER           = $CLUSTER"
echo "  INGRESS_IP            = $INGRESS_IP"
echo
echo "Then create GitHub Environments named 'staging' and 'production' (add a required reviewer on production)."
