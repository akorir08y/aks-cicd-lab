# AKS CI/CD Lab

A small, cheap, production-style Kubernetes delivery pipeline on **Azure AKS**, built to run on the
Azure free account ($200 credit, 30 days) and to let you **demonstrate every Kubernetes item on your CV**.

```
 git push ─► GitHub Actions
              │  test ─ helm lint ─ Trivy config scan ─ CodeQL (SAST)
              │  build image ─ Trivy image scan ─ push to ACR (tag = commit SHA)
              ▼
         deploy STAGING  ─►  smoke test  ─►  OWASP ZAP baseline (DAST)
              │
              ▼  (manual approval: GitHub Environment "production")
         deploy PRODUCTION ─► smoke test ─► auto-rollback if unhealthy (helm --atomic)

 AKS (Free tier control plane, 1 node, autoscaler 1-2)
   ├─ traefik ns   : Ingress controller + Azure Load Balancer (one public IP)
   ├─ staging ns   : webapp (HPA 1-3, load endpoint enabled)
   ├─ production ns: webapp (HPA 2-4, PDB, load endpoint disabled)
   └─ drills ns    : scratch space for break-things exercises
```

Staging and production share one cluster on purpose, to stay cheap. Namespaces, quotas, RBAC scoped per
namespace and Pod Security separate them. For real customers you would use separate clusters.

---

## Cost (estimates, verify in the Azure Pricing Calculator)

| Item | Approx. per 30 days |
|---|---|
| AKS control plane, Free tier (no SLA) | $0 |
| 1 x Standard_B2s node (2 vCPU, 4 GiB) | ~$30 |
| 32 GB OS disk | ~$2-3 |
| Standard Load Balancer + 2 public IPs (AKS outbound + Traefik) | ~$20-25 |
| Container Registry, Basic | ~$5 |
| **Total, 24/7** | **~$55-70** |

That leaves comfortable headroom under $200 for a second node during autoscaler drills (a couple of
dollars per day while it exists). Biggest levers: delete the lab when done, and delete the
`pending-scaleup` drill as soon as you have watched the autoscaler.

Cost control checklist:
1. Create a **budget alert** (Cost Management > Budgets) at $100 and $150.
2. Between study sessions you can run `az aks stop -g rg-aks-lab -n aks-lab` (compute stops; the load
   balancer and IPs still bill) and `az aks start ...` later.
3. When finished: `./infra/teardown.sh`.

---

## Setup (about 30-45 minutes the first time)

**Prerequisites:** Azure account, GitHub account, Azure CLI, Helm, kubectl (Azure Cloud Shell has all of them).

1. **Create a public GitHub repo** and push this folder to it (public makes CodeQL free; no secrets live in the repo).
2. **Create the infrastructure** (from the repo root, after `az login`):
   ```bash
   ./infra/bootstrap.sh
   ```
   If the VM size is unavailable in your region: `LOCATION=westeurope ./infra/bootstrap.sh`
   or `NODE_SIZE=Standard_B2s_v2 ./infra/bootstrap.sh`. If pods are tight on memory use `NODE_SIZE=Standard_B2ms` (~2x cost).
3. **Let GitHub deploy without passwords (OIDC):**
   ```bash
   ./infra/github-oidc.sh <your-github-user>/<repo>
   ```
   Add the printed values as **repository variables**. Then create GitHub **Environments** `staging` and
   `production`, and add yourself as a required reviewer on `production`.
4. **Push to `main`.** The pipeline runs. Approve the production deployment when prompted.
5. Open `http://app.<INGRESS_IP>.nip.io` and `http://staging.<INGRESS_IP>.nip.io`
   (nip.io is a free wildcard DNS service that turns an IP into a hostname, so no domain purchase is needed).

> The CLI flags in `bootstrap.sh` were written against current AKS docs, but Azure CLI flags change.
> If `az aks create` complains, run `az aks create --help` and adjust.

---

## What each piece is for (and the interview question it answers)

| CV claim / question | Where to see it in this repo |
|---|---|
| Deployments, rolling updates, rollback (Q25) | `templates/deployment.yaml` (maxSurge 1, maxUnavailable 0), `helm history`, `rollback.yml` |
| Services: ClusterIP / LB, Ingress (Q21, Q22) | `templates/service.yaml`, `templates/ingress.yaml`, Traefik LoadBalancer in `infra/` |
| ConfigMaps, checksum restart (Q23) | `templates/configmap.yaml`, `checksum/config` annotation |
| Probes: startup, liveness, readiness (Q24) | `templates/deployment.yaml`, `values.yaml` `probes:` |
| Requests vs limits, OOMKilled, throttling (Q26) | `values.yaml` `resources:`, `drills/oomkill.yaml` |
| HPA (Q17) | `templates/hpa.yaml`, `/burn` endpoint in staging |
| Cluster Autoscaler (Q17, Q18) | `--enable-cluster-autoscaler` in `bootstrap.sh`, `drills/pending-scaleup.yaml` |
| Pending / CrashLoopBackOff / ImagePull (Q18, Q19) | `drills/*.yaml` |
| RBAC, least privilege (Q27) | Azure RBAC roles scoped per namespace in `github-oidc.sh` |
| Non-root, read-only fs, drop caps (Q39, Q40) | pod and container `securityContext`, Pod Security `restricted` on namespaces |
| Network policies (Q27) | `templates/networkpolicy.yaml`, Cilium dataplane |
| Trivy (Q38, Q42) | `pipeline.yml`: config scan + image scan |
| SAST / DAST (Q31, Q34) | `codeql.yml`, `dast` job (ZAP baseline) |
| Secrets in CI, OIDC (Q30) | no stored credentials: federated identity in `github-oidc.sh` |
| Helm (Q92) | whole `helm/webapp` chart, `--atomic` upgrades, per-environment values files |
| Cluster upgrades (Q28) | `az aks get-upgrades`, `az aks upgrade` (Free tier supports it) |
| Pod disruption budget, spread (Q25) | `templates/pdb.yaml` (prod), `topologySpreadConstraints` |

---

## Kubernetes drills (do these; each one is an interview story)

Get access first: `az aks get-credentials -g rg-aks-lab -n aks-lab && kubelogin convert-kubeconfig -l azurecli`

**1. Rollout and rollback**
```bash
kubectl -n production get deploy,pods,hpa,pdb,ingress
helm history webapp -n production
kubectl -n production rollout status deploy/webapp
# Trigger the rollback workflow from the Actions tab, or:
helm rollback webapp -n production --wait
```

**2. A bad release rolls itself back (`--atomic`)**
```bash
SHA=$(helm get values webapp -n staging -o json | python3 -c "import sys,json;print(json.load(sys.stdin)['image']['tag'])")
. .lab-env
helm upgrade webapp helm/webapp -n staging -f helm/webapp/values-staging.yaml \
  --set image.repository=$ACR_NAME.azurecr.io/webapp --set image.tag=$SHA \
  --set ingress.host=staging.$INGRESS_IP.nip.io \
  --set probes.readinessPath=/nope --atomic --wait --timeout 2m
helm history webapp -n staging      # shows the failed revision and the automatic rollback
```

**3. HPA under load**
```bash
. .lab-env
kubectl -n staging get hpa -w &
seq 1 3000 | xargs -P 30 -I{} curl -s -o /dev/null "http://staging.$INGRESS_IP.nip.io/burn?ms=300"
```
Watch replicas climb from 1 toward 3, then fall back after load stops (about 2 minutes).

**4. Cluster Autoscaler**
```bash
kubectl apply -f drills/pending-scaleup.yaml
kubectl -n drills get pods -w         # some pods go Pending
kubectl -n drills describe pod <pending-pod>   # "Insufficient cpu" then "TriggeredScaleUp"
kubectl get nodes -w                  # a second node appears in a few minutes
kubectl delete -f drills/pending-scaleup.yaml  # node disappears after ~5-10 min
```

**5. Debugging stories**
```bash
kubectl apply -f drills/crashloop.yaml    # CrashLoopBackOff: logs --previous, describe
kubectl apply -f drills/oomkill.yaml      # OOMKilled: describe pod, exit code 137
kubectl apply -f drills/imagepull.yaml    # ImagePullBackOff: Events
kubectl delete ns drills --wait=false     # cleanup (re-apply infra/namespaces.yaml to recreate)
```

**6. Security controls actually block things**
```bash
# Pod Security 'restricted' rejects a root container in production:
kubectl -n production run root --image=nginx
# NetworkPolicy: a pod outside the ingress namespace cannot reach the app (expect a timeout):
kubectl run tmp -n default --rm -it --restart=Never --image=busybox:1.36 -- wget -qO- -T 3 http://webapp.staging
# Secrets are only base64:
kubectl -n drills create secret generic demo --from-literal=password=hunter2
kubectl -n drills get secret demo -o jsonpath='{.data.password}' | base64 -d
# RBAC:
kubectl auth can-i create deployments -n production
```

**7. Inspect what Helm rendered**
```bash
helm template webapp helm/webapp -f helm/webapp/values-production.yaml | less
helm get values webapp -n production
helm get manifest webapp -n production | kubectl diff -f - 
```

---

## Honest production gaps (know these, say them in interviews)

- **No TLS.** The lab uses HTTP on nip.io. For real traffic: buy a domain, install cert-manager, and set
  `ingress.tls.enabled=true` (the chart already supports it). Let's Encrypt via cert-manager is free.
- **Free tier has no SLA** and a single node is a single point of failure. A small real service would use the Standard
  tier (about $73/month for the control plane), at least 2 nodes in different zones, and a paid plan.
- **Monitoring is minimal.** The metrics-server (built into AKS) powers HPA and `kubectl top`. Next step:
  Azure Managed Prometheus + Grafana, or kube-prometheus-stack, plus alerts on restarts, pending pods and 5xx errors.
- **Secrets.** The app has none. For real secrets use Azure Key Vault with the Secrets Store CSI driver and Workload
  Identity (already enabled on the cluster).
- **Ingress choice.** ingress-nginx was retired in March 2026, and Microsoft's support for the managed NGINX add-on
  ended in November 2026. Traefik is maintained and works with plain Ingress. The longer-term direction on AKS is
  the Kubernetes **Gateway API** (application routing add-on with Istio, or Application Gateway for Containers).
- **Supply chain.** Pin third-party GitHub Actions to full commit SHAs (Dependabot is configured to keep them current),
  and consider signing images (cosign) and enforcing policy (Azure Policy / Kyverno).
- **One identity for both environments.** Fine for a lab. Split into separate identities when the team grows.
- **Cluster upgrades.** Plan `az aks upgrade` windows. Check API deprecations first.

---

## Troubleshooting

- **Pods Pending right after deploy:** the node is small. `kubectl describe pod`; try `NODE_SIZE=Standard_B2ms`.
- **`Forbidden` from kubectl in the pipeline:** role assignments can take a few minutes to propagate. Re-run.
  If it persists, give the pipeline identity the `RBAC Admin` role on the namespace scope.
- **Trivy fails the build on a new CVE:** expected behaviour. Rebuild (base image may have a fix), or document an
  exception with an expiry date in `.trivyignore`.
- **ZAP fails:** open the `zap-report` artifact. Warnings do not fail the job; only FAIL-level findings do.
- **Quota errors (`exceeded quota`):** read the namespace quota in `infra/namespaces.yaml`; that is the quota working.
- **Region or VM size unavailable on a free account:** try another region (`westeurope`, `northeurope`) or size.

## Teardown
```bash
./infra/teardown.sh
```
