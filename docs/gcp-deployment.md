# Deploying ModuleGo to Google Cloud (Always Free e2-micro)

Production runs on a single **Compute Engine `e2-micro` VM** in one of the
Always Free US regions, using Docker Compose (`docker-compose.gce.yml`):
PostgreSQL 16, the Flask/Gunicorn container built by GitHub Actions and pulled
from GHCR, Prometheus + Grafana monitoring, and Caddy as the reverse proxy.
Deploys happen over SSH from GitHub Actions, and no GCP credentials are stored
in GitHub.

Two public URL setups are supported:

- **No domain (IP only):** app at `http://203.0.113.10/` and Grafana at
  `http://203.0.113.10:3000/` (plain HTTP).
- **Custom domain:** app at `https://mg.example.com/` and Grafana at
  `https://status.mg.example.com/` with automatic Let's Encrypt certificates.

Replace `203.0.113.10` with your VM's external IP (`$VM_IP`) and `example.com`
with your own domain if you use one. Both setups are configured with the
`SITE_URL` and `GRAFANA_URL` GitHub Actions variables.

```
push to master ─→ GitHub Actions ─→ GHCR image digest ─→ SSH ─→ GCE e2-micro VM
                                                                 ├─ caddy (:80/:443, plus :3000 for IP-only Grafana)
                                                                 ├─ app  (gunicorn :5000) + prometheus + exporter
                                                                 ├─ grafana (Docker volume)
                                                                 └─ postgres:16-alpine (Docker volume)
```

| Branch | What happens |
|--------|--------------|
| `master` | Build image → push GHCR → deploy to the VM |
| `dev` | Build image only (no deploy) |

The workflows are [`.github/workflows/cd.yml`](../.github/workflows/cd.yml) and
[`.github/workflows/seed.yml`](../.github/workflows/seed.yml).

---

## 0. Read this first: what Always Free covers

The GCE Always Free tier includes **one non-preemptible `e2-micro` VM** in
`us-west1`, `us-central1`, or `us-east1`, **30 GB-months of `pd-standard` disk**,
and **1 GB/month outbound transfer from North America**. Keep the VM in one of
those regions, use a 30 GB standard disk, and do not create a second VM.

Things to watch:

- **Cloud SQL is NOT Always Free.** That is why this setup runs PostgreSQL in
  Docker on the VM instead (~8–12 USD/month saved).
- **Public IPv4 costs ~US$3.65/month** ($0.005/hour; only 1 free hour/month).
  It is covered by the $300 90-day Free Trial credit, but after the trial it is
  a real charge unless you remove the public IP and front the VM with something
  like Cloudflare Tunnel / Tailscale Funnel. Everything else in this guide stays
  inside Always Free.
- **1 GB/month egress** is shared by page loads, API responses, and Gemini calls.
  A page load is a few hundred KB, so this is fine for a class project but not
  unlimited public traffic. Set a budget alert (section 9).
- **HTTPS requires a domain name.** Without a domain the stack serves plain
  HTTP at `http://$VM_IP` and automatically sets `SESSION_COOKIE_SECURE=false`.
  Use a custom domain for a public production site that needs HTTPS.
- **Stop/start releases the ephemeral IP.** If you stop the VM, update the
  `VM_HOST` GitHub secret with the new IP. If you use IP-based URLs, also update
  the `SITE_URL` and `GRAFANA_URL` GitHub variables. If you use a custom domain,
  update both DNS `A` records (`mg.example.com`, `status.mg.example.com`)
  instead.

---

## 1. Prerequisites

- A GCP project with a billing account (Free Trial or paid).
- **Google Cloud Shell** (gcloud is preinstalled and free) - open
  <https://console.cloud.google.com/> → Cloud Shell icon.
- A GitHub repository containing this project (a fork of `xavlkh/ModuleGo` or
  your own copy) with Actions enabled.
- This repo pushed to GitHub (including `ansible/`, `deploy/gce/`, and
  `docker-compose.gce.yml`).

Set these in Cloud Shell:

```bash
export PROJECT_ID="your-project-id"
export ZONE="us-central1-a"        # any zone in us-central1 / us-east1 / us-west1
export VM_NAME="modulego-vm"
export REPO="your-username/ModuleGo"   # replace with your GitHub repo

gcloud config set project "$PROJECT_ID"
```

Clone the repo in Cloud Shell (you need `ansible/`). If these changes aren't on
`master` yet, add `-b <branch>` (for example `-b dev`):

```bash
git clone "https://github.com/${REPO}.git"
cd ModuleGo
```

---

## 2. Create the VM (one-time)

Create firewall rules for HTTP (app on port 80, plus ACME challenges when using
a domain), HTTPS (custom domain), and Grafana on port 3000 (IP-only setups):

```bash
gcloud compute firewall-rules describe modulego-allow-http >/dev/null 2>&1 || \
gcloud compute firewall-rules create modulego-allow-http \
  --allow=tcp:80 \
  --target-tags=http-server \
  --source-ranges=0.0.0.0/0 \
  --description="Allow ModuleGo HTTP"

gcloud compute firewall-rules describe modulego-allow-https >/dev/null 2>&1 || \
gcloud compute firewall-rules create modulego-allow-https \
  --allow=tcp:443 \
  --target-tags=http-server \
  --source-ranges=0.0.0.0/0 \
  --description="Allow ModuleGo HTTPS"

gcloud compute firewall-rules describe modulego-allow-grafana >/dev/null 2>&1 || \
gcloud compute firewall-rules create modulego-allow-grafana \
  --allow=tcp:3000 \
  --target-tags=http-server \
  --source-ranges=0.0.0.0/0 \
  --description="Allow ModuleGo Grafana (IP-only setups)"

gcloud compute instances create "$VM_NAME" \
  --zone="$ZONE" \
  --machine-type=e2-micro \
  --image-family=debian-12 \
  --image-project=debian-cloud \
  --boot-disk-size=30GB \
  --boot-disk-type=pd-standard \
  --tags=http-server
```

Get the external IP:

```bash
export VM_IP=$(gcloud compute instances describe "$VM_NAME" \
  --zone="$ZONE" --format='value(networkInterfaces[0].accessConfigs[0].natIP)')
echo "$VM_IP"
```

### Optional: point a custom domain at the VM

If you do not have a domain, skip this section and use `http://$VM_IP` and
`http://$VM_IP:3000` as your public URLs.

If you do have a domain, create `A` records for both hostnames at your DNS
provider (for example, Spaceship for `example.com`) pointing to `$VM_IP`, TTL
300:

- `mg.example.com` (host `mg`): ModuleGo app
- `status.mg.example.com` (host `status.mg`): Grafana dashboard

Caddy requests a Let's Encrypt certificate for each hostname and the deploy
workflow verifies both URLs, so wait until DNS resolves before the first deploy:

```bash
dig +short mg.example.com          # should print $VM_IP
dig +short status.mg.example.com   # should print $VM_IP
```

The CD workflow derives Caddy site addresses, the Grafana root URL, session
cookie security, and health-check URLs from the `SITE_URL` and `GRAFANA_URL`
GitHub variables, so no source files need editing. If those variables are not
set, the workflow defaults to `https://mg.xavlee.com` and
`https://status.mg.xavlee.com`.

---

## 3. Create the deploy SSH key

Generate a dedicated key in Cloud Shell and authorize it on the VM as user
`deploy` (GCE creates the account from the SSH key metadata; it gets passwordless
sudo):

```bash
[ -f ~/.ssh/modulego_deploy ] || \
  ssh-keygen -t ed25519 -C "github-deploy" -f ~/.ssh/modulego_deploy -N ""

gcloud compute instances add-metadata "$VM_NAME" \
  --zone="$ZONE" \
  --metadata=ssh-keys="deploy:$(cat ~/.ssh/modulego_deploy.pub)"
```

Wait ~30 seconds, then test (if it fails, wait a bit and retry):

```bash
ssh -i ~/.ssh/modulego_deploy deploy@"$VM_IP" "sudo -n true && echo connected"
```

---

## 4. Provision the VM with Ansible

Provisioning is a one-time, idempotent Ansible playbook. It adds 2 GB swap,
installs Docker Engine + Compose plugin, caps journald at 500 MB, creates
`/opt/modulego`, and generates `/opt/modulego/.env` with random
`FLASK_SECRET_KEY` and `POSTGRES_PASSWORD` values (an existing `.env` is never
overwritten). Application deployment is not handled by Ansible - the CD
workflow does that.

In Cloud Shell, install Ansible if needed and run the playbook:

```bash
python3 -m pip install --user ansible-core
export PATH="$HOME/.local/bin:$PATH"
ansible-playbook -i ansible/inventory/gce.ini ansible/provision.yml \
  -e "ansible_host=$VM_IP"
```

It connects as `deploy` using `~/.ssh/modulego_deploy`. Re-running it is safe.
Verify Docker is installed:

```bash
ssh -i ~/.ssh/modulego_deploy deploy@"$VM_IP" "sudo docker --version && sudo docker compose version"
```

---

## 5. Configure GitHub

**Settings → Secrets and variables → Actions**:

| Type | Name | Value |
|------|------|-------|
| Secret | `VM_HOST` | `$VM_IP` (the external IP) |
| Secret | `VM_SSH_KEY` | full contents of `~/.ssh/modulego_deploy` (private key) |
| Variable | `VM_USER` | `deploy` (optional, defaults to `deploy`) |
| Variable | `SITE_URL` | Public app URL: `http://$VM_IP` (no domain) or `https://mg.example.com` (custom domain) |
| Variable | `GRAFANA_URL` | Public Grafana URL: `http://$VM_IP:3000` (no domain) or `https://status.mg.example.com` (custom domain) |

Using the `gh` CLI (run `gh auth login` first if needed):

```bash
gh secret set VM_HOST --body "$VM_IP"
gh secret set VM_SSH_KEY < ~/.ssh/modulego_deploy
gh variable set VM_USER --body "deploy"

# No domain (IP only):
gh variable set SITE_URL --body "http://$VM_IP"
gh variable set GRAFANA_URL --body "http://$VM_IP:3000"

# Custom domain instead:
# gh variable set SITE_URL --body "https://mg.example.com"
# gh variable set GRAFANA_URL --body "https://status.mg.example.com"
```

If `SITE_URL` / `GRAFANA_URL` are not set, the workflow defaults to
`https://mg.xavlee.com` and `https://status.mg.xavlee.com`. Set both variables
for your own deployment.

On every `master` deploy, the workflow writes these URLs into
`/opt/modulego/.env` and derives:

- `APP_SITE` / `GRAFANA_SITE` for `deploy/gce/Caddyfile` (`http://` URLs stay
  plain HTTP; `https://` hostnames get automatic HTTPS)
- `GF_SERVER_ROOT_URL` for Grafana
- `SESSION_COOKIE_SECURE` (`true` for HTTPS, `false` for plain HTTP)
- the local health-check URLs in `deploy/gce/deploy.sh`

> The CD workflow marks the GHCR package public so the VM can pull it without
> registry credentials. If a pull fails with `unauthorized`, open the GitHub
> package settings for `modulego` and set visibility to **Public**.

---

## 6. Deploy

Merge/push to `master`. The workflow will:

1. Build the Docker image and push it to `ghcr.io/<owner>/modulego` (tagged
   `latest` and `sha-...`), and capture its immutable digest.
2. Upload `docker-compose.gce.yml`, `deploy/gce/Caddyfile`,
   `deploy/gce/deploy.sh`, and `monitoring/` to the VM over SSH.
3. Sync app secrets (`GEMINI_API_KEY`, `GRAFANA_ADMIN_PASSWORD`) from GitHub
   secrets into `/opt/modulego/.env` over SSH stdin, and sync the public URLs
   (`SITE_URL`, `GRAFANA_URL`, `APP_SITE`, `GRAFANA_SITE`,
   `SESSION_COOKIE_SECURE`).
4. Run `deploy.sh`, which writes the digest to `/opt/modulego/.env`, pulls the
   image + Caddy, starts `postgres` + `app` + `caddy` + `prometheus` +
   `grafana` + `postgres-exporter`, and waits for `$SITE_URL`, its
   `/api/reviews` endpoint, and `$GRAFANA_URL/api/health` (routed locally
   through Caddy).
5. Verify `$SITE_URL`, `$SITE_URL/api/reviews`, and `$GRAFANA_URL/api/health`
   from the GitHub runner.

You can also trigger it manually: **Actions → CD → Run workflow** on `master`.

Open `$SITE_URL` in your browser (for example `http://203.0.113.10/` or
`https://mg.example.com/`). With a custom domain, plain `http://` redirects to
HTTPS automatically. On first boot the app creates the PostgreSQL tables
(initially empty). Once the deploy job succeeds, the **Seed Database** workflow
runs automatically to scrape RP data and populate modules, courses, minors, and
career paths. Refresh the page after it finishes. Until then, the module lists
are empty.

Grafana is at `$GRAFANA_URL` (for example `http://203.0.113.10:3000/` or
`https://status.mg.example.com/`, user `admin`, password from the
`GRAFANA_ADMIN_PASSWORD` GitHub secret). The `modulego-overview` dashboard is
provisioned automatically.

> **HTTPS:** With a custom domain, Caddy obtains and renews the Let's Encrypt
> certificates automatically; certificates are stored in the `caddy_data`
> Docker volume. The firewall must allow `tcp:80` and `tcp:443` and both DNS
> records must point at the VM before the first deploy, or Caddy cannot
> complete the ACME challenges. Without a domain, URLs use plain HTTP (no
> certificate is issued) and the firewall must allow `tcp:3000` for Grafana.

### Add Gemini later (optional)

Provisioning leaves `GEMINI_API_KEY` blank. Set the repository secret
`GEMINI_API_KEY` (Settings → Secrets and variables → Actions, or
`gh secret set GEMINI_API_KEY`). On every `master` deploy the CD workflow writes
it to `/opt/modulego/.env` on the VM over SSH stdin before restarting the app.
If the secret is unset, the VM's existing value is left unchanged.

To set it manually without a deploy:

```bash
gcloud compute ssh "$VM_NAME" --zone="$ZONE"
sudo nano /opt/modulego/.env      # set GEMINI_API_KEY=...
cd /opt/modulego
sudo docker compose -f docker-compose.gce.yml up -d --force-recreate app
exit
```

---

## 7. Data seeding and refreshing

`app/static/local-data/data/` is local-only and gitignored; the Docker image
does not contain scraped data. The **Seed Database** workflow populates the VM's
PostgreSQL: it scrapes on the GitHub runner, copies the four JSON files to the
VM over SSH, runs `seed_db.py` inside the app container, and restarts the app.

It runs automatically:

- after every successful **CD** deploy to `master` (first deploy included),
- weekly on Sunday at 02:00 UTC,
- or manually via **Actions → Seed Database → Run workflow**.

To run it manually, copy `deploy/gce/seed.sh` and the four JSON files to the VM,
then:

```bash
sudo bash /path/to/seed.sh /path/to/json-dir
```

---

## 8. Operations

```bash
# SSH into the VM
gcloud compute ssh "$VM_NAME" --zone="$ZONE"

# Container status / logs (on the VM)
cd /opt/modulego
sudo docker compose -f docker-compose.gce.yml ps
sudo docker compose -f docker-compose.gce.yml logs --tail=100 caddy
sudo docker compose -f docker-compose.gce.yml logs --tail=100 app
sudo docker compose -f docker-compose.gce.yml logs --tail=100 postgres
sudo docker compose -f docker-compose.gce.yml logs --tail=100 grafana
sudo docker compose -f docker-compose.gce.yml logs --tail=100 prometheus
sudo docker compose -f docker-compose.gce.yml up -d --force-recreate app

# Manual redeploy of the current latest image (on the VM)
sudo /opt/modulego/deploy.sh ghcr.io/<owner>/modulego:latest

# Back up PostgreSQL (on the VM)
sudo docker compose -f docker-compose.gce.yml exec -T postgres \
  pg_dump -U modulego modulego > ~/modulego-$(date +%F).sql

# View `.env` (permissions are 600, so use sudo)
sudo cat /opt/modulego/.env
```

Rollback: re-run the workflow from an older commit, or on the VM edit
`GHCR_IMAGE` in `/opt/modulego/.env` to an older `sha-...` image digest/tag and
run `sudo docker compose -f docker-compose.gce.yml up -d`.

---

## 9. Cost guardrails

Create a billing budget alert (does not cap spend, but emails you):

```bash
BILLING_ACCOUNT=$(gcloud billing accounts list --filter='open=true' \
  --format='value(name)' | head -n1)
gcloud billing budgets create \
  --billing-account="${BILLING_ACCOUNT##*/}" \
  --display-name="ModuleGo monthly budget" \
  --budget-amount=5USD \
  --calendar-period=month \
  --filter-projects="projects/${PROJECT_ID}" \
  --threshold-rule=percent=0.5 \
  --threshold-rule=percent=0.9 \
  --threshold-rule=percent=1.0
```

Delete everything when you no longer need it:

```bash
gcloud compute instances delete "$VM_NAME" --zone="$ZONE" --quiet
gcloud compute firewall-rules delete modulego-allow-http --quiet
gcloud compute firewall-rules delete modulego-allow-https --quiet
gcloud compute firewall-rules delete modulego-allow-grafana --quiet
```

---

## 10. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Permission denied (publickey)` from GitHub Actions | The `deploy` key metadata isn't picked up yet, `VM_HOST` is stale after a stop/start, or `VM_SSH_KEY` isn't the full private key (must include BEGIN/END lines). Test with `ssh -i ~/.ssh/modulego_deploy deploy@$VM_IP`. |
| `sudo: a terminal is required` / password prompt | The `deploy` user was not created by GCE key provisioning; check `gcloud compute instances describe ... --format='value(metadata.items)'` and retry after a minute. If OS Login is enabled on the project, metadata SSH keys are ignored - disable OS Login or switch to IAP/OS Login in the workflow. |
| GitHub Actions: `docker: command not found` | The VM was not provisioned with Ansible. Run `ansible-playbook -i ansible/inventory/gce.ini ansible/provision.yml -e "ansible_host=$VM_IP"` from Cloud Shell. |
| `$SITE_URL` or `$GRAFANA_URL` times out | Firewall rules must target tag `http-server`: `modulego-allow-http` (`tcp:80`), `modulego-allow-https` (`tcp:443`), and for IP-only Grafana `modulego-allow-grafana` (`tcp:3000`). If using a domain, its `A` records must point to `$VM_IP`. Check `sudo docker compose -f docker-compose.gce.yml ps`. |
| URLs still point to `mg.xavlee.com` | The `SITE_URL` and `GRAFANA_URL` GitHub variables are not set. Set them (section 5) and re-run the CD workflow so the new values are synced to the VM. |
| Certificate error / ACME challenge fails | Custom domain DNS is not pointing at the VM, or ports 80/443 are blocked. Check `dig +short mg.example.com`, `dig +short status.mg.example.com`, and `sudo docker compose -f docker-compose.gce.yml logs --tail=100 caddy`; Caddy retries automatically once fixed. |
| Grafana `502 Bad Gateway` or slow VM | On the 1 GB VM Grafana/Prometheus share memory with the app and use swap. Check `sudo docker compose -f docker-compose.gce.yml ps` and `logs grafana`; free memory with `free -h`. Grafana password comes from the `GRAFANA_ADMIN_PASSWORD` secret synced on deploy. |
| `unauthorized`/`denied` pulling GHCR image | GHCR package is private. Make it public in GitHub package settings. |
| App container restarts / exits | Check logs: `sudo docker compose -f docker-compose.gce.yml logs --tail=100 app`. Common causes: missing `.env`, `DATABASE_URL` auth failure (password mismatch with existing volume), or OOM (check `free -h` shows swap). |
| First boot times out but later works | Shared-core VM is slow: `deploy.sh` waits up to ~3 min for the app and up to ~12 min for Grafana's first boot (SQLite migrations). Check logs if it still fails. |
| Module lists are empty after deploy | Wait for the **Seed Database** workflow triggered by CD to finish, or run it manually from the Actions tab and check its logs. |
| Reviews/bookmarks return 500 | Old image without the Postgres schema fix in `_init_pg_db()`. Ensure the VM is running the image built from the current `master`. |
| `psql: FATAL: password authentication failed` | `/opt/modulego/.env` password was changed after the `pgdata` volume was initialized. Restore the old password in `.env` or reset the volume (`docker compose down -v`, destroys data). |
| Login works but sessions do not persist over plain HTTP | `SESSION_COOKIE_SECURE` is `true` while `SITE_URL` uses `http://`. Set `SITE_URL` to `http://$VM_IP` and redeploy so the workflow derives `false`, or switch to a custom domain with HTTPS. |
| Egress charges appear | More than 1 GB/month left the VM. Check Cloud Billing reports; reduce scraping/traffic or move to a paid tier. |

Local development with Prometheus + Grafana uses `docker-compose.yml`. The GCE
stack runs a trimmed version (7-day Prometheus retention) that fits the 1 GB VM
by relying on the 2 GB swap; don't add more heavy services on the same VM.
