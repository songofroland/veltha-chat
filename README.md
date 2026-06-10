# Clanker9000

Self-hosted [LibreChat](https://github.com/danny-avila/LibreChat) for Veltha, on GCP.
Claude (Anthropic) via the native API with a shared org key, Google sign-in
locked to `@veltha.ai`, self-hosted SearXNG web search (Firecrawl-cloud scraping,
Jina reranking), and the **Outline** knowledge base via MCP, all defined as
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
                   Anthropic API · Firecrawl-cloud (scrape) · Jina (rerank)
                   · Outline MCP (knowledge base, https streamable-http)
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
- Accounts/keys for: Anthropic (shared org key), Firecrawl-cloud, Jina (free reranker), Outline (personal API token), and a Google Cloud Console session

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
In the project's console → APIs & Services:
1. OAuth consent screen → **Internal** (this is what restricts login to `@veltha.ai`).
2. Credentials → Create OAuth client ID → **Web application**.
3. Authorized redirect URI: `https://chat.veltha.ai/oauth/google/callback`

### 5. Gather the other credentials
- **Anthropic** (shared org key): console.anthropic.com → API Keys (`sk-ant-…`).
- **Firecrawl** (web-search scraping): firecrawl.dev → API key (`fc-…`).
- **Jina** (web-search reranker, required by LibreChat): jina.ai → API key (`jina_…`).
- **Outline** (knowledge base via MCP): Outline → Settings → API & Access → personal key (`ol_api_…`). Enable Settings → AI → **MCP server**; the URL is your workspace URL + `/mcp` (e.g. `https://veltha.getoutline.com/mcp`).

### 6. Store the secrets
Terraform created empty Secret Manager containers in step 3; populate them (skip any you don't use):
```bash
P=veltha-chat-prod
printf %s 'OAUTH_CLIENT_ID'      | gcloud secrets versions add clanker9000-oauth-client-id     --data-file=- --project $P
printf %s 'OAUTH_CLIENT_SECRET'  | gcloud secrets versions add clanker9000-oauth-client-secret --data-file=- --project $P
printf %s 'sk-ant-…'             | gcloud secrets versions add clanker9000-anthropic-api-key   --data-file=- --project $P
printf %s 'fc-…'                 | gcloud secrets versions add clanker9000-firecrawl-api-key   --data-file=- --project $P
printf %s 'jina_…'               | gcloud secrets versions add clanker9000-jina-api-key        --data-file=- --project $P
printf %s 'ol_api_…'             | gcloud secrets versions add clanker9000-outline-api-key     --data-file=- --project $P
printf %s 'https://veltha.getoutline.com/mcp' | gcloud secrets versions add clanker9000-outline-mcp-url --data-file=- --project $P
```
Notes: leave `anthropic-api-key` empty to fall back to per-user keys (entered in the UI). The Outline MCP token grants read+write to your workspace.

### 7. Apply the secrets + DNS
- Re-run the startup script so the VM reads the secrets into `.env` and restarts:
  ```bash
  gcloud compute ssh clanker9000 --zone <zone> --project <project> --tunnel-through-iap \
    --command 'sudo google_metadata_script_runner startup'
  ```
- Create the DNS record from `terraform output dns_record_needed`:
  `chat.veltha.ai  A  <static-ip>` — **DNS-only, not proxied** (a Cloudflare proxy blocks Caddy's cert issuance).
- Wait a minute for Caddy to obtain the TLS cert (DNS must resolve first).

### 8. First login = admin
Open https://chat.veltha.ai and sign in with Google **immediately** — the first
account becomes admin. Claude works out of the box via the shared key (or each
user sets their own in the UI if you left `anthropic-api-key` empty).

---

## Day-2 operations

- **Update LibreChat:** bump the pinned image tag in `compose/docker-compose.yml`
  (check https://github.com/danny-avila/LibreChat/releases) — review the release
  notes first, especially anything touching MCP, auth, or providers — then from
  `terraform/`:
  ```bash
  terraform apply                                  # syncs docker-compose.yml to the assets bucket
  eval "$(terraform output -raw rerun_startup_cmd)" # SSHes in, pulls the new image, restarts the stack
  ```
  Expect ~1–2 min of downtime while the new container comes up. Verify the
  running tag afterwards:
  ```bash
  gcloud compute ssh clanker9000 --zone us-central1-a --project veltha-chat-prod --tunnel-through-iap \
    --command 'sudo docker ps --format "{{.Image}}\t{{.Status}}" | grep librechat'
  ```
  To roll back, revert the tag in `compose/docker-compose.yml` and repeat. The
  previous image stays cached on the data disk for instant rollback. Pinned
  tags + manual pulls on purpose; no auto-updater.

  *Disk headroom:* image pulls extract into the containerd store on the data
  disk (bind-mounted in `scripts/startup.sh` step 4). A single LibreChat image
  is ~2–4 GB and you briefly hold two during a swap — the 50 GB default leaves
  plenty of room. If you ever see `no space left on device` mid-extract, check
  `df -h /opt/clanker9000/data` and `df -h /`; if the boot disk (`/dev/root`)
  is full, the containerd bind mount has gone missing and needs to be re-added.
- **OS patches:** unattended security upgrades are enabled on the VM.
- **Backups:** the data disk is snapshotted daily (14-day retention).
- **Logs:** shipped to Cloud Logging via the VM service account.
- **Add ChatGPT/Gemini/OpenRouter:** uncomment the relevant block in
  `compose/.env.example`, mirror it into the `.env` generation in
  `scripts/startup.sh`, `terraform apply`, re-run startup.
- **Rotate any provider key** (Anthropic/Firecrawl/Jina/Outline): add a new
  version to its `clanker9000-*` secret, then re-run startup. No `terraform apply`
  needed, that's only for file/resource changes.
- **Knowledge base (Outline MCP):** configured in `librechat.yaml` under
  `mcpServers.outline` (native `streamable-http` endpoint, bearer-auth via
  `OUTLINE_API_KEY`). MCP tools attach to **Agents** in the UI. To swap/add MCP
  servers, edit that block, `terraform apply`, re-run startup.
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
- The shared **Anthropic key** and all provider keys live only in Secret Manager
  and the root-only `.env` (chmod 600), never in the repo or Terraform state.
- The **Outline MCP** token grants read+write to the workspace; scope it down in
  Outline (or use a limited service account) if you want Claude read-only.
- `TRUST_PROXY=1` is set so rate-limiting/bans see the real client IP behind Caddy.
- **If you ever destroy the VM, delete the `chat.veltha.ai` DNS record** to avoid
  subdomain takeover.
- Never commit `.env`, `*.tfvars`, or Terraform state (see `.gitignore`).
