# Clanker9000

Self-hosted [LibreChat](https://github.com/danny-avila/LibreChat) for Veltha, on GCP.
Claude (Anthropic) via the native API, Google sign-in locked to `@veltha.ai`,
self-hosted SearXNG web search with Firecrawl-cloud scraping, all defined as
Terraform + Docker Compose.

- **URL:** https://chat.veltha.ai
- **Login:** Google, restricted to `@veltha.ai`
- **Host:** one hardened `e2-small` VM in a dedicated GCP project (~$13/mo)

---

## Architecture

```
            Internet (443/80)
                  |
              [ Caddy ]  auto-TLS + security headers      (edge network)
                  |
            [ LibreChat ]                                  (edge + internal)
             /    |     \
      [Mongo] [Meili] [SearXNG] -> upstream search engines (internal network)
                  \
                   Firecrawl-cloud (scraping, off-box) + Anthropic API
```

- **Data** lives in Docker named volumes on a **separate persistent disk**
  (Docker's data-root is moved there at boot), so the VM is disposable.
- **App secrets** (`CREDS_KEY`, `JWT_*`, etc.) are **generated on first boot**
  and stored in Secret Manager. They never appear in Terraform state.
- **SSH** is only reachable through GCP IAP (no public port 22).
- Mongo/Meili/SearXNG are never published to the host.

## Repo layout

```
terraform/   GCP project, VM, network, IAM, Secret Manager, snapshots
compose/     docker-compose.yml, Caddyfile, librechat.yaml, searxng/, .env.example
scripts/     startup.sh (runs on the VM at boot)
branding/    logo + favicon overrides (optional)
```

---

## Deploy

### Prerequisites
- `gcloud` authenticated: `gcloud auth login`
- Terraform >= 1.6
- An existing GCP project (`veltha-chat-prod`) with **billing enabled** and Owner/Editor on it
- A Firecrawl-cloud account and a Google Cloud Console session

### 1. Bootstrap the Terraform state bucket (once)
Remote state is shared by the team. The bucket can live in the project itself:
```bash
gcloud storage buckets create gs://veltha-chat-prod-tfstate --project=veltha-chat-prod --location=us --uniform-bucket-level-access
gcloud storage buckets update gs://veltha-chat-prod-tfstate --versioning
```

### 2. Configure
```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # set project_id (confirm with: gcloud projects list)
terraform init -backend-config="bucket=veltha-chat-prod-tfstate"
```

### 3. Apply
```bash
terraform plan
terraform apply
```
This creates the project, VM, networking, secrets containers, and uploads the
compose assets. The VM boots and generates its app secrets automatically.
Note the outputs (static IP, SSH command, secret-population commands).

### 4. Create the Google OAuth client
In the **new** project's console → APIs & Services:
1. OAuth consent screen → **Internal** (this is what restricts login to `@veltha.ai`).
2. Credentials → Create OAuth client ID → **Web application**.
3. Authorized redirect URI: `https://chat.veltha.ai/oauth/google/callback`
4. Store the client id/secret (see `terraform output`):
   ```bash
   printf %s 'CLIENT_ID'     | gcloud secrets versions add clanker9000-oauth-client-id     --data-file=- --project <project>
   printf %s 'CLIENT_SECRET' | gcloud secrets versions add clanker9000-oauth-client-secret --data-file=- --project <project>
   ```

### 5. Add the Firecrawl key
```bash
printf %s 'fc-...' | gcloud secrets versions add clanker9000-firecrawl-api-key --data-file=- --project <project>
```

### 6. Apply the new secrets + DNS
- Re-run the startup script so the VM picks up the OAuth/Firecrawl secrets:
  ```bash
  gcloud compute ssh clanker9000 --zone <zone> --project <project> --tunnel-through-iap \
    --command 'sudo google_metadata_script_runner startup'
  ```
- Create the DNS record from `terraform output dns_record_needed`:
  `chat.veltha.ai  A  <static-ip>`
- Wait a minute for Caddy to obtain the TLS cert (DNS must resolve first).

### 7. First login = admin
Open https://chat.veltha.ai and sign in with Google **immediately** — the first
account becomes admin. Then paste your Anthropic API key in the UI.

---

## Day-2 operations

- **Update LibreChat:** bump the pinned image tag in `compose/docker-compose.yml`
  (check https://github.com/danny-avila/LibreChat/releases), `terraform apply`,
  then re-run the startup script (step 6). Pinned tags + manual pulls on purpose;
  no auto-updater.
- **OS patches:** unattended security upgrades are enabled on the VM.
- **Backups:** the data disk is snapshotted daily (14-day retention).
- **Logs:** shipped to Cloud Logging via the VM service account.
- **Add ChatGPT/Gemini/OpenRouter:** uncomment the relevant block in
  `compose/.env.example`, mirror it into the `.env` generation in
  `scripts/startup.sh`, `terraform apply`, re-run startup.
- **Branding:** see `branding/README.md`.
- **Resize:** change `machine_type` in tfvars, `terraform apply` (brief reboot;
  data is safe on its own disk).

## Security notes

- Login is Google-only and domain-locked two ways: OAuth consent screen
  "Internal" + `registration.allowedDomains` / `ALLOWED_DOMAINS`.
- Dedicated least-privilege VM service account (`secretAccessor` on the specific
  secrets, `secretVersionAdder` only on the boot-generated ones, log/metric
  write). The default Compute SA is not used.
- No arbitrary-URL fetcher runs on the VM (scraping is offloaded to
  Firecrawl-cloud), so the cloud-metadata SSRF class is avoided.
- `TRUST_PROXY=1` is set so rate-limiting/bans see the real client IP behind Caddy.
- **If you ever destroy the VM, delete the `chat.veltha.ai` DNS record** to avoid
  subdomain takeover.
- Never commit `.env`, `*.tfvars`, or Terraform state (see `.gitignore`).
