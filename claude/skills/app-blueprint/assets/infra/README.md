# RoadTrip Copilot — infrastructure (Terraform)

Single root module (`infra/`) for one environment, in `eastus2`, subscription
`c49edb83-3b90-4a88-9fed-6b622851c4a6`. Remote state is in Azure Storage with Entra ID auth
(no account keys). Blob leases handle state locking.

## What gets created (RG `rg-roadtrip-copilot`)

| Resource | Name | Notes |
|---|---|---|
| Log Analytics + App Insights | `rtc-law`, `rtc-appi` | 1 GB/day cap, workspace-based AI |
| Container Registry | `rtcacr<sfx>` | Basic, admin user disabled, pulled with the UAMI |
| User-assigned identity | `rtc-uami` | Used by every workload (`AZURE_CLIENT_ID`) |
| Cosmos DB (NoSQL, serverless) | `rtc-cosmos-<sfx>` | Session consistency, **local auth disabled**, db `roadtrip`: `users` (/id), `trips` (/tripId), `cache` (/key) — all with default TTL -1 (per-doc `ttl`), spatial indexes `/location/?`, `/point/?` |
| Storage | `rtcst<sfx>` | StorageV2 LRS, TLS1.2, **shared key disabled**, queue `tasks`, private container `uploads` |
| Web PubSub | `rtc-wps-<sfx>` | `Free_F1` (set `-var webpubsub_sku=Standard_S1` if the subscription's free slot is taken), local auth disabled |
| Communication Services + Email | `rtc-acs-<sfx>`, `rtc-email-<sfx>` | Azure-managed domain; sender `DoNotReply@<guid>.azurecomm.net` |
| Key Vault | `rtc-kv-<sfx>` | RBAC mode, 7-day soft delete; 26 secret entries (placeholder `unset`) |
| Container Apps env + app | `rtc-cae`, `rtc-web` | Consumption workload profile, external ingress, KV secret refs via UAMI |
| Container Apps Jobs | `rtc-scheduler`, `rtc-worker` | only when `deploy_jobs=true` (cron `*/5`; KEDA `azure-queue` scaler using the UAMI) |
| Budget | `rtc-monthly-budget` | $100/month, e-mail at 50/80/100 % |

RBAC: the UAMI has AcrPull, Key Vault Secrets User, Storage Queue/Blob Data Contributor, Cosmos DB Built-in
Data Contributor, Web PubSub Service Owner, Communication and Email Service Owner, plus **Azure AI User**
(now shown as "Foundry User") and **Cognitive Services OpenAI User** on the existing Foundry account
`dapa-ai/dapa` (only role assignments are added there). The developer (`developer_object_id`, default =
whoever runs Terraform) gets Cosmos data contributor, Storage Queue/Blob Data Contributor, Key Vault Secrets
Officer and Web PubSub Service Owner, so local dev works with `az login`.

## Usage

```powershell
cd infra

# 1. One-time: remote-state backend (RG rg-roadtrip-tfstate + storage + container) -> writes backend.hcl
.\scripts\bootstrap-state.ps1

# 2. Init (quote the arg in Windows PowerShell, otherwise ".hcl" is split off)
terraform init "-backend-config=backend.hcl"

# 3. Validate, plan, review, apply
terraform fmt -recursive
terraform validate
terraform plan "-out=tfplan"
terraform apply tfplan

# 4. Google Cloud (project roadtrip-515520): enable Maps/Places/Routes, create restricted API keys, cap daily
#    quotas (+ budget alert once billing is on) and write the keys into .env. Re-run any time; it is idempotent.
#    It prints the console steps for the OAuth clients (Google has no API for those).
.\scripts\setup-gcp.ps1

# 5. Push real secret values from the repo-root .env into Key Vault (never printed).
#    Generates session/jwt/telegram-webhook secrets and a VAPID pair if missing.
.\scripts\set-secrets.ps1 -Restart

# 6. One-time: GitHub OIDC identity, RBAC, repo variables and the `production` environment for CI/CD.
.\scripts\bootstrap-github-oidc.ps1

# 7. CI (.github/workflows/deploy.yml) builds the image, pushes <acr>.azurecr.io/roadtrip-copilot:<git-sha>,
#    then plans/applies with:
terraform apply -var "app_image=<acr>.azurecr.io/roadtrip-copilot:<sha>" -var app_port=8000 `
                -var revision_suffix=g<short-sha>-<run>-<attempt> -var deploy_jobs=true
```

`terraform output` lists every endpoint/name the app and CI need.

### Current deployment (suffix `d986z`)
- App: https://trips.jatinmadan.com (custom domain on `rtc-web`, managed certificate; bound in the portal, so
  Terraform keeps it). `terraform output -raw app_fqdn` is the default host, which serves the same app.
- ACR: `rtcacrd986z.azurecr.io` · Key Vault: `rtc-kv-d986z` · UAMI client id `7fdec069-10f8-4e1a-a0d1-778558bf86d4`
- State: `rg-roadtrip-tfstate` / `rtctfstatef32f9813` / `tfstate` / `roadtrip-copilot.tfstate`
- Google Cloud: project `roadtrip-515520`; API keys `roadtrip-browser` (Maps JS, referrer-locked),
  `roadtrip-server` (Places + Routes), `roadtrip-ios` (Maps SDK for iOS, bundle `com.jatmadan.roadtrip`)

### How to verify
```powershell
$env:TF_VAR_custom_base_url = gh variable get PUBLIC_BASE_URL 2>$null   # same BASE_URL as CI (empty if unset)
terraform plan -detailed-exitcode   # exit 0 = no drift
Invoke-WebRequest (terraform output -raw app_url) -UseBasicParsing | Select StatusCode   # 200
.\scripts\set-secrets.ps1 -WhatIf   # shows which secrets would be written, writes nothing
```

### Notes
- **Image updates go through Terraform** (`app_image` var). A bare `az containerapp update --image` would be
  rolled back to the variable value by the next apply.
- **Local applies after CI has deployed** must pass the deployed image, or Terraform reverts to the placeholder
  (port 80) and deletes the jobs, and the `PUBLIC_BASE_URL` repo variable, or BASE_URL falls back to the default host:
  ```powershell
  $img = az containerapp show -n rtc-web -g rg-roadtrip-copilot --query "properties.template.containers[0].image" -o tsv
  $env:TF_VAR_custom_base_url = gh variable get PUBLIC_BASE_URL 2>$null
  terraform plan "-out=tfplan" -var "app_image=$img" -var app_port=8000 -var deploy_jobs=true
  ```
  Prefer letting CI apply (push to `main`, or Actions → Deploy → Run workflow).
- The default `app_image` is the Microsoft quickstart placeholder (`:latest`) — only for the first apply
  before CI has pushed a SHA-tagged image. Probes on `/healthz` are enabled only when `app_port == 8000`.
- `BASE_URL` is computed as `https://rtc-web.<environment default domain>` (avoids the app ↔ BASE_URL cycle);
  a `check` block asserts it equals the real ingress FQDN. `custom_base_url` overrides it for a custom domain; CI
  passes the `PUBLIC_BASE_URL` repo variable (`gh variable set PUBLIC_BASE_URL --body https://<domain>`) and checks
  `<PUBLIC_BASE_URL>/healthz` after deploying. `BASE_URL` only feeds links sent outside a request (notifications,
  the Telegram webhook): redirects are relative, and the sign-in callback, invite and location links use the host
  the client used, so the app works on every domain bound to it.
- Key Vault secret values are owned by `set-secrets.ps1` (`ignore_changes = [value]`). Until it runs, the
  app sees the literal string `unset` for those settings.
- If CI runs Terraform with its own service principal, set `TF_VAR_developer_object_id` to the developer's
  object id so the developer's data-plane grants are not moved to the CI principal (deploy.yml does this from the
  `DEVELOPER_OBJECT_ID` repo variable). See *CI/CD identity* below for the CI principal's rights.

## CI/CD identity (GitHub OIDC)

`.\scripts\bootstrap-github-oidc.ps1` (idempotent, re-run any time) creates the Entra app **`gh-roadtrip-copilot`**
(client id `364fc37c-e419-4c9c-b9ee-19a2f37e057f`, SP object id `fd7dbbd4-86fb-469c-9dbe-630c2cc587d3`) with
federated credentials only, **no client secret**. The repo was created after 2026-07-15, so GitHub issues *immutable*
OIDC subjects (`repo:stark3998@39112299/roadtrip-copilot@1468028014:...`); the script reads the prefix from the repo
settings and creates subjects for `ref:refs/heads/main`, `pull_request` and `environment:production`.

| Role | Scope | Why |
|---|---|---|
| Contributor | `rg-roadtrip-copilot` | Terraform manages everything in the RG; `az acr` |
| Role Based Access Control Administrator, **conditional** | `rg-roadtrip-copilot` | may only create/delete assignments of AcrPull, Key Vault Secrets User/Officer, Storage Queue/Blob Data Contributor, Web PubSub Service Owner, Communication and Email Service Owner (exactly what `identity.tf` assigns) |
| Role Based Access Control Administrator, **conditional** | Foundry account `dapa-ai/dapa` | only Foundry User + Cognitive Services OpenAI User |
| Storage Blob Data Contributor | tfstate account `rtctfstatef32f9813` | remote state + blob-lease locking |
| AcrPush | `rtcacrd986z` | `docker push` from the runner |
| Key Vault Secrets Officer | `rtc-kv-d986z` | Terraform refreshes/creates the secret entries; deploy reads the Telegram token |
| Reader | subscription | provider registration checks, reading the Foundry role assignments |

The conditional RBAC Administrator is used instead of (unconditioned) User Access Administrator: it cannot grant
Owner/Contributor or any role not listed, and cannot touch locks/policies. If `identity.tf` gains a new role,
add its GUID to `$rgDelegable` in the script and re-run it.

Key Vault data-plane access for whoever runs Terraform: the developer's **Key Vault Secrets Officer** assignment is
the Terraform resource `azurerm_role_assignment.developer_kv_officer` (a `moved` block migrated the former
`deployer_kv_officer` without changes). The CI principal's Secrets Officer is granted out-of-band by the bootstrap
script (Terraform needs it *before* it can refresh the secrets), so local and CI applies never fight over it.

The GitHub `production` environment allows deployments from `main` only. Required reviewers are **not available**
on a private repo under the current GitHub plan, so `deploy.yml` applies unattended; it guards against
deleting/replacing stateful resources (Cosmos, Key Vault, storage, ACR, ...) unless dispatched with
`allow_destructive=true`, and `plan_only=true` gives a review-only run.

## Policy adaptations / deployment notes

The subscription has many Azure Policy assignments (allowed locations, allowed role definitions, storage
secure-transfer, diagnostics audits, …). The deployment was checked against them:

- `Allowed locations-JJ` includes `eastus2` — no change needed.
- `Allowed Role Definitions` denies one specific custom role id only — none of our roles are affected.
- Storage: HTTPS-only + TLS 1.2 + no public blob access already satisfy "Secure Connection to Storage".
- **No policy denials were hit**, so nothing had to be relaxed. Local/key auth is disabled on Cosmos DB,
  Storage (shared key) and Web PubSub as designed; Web PubSub `Free_F1` was available.

Other issues hit during the first deploy (2026-11-22):

- **Container Apps environment took ~55 min** to leave the `Waiting` state, longer than azurerm's
  default 30-min create timeout. The apply timed out while Azure kept provisioning. Fix: wait for
  `Succeeded`, then
  `terraform import azurerm_container_app_environment.main <id>`, and re-apply. `timeouts { create = "90m" }`
  is now set on the environment so this doesn't recur.
- Cosmos automatically adds the `/"_etag"/?` excluded path. Declaring it in Terraform gave a permanent
  diff, so it's left out of the config.
- The Foundry role "Azure AI User" is now displayed as **"Foundry User"**
  (`53ca6127-db72-4b80-b1b0-d745d6d5456d`), so both Foundry roles are assigned by GUID.
