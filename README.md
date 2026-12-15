<div align="center">
<img src="app/static/images/logo.png" alt="ModuleGo" width="150">

**A better way for RP students to explore, compare, and review modules.**

[![Live Demo](https://img.shields.io/badge/Live%20Demo-Google%20Cloud-4285F4?style=for-the-badge&logo=googlecloud&logoColor=white)](https://mg.xavlee.com/)

![Python](https://img.shields.io/badge/Python-3776AB?style=flat-square&logo=python&logoColor=white)
![Flask](https://img.shields.io/badge/Flask-000000?style=flat-square&logo=flask&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-4169E1?style=flat-square&logo=postgresql&logoColor=white)
![Tailwind CSS](https://img.shields.io/badge/Tailwind%20CSS-06B6D4?style=flat-square&logo=tailwindcss&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-yellow?style=flat-square)

</div>

---

## What is ModuleGo? 🤔

The official RP Module Viewer makes it hard to discover which diplomas offer a given module, compare modules side-by-side, or get peer feedback. **ModuleGo fixes that.**

It scrapes module data from the RP website, stores it in a database, and lets students search, compare, and review modules through a modern web interface.

## ✨ Features

| Feature | What it does |
|---------|--------------|
| 🔍 **Instant Search** | Search 500+ modules in real-time |
| 🎓 **Advanced Filters** | Filter by school, diploma, rating, and active status |
| ⚖️ **Side-by-Side Compare** | Compare two modules with AI-generated summaries |
| ⭐ **Community Reviews** | Rate modules 1-5 stars, leave comments, upvote/downvote |
| 🔖 **Bookmarks** | Save modules you like (syncs across devices when logged in) |
| 🤖 **GoBot Chatbot** | Ask about modules, careers, and diplomas in plain English |
| 🗺️ **Career Paths** | See which modules match your career goals |
| 🌙 **Dark Mode** | Automatically follows your system theme |
| 📱 **Responsive** | Works on desktop, tablet, and mobile |
| 🔄 **Guest → Account** | Your reviews and bookmarks transfer when you create an account |

---

## 🚀 Quick Start (Docker)

> [!NOTE]
> Docker is the recommended way to run ModuleGo.

### Prerequisites

- [Docker Desktop](https://docs.docker.com/get-docker/)

### Steps

**1. Clone and scrape data**

> [!NOTE]
> Scraping requires Python 3.12+ with dependencies (`pip install -r requirements.txt`).

```bash
git clone https://github.com/xavlkh/ModuleGo.git
cd ModuleGo
cd app/static/local-data && python run_all.py && cd ../..
```

**2. Start the app**

> [!TIP]
> Optional: Create a `.env` file to set your secret key and enable AI features:
> ```bash
> cp .env.example .env
> ```
> - `FLASK_SECRET_KEY` - prevents users from tampering with sessions and cookies. Generate with: `python -c "import secrets; print(secrets.token_hex(32))"`
> - `GEMINI_API_KEY` - get from [Google AI Studio](https://aistudio.google.com/apikey) (enables comparisons + chatbot)

```bash
# First time or after code changes (rebuilds image)
docker compose up -d --build

# Subsequent starts (faster, uses cached image)
docker compose up -d
```

**3. Open your browser**

Visit **http://localhost** 🎉

To stop the app:

```bash
docker compose down
```

---

## 🖥️ Running Without Docker

> [!TIP]
> Module data comes from scraped JSON files. Reviews are stored in SQLite.

### Steps

**1. Clone the repo**

```bash
git clone https://github.com/xavlkh/ModuleGo.git
cd ModuleGo
```

**2. Install dependencies**

> [!NOTE]
> Requires Python 3.12+.

<details>
<summary>Linux / macOS</summary>

```bash
python3 -m venv venv
source venv/bin/activate
pip install -r requirements.txt
```

</details>

<details>
<summary>Windows (PowerShell)</summary>

```powershell
python -m venv venv
.\venv\Scripts\activate
pip install -r requirements.txt
```

</details>

**3. Scrape data**

```bash
cd app/static/local-data
python run_all.py
cd ../..
```

**4. Start the app**

> [!TIP]
> Optional: Create a `.env` file to set your secret key and enable AI features:
> ```bash
> cp .env.example .env
> ```
> - `FLASK_SECRET_KEY` - prevents users from tampering with sessions and cookies. Generate with: `python -c "import secrets; print(secrets.token_hex(32))"`
> - `GEMINI_API_KEY` - get from [Google AI Studio](https://aistudio.google.com/apikey) (enables comparisons + chatbot)

```bash
python wsgi.py
```

**5. Open your browser**

Visit **http://127.0.0.1:5000**

📖 See `app/static/local-data/SCRAPING_GUIDE.md` for scraping details.

---

## 🧪 Running Tests

```bash
python -m pytest -q
```

Tests use an in-memory SQLite database - no setup needed.

---

## 📊 Monitoring with Prometheus and Grafana

Docker Compose starts a private monitoring stack together with ModuleGo:

- Flask exports HTTP request counts, errors, and response-time histograms.
- PostgreSQL Exporter publishes database health and connection metrics.
- Prometheus collects the metrics every 15 seconds and retains 15 days locally.
- Grafana provisions the Prometheus data source and ModuleGo dashboard automatically.

Set a local Grafana password in `.env`, then start the stack:

```bash
# Add this line to .env:
GRAFANA_ADMIN_PASSWORD=replace-with-a-strong-password

docker compose up -d --build
```

Open Grafana at `http://127.0.0.1:3000` and Prometheus targets at `http://127.0.0.1:9090/targets`. Both ports bind only to the local machine.

In production, the same monitoring stack runs on the GCE VM with 7-day Prometheus retention. Without a domain, Caddy serves it over HTTP at **http://203.0.113.10:3000/** (replace `203.0.113.10` with your VM's external IP). With a custom domain, Caddy serves it over HTTPS at **https://status.mg.example.com/** (replace `example.com` with your own domain).

---

## 🚢 Deploying to Google Cloud

ModuleGo runs on a single **Google Compute Engine `e2-micro` VM** (GCP Always
Free tier) with PostgreSQL 16, Caddy, and Prometheus + Grafana monitoring in
Docker, built and deployed by GitHub Actions:

- App: **http://203.0.113.10/** (replace `203.0.113.10` with your VM's external IP; no domain required)
- Grafana dashboard: **http://203.0.113.10:3000/** (password from the `GRAFANA_ADMIN_PASSWORD` GitHub secret)
- Optional custom domain with automatic HTTPS: **https://mg.example.com/** and **https://status.mg.example.com/** (replace `example.com` with your own domain)

Public URLs are configured with the `SITE_URL` and `GRAFANA_URL` GitHub Actions
variables. If they are not set, the workflows default to the maintainer's
`https://mg.xavlee.com` and `https://status.mg.xavlee.com` deployment.

```
Push to master → build image → GHCR → SSH deploy → GCE e2-micro (Caddy + app + postgres + monitoring)
Push to dev    → build image only
```

| Workflow | Purpose |
|----------|---------|
| `.github/workflows/cd.yml` | Build → GHCR → deploy to the GCE VM |
| `.github/workflows/seed.yml` | Scrape RP data → upsert into the VM's PostgreSQL (runs after master deploys, weekly, or manually) |

Full one-time setup (VM, Ansible provisioning, SSH deploy key, GitHub secrets,
public URLs):
**[docs/gcp-deployment.md](docs/gcp-deployment.md)**.

### Deploy

```bash
git push origin master    # → builds and deploys to the VM
```

---

## 📁 Project Structure

```
ModuleGo/
├── app/                    Flask app package
│   ├── __init__.py         App factory
│   ├── db.py               Database helpers
│   ├── models.py           User model
│   ├── core.py             Business logic (reviews, bookmarks, Gemini)
│   ├── routes/             API and page routes
│   ├── templates/          HTML pages
│   └── static/             CSS, JS, and scraped data
├── tests/                  Test suite
├── ansible/                Ansible provisioning playbook for the GCE VM (not deployment)
├── deploy/gce/             GCE deploy and seed scripts, and Caddyfile
├── docker-compose.yml      Local Docker stack (app + postgres + nginx + monitoring)
├── docker-compose.gce.yml  Production stack for the GCE e2-micro VM
├── Dockerfile              Production image
└── nginx.conf              Reverse proxy config (local stack)
```

## 🛠️ Tech Stack

| Layer | What we use |
|-------|-------------|
| 🐍 Backend | Flask, Flask-Login, Flask-WTF, Flask-Limiter |
| 🗄️ Database | PostgreSQL 16 (production) / SQLite (dev & tests) |
| 🎨 Frontend | Vanilla JavaScript, Tailwind CSS, Lucide Icons |
| 🤖 AI | Google Gemini (comparisons + chatbot) |
| 🔐 Auth | Flask-Login + bcrypt (accounts) / Signed cookies (guests) |
| 🚀 Deploy | Docker, GitHub Actions, Google Compute Engine (Always Free e2-micro) |
| 🕷️ Scraping | Playwright, Crawl4AI, BeautifulSoup |

---

<div align="center">
Made with ❤️ for Republic Polytechnic students
</div>
