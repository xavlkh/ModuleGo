# Deploying ModuleGo to Google Cloud (Always Free e2-micro)

Production runs on a single **Compute Engine `e2-micro` VM** in one of the
Always Free US regions, using Docker Compose (`docker-compose.gce.yml`):
PostgreSQL 16 + the Flask/Gunicorn container built by GitHub Actions and pulled
from GHCR. Deploys happen over SSH from GitHub Actions — no GCP credentials are
stored in GitHub.

```
push to master ─→ GitHub Actions ─→ GHCR image digest ─→ SSH ─→ GCE e2-micro VM
                                                                 ├─ app  (:80 → gunicorn :5000)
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
  unlimited public traffic. Set a budget alert (section 8).
- **Stop/start releases the ephemeral IP.** If you stop the VM, update the
  `VM_HOST` GitHub secret with the new IP.

---

## 1. Prerequisites

- A GCP project with a billing account (Free Trial or paid).
- **Google Cloud Shell** (gcloud is preinstalled and free) — open
  <https://console.cloud.google.com/> → Cloud Shell icon.
- Admin access to the GitHub repo `xavlkh/ModuleGo`.
- This repo pushed to GitHub (including `deploy/gce/` and
  `docker-compose.gce.yml`).

Set these in Cloud Shell:

```bash
export PROJECT_ID="your-project-id"
export ZONE="us-central1-a"        # any zone in us-central1 / us-east1 / us-west1
export VM_NAME="modulego-vm"
export REPO="xavlkh/ModuleGo"

gcloud config set project "$PROJECT_ID"
```

Clone the repo in Cloud Shell (you need `deploy/gce/startup.sh`). If these
changes aren't on `master` yet, add `-b <branch>` (for example `-b dev`):

```bash
git clone "https://github.com/${REPO}.git"
cd ModuleGo
```

---

## 2. Create the VM (one-time)

Create the firewall rule for HTTP and the VM with the bootstrap startup script:

```bash
gcloud compute firewall-rules describe modulego-allow-http >/dev/null 2>&1 || \
gcloud compute firewall-rules create modulego-allow-http \
  --allow=tcp:80 \
  --target-tags=http-server \
  --source-ranges=0.0.0.0/0 \
  --description="Allow ModuleGo HTTP"

gcloud compute instances create "$VM_NAME" \
  --zone="$ZONE" \
  --machine-type=e2-micro \
  --image-family=debian-12 \
  --image-project=debian-cloud \
  --boot-disk-size=30GB \
  --boot-disk-type=pd-standard \
  --tags=http-server \
  --metadata-from-file=startup-script=deploy/gce/startup.sh
```

The startup script installs Docker + Compose, adds 2 GB swap (the VM has 1 GB
RAM), caps journald at 500 MB, and creates `/opt/modulego/.env` with random
`FLASK_SECRET_KEY` and `POSTGRES_PASSWORD`. It runs in the background for a
minute or two. Check it:

```bash
gcloud compute ssh "$VM_NAME" --zone="$ZONE" \
  --command="sudo tail -n 30 /var/log/modulego-startup.log"
```

Wait until you see `startup complete; /opt/modulego is ready`, then confirm
Docker works:

```bash
gcloud compute ssh "$VM_NAME" --zone="$ZONE" --command="sudo docker --version"
```

Get the external IP:

```bash
export VM_IP=$(gcloud compute instances describe "$VM_NAME" \
  --zone="$ZONE" --format='value(networkInterfaces[0].accessConfigs[0].natIP)')
echo "$VM_IP"
```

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
ssh -i ~/.ssh/modulego_deploy deploy@"$VM_IP" "sudo docker --version"
```

---

## 4. Configure GitHub

**Settings → Secrets and variables → Actions**:

| Type | Name | Value |
|------|------|-------|
| Secret | `VM_HOST` | `$VM_IP` (the external IP) |
| Secret | `VM_SSH_KEY` | full contents of `~/.ssh/modulego_deploy` (private key) |
| Variable | `VM_USER` | `deploy` (optional — defaults to `deploy`) |

Using the `gh` CLI (run `gh auth login` first if needed):

```bash
gh secret set VM_HOST --body "$VM_IP"
gh secret set VM_SSH_KEY < ~/.ssh/modulego_deploy
gh variable set VM_USER --body "deploy"
```

> The CD workflow marks the GHCR package public so the VM can pull it without
> registry credentials. If a pull fails with `unauthorized`, open the GitHub
> package settings for `modulego` and set visibility to **Public**.

---

## 5. Deploy

Merge/push to `master`. The workflow will:

1. Build the Docker image and push it to `ghcr.io/xavlkh/modulego` (tagged
   `latest` and `sha-...`), and capture its immutable digest.
2. Upload `docker-compose.gce.yml` + `deploy/gce/deploy.sh` to the VM over SSH.
3. Run `deploy.sh`, which writes the digest to `/opt/modulego/.env`, pulls the
   image, starts `postgres` + `app`, and waits for `http://localhost/` and the
   database-backed `/api/reviews` endpoint to return 200.
4. Verify `http://$VM_IP/` and `http://$VM_IP/api/reviews` from the GitHub runner.

You can also trigger it manually: **Actions → CD → Run workflow** on `master`.

Open `http://<VM_IP>/` in your browser. On first boot the app creates the
PostgreSQL tables (initially empty). Once the deploy job succeeds, the
**Seed Database** workflow runs automatically to scrape RP data and populate
modules, courses, minors, and career paths — refresh the page after it finishes.
Until then, the module lists are empty.

> **HTTP only:** the VM is served over plain HTTP via its IP, so logins/reviews
> are not encrypted in transit. For anything beyond a class demo, put HTTPS in
> front (for example Caddy + a free `sslip.io` hostname, or Cloudflare Tunnel)
> and set `SESSION_COOKIE_SECURE=true` in `/opt/modulego/.env`.

### Add Gemini later (optional)

The startup script leaves `GEMINI_API_KEY` blank. To enable AI features:

```bash
gcloud compute ssh "$VM_NAME" --zone="$ZONE"
sudo nano /opt/modulego/.env      # set GEMINI_API_KEY=...
cd /opt/modulego
sudo docker compose -f docker-compose.gce.yml up -d --force-recreate app
exit
```

---

## 6. Data seeding and refreshing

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

## 7. Operations

```bash
# SSH into the VM
gcloud compute ssh "$VM_NAME" --zone="$ZONE"

# Container status / logs (on the VM)
cd /opt/modulego
sudo docker compose -f docker-compose.gce.yml ps
sudo docker compose -f docker-compose.gce.yml logs --tail=100 app
sudo docker compose -f docker-compose.gce.yml logs --tail=100 postgres
sudo docker compose -f docker-compose.gce.yml up -d --force-recreate app

# Manual redeploy of the current latest image (on the VM)
sudo /opt/modulego/deploy.sh ghcr.io/xavlkh/modulego:latest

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

## 8. Cost guardrails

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
```

---

## 9. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Permission denied (publickey)` from GitHub Actions | The `deploy` key metadata isn't picked up yet, `VM_HOST` is stale after a stop/start, or `VM_SSH_KEY` isn't the full private key (must include BEGIN/END lines). Test with `ssh -i ~/.ssh/modulego_deploy deploy@$VM_IP`. |
| `sudo: a terminal is required` / password prompt | The `deploy` user was not created by GCE key provisioning; check `gcloud compute instances describe ... --format='value(metadata.items)'` and retry after a minute. If OS Login is enabled on the project, metadata SSH keys are ignored — disable OS Login or switch to IAP/OS Login in the workflow. |
| GitHub Actions: `docker: command not found` | Startup script still installing or failed. Check `/var/log/modulego-startup.log` on the VM. |
| `http://$VM_IP` times out | Firewall rule or tag missing: VM needs tag `http-server` and `modulego-allow-http` allowing `tcp:80`. Check `sudo docker compose -f docker-compose.gce.yml ps`. |
| `unauthorized`/`denied` pulling GHCR image | GHCR package is private. Make it public in GitHub package settings. |
| App container restarts / exits | Check logs: `sudo docker compose -f docker-compose.gce.yml logs --tail=100 app`. Common causes: missing `.env`, `DATABASE_URL` auth failure (password mismatch with existing volume), or OOM (check `free -h` shows swap). |
| First boot times out but later works | Shared-core VM took longer than 60s to start; check logs then re-run deploy. |
| Module lists are empty after deploy | Wait for the **Seed Database** workflow triggered by CD to finish, or run it manually from the Actions tab and check its logs. |
| Reviews/bookmarks return 500 | Old image without the Postgres schema fix in `_init_pg_db()`. Ensure the VM is running the image built from the current `master`. |
| `psql: FATAL: password authentication failed` | `/opt/modulego/.env` password was changed after the `pgdata` volume was initialized. Restore the old password in `.env` or reset the volume (`docker compose down -v`, destroys data). |
| Egress charges appear | More than 1 GB/month left the VM. Check Cloud Billing reports; reduce scraping/traffic or move to a paid tier. |

Local development with Prometheus + Grafana still uses
`docker-compose.yml` and is not deployed to the VM (the monitoring stack would
not fit comfortably in 1 GB RAM).
