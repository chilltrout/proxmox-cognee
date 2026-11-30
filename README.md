# Cognee – Proxmox VE Helper-Script

A [community-scripts](https://github.com/community-scripts/ProxmoxVE)-style LXC installer for
[Cognee](https://www.cognee.ai/) ([topoteretes/cognee](https://github.com/topoteretes/cognee)), written against
the current two-repo engine (`community-scripts/core` + a scripts repo) and the
[DevScripts contribution rules](https://github.com/community-scripts/DevScripts/blob/main/AGENTS.md).

```
ct/cognee.sh               container creation + update_script()
install/cognee-install.sh  bare-metal install inside the container
json/cognee.json           website metadata (needed for a DevScripts PR)
```

## What gets installed

Upstream ships Docker images; this installs the same thing bare-metal in one Debian 13 LXC,
following the upstream `Dockerfile`, `entrypoint.sh`, `cognee-frontend/Dockerfile` and `docker-compose.yml`:

| Component | Upstream | In the LXC |
| --- | --- | --- |
| API (FastAPI, Python 3.12) | `cognee/cognee` image | `uv sync --frozen` of the release source with the image's extras → `/opt/cognee/.venv`, `cognee.service` (gunicorn + uvicorn worker) on port **8000** |
| Keyless extraction | GLiNER + CPU torch baked into the image | same, via upstream's `cognee.tasks.graph.gliner_demo.install` |
| UI (Next.js 16) | `cognee/cognee-ui` image | Node 22 `next build` (standalone) → `cognee-ui.service` on port **3000** |
| Relational / graph / vector DB | SQLite, Ladybug (Kuzu), LanceDB, file-based | same defaults, stored in `/opt/cognee_data/system` |

The optional compose services (Postgres/pgvector, Neo4j, Redis, the MCP container) are not installed. Cognee
runs fine without them; point the `.env` at an external Postgres or Neo4j if you want them.

Defaults: 4 vCPU, 6 GB RAM, 25 GB disk, Debian 13, unprivileged. The first install downloads a few GB of
Python wheels and builds the UI, so it takes 10–20 minutes.

### Files that matter

```
/opt/cognee_data/.env      all settings: LLM keys, login, JWT secret, URLs (read by both services)
/opt/cognee_data/system    databases (SQLite metadata, Ladybug graph, LanceDB vectors)
/opt/cognee_data/data      ingested source files
/opt/cognee_data/cache     cognee cache
/opt/cognee_data/home      HOME of cognee.service: downloaded local models (.cache/huggingface), logs (.cognee/logs)
/opt/cognee                release source, venv and UI build; wiped and rebuilt on every update
```

`cognee.service` runs with `HOME=/opt/cognee_data/home`, as the upstream image does with `HOME=/app`. Besides
keeping models and logs with the data, this matters because the engine records the installed version in a
*file* `/root/.cognee`, while cognee itself uses a *directory* `~/.cognee`.

## Installing

Run on the Proxmox host shell:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/chilltrout/proxmox-cognee/main/ct/cognee.sh)"
```

Line 2 of `ct/cognee.sh` (`_CS_DEFAULT_URL`) points the engine at this repository, so it finds
`install/cognee-install.sh` here and bakes this repository into the container's `update` command.
A fork only needs that one line changed (or `COMMUNITY_SCRIPTS_URL=<raw base>` in front of the command).

> **Private repository:** `raw.githubusercontent.com` only serves public repositories without a token.
> While this repository is private, the one-liner above and the in-container `update` cannot fetch the
> scripts. Install from a clone on the Proxmox host instead (the engine reads `install/` from the
> checkout next to the `ct/` script):
>
> ```bash
> git clone https://github.com/chilltrout/proxmox-cognee.git && bash proxmox-cognee/ct/cognee.sh
> ```

After the install:

1. Open `http://<container-ip>:3000`.
2. Log in as `default_user@example.com` with the password from `DEFAULT_USER_PASSWORD` in
   `/opt/cognee_data/.env` (`grep DEFAULT_USER_PASSWORD /opt/cognee_data/.env`).
3. Choose the LLM **before adding data** (next section).

## Configuration

Everything lives in `/opt/cognee_data/.env`; restart after a change:

```bash
systemctl restart cognee cognee-ui
```

**LLM.** With no `LLM_API_KEY`, cognee runs keyless: graph extraction with the local GLiNER model and
embeddings with local fastembed, both on CPU. For LLM-quality graphs uncomment and set:

```ini
LLM_API_KEY=sk-...
LLM_PROVIDER=openai          # openai, anthropic, ollama, mistral, groq, gemini, custom, ...
LLM_MODEL=openai/gpt-4o-mini
```

For a local Ollama server, also set `LLM_ENDPOINT=http://<ollama-host>:11434` and the `EMBEDDING_*` keys.
The embedding model decides the vector size, so switching it after data is in requires re-ingesting.
All keys are documented in `/opt/cognee/.env.template`.

**Login.** `DEFAULT_USER_PASSWORD` is applied once, to a default user that has no password yet. Changing it
in the `.env` later does not change an existing password; use the UI or API for that. Registration
(`POST /api/v1/auth/register`) is open to anyone who can reach port 8000 and cognee has no switch to close it:
each account gets its own isolated datasets, but every account spends your LLM key. Keep the container on a
trusted network or put a reverse proxy that blocks `/api/v1/auth/register` in front of it.
`ENABLE_BACKEND_ACCESS_CONTROL=false` turns cognee into single-user mode with no login at all.

**Hostname / reverse proxy.** The browser loads the UI from port 3000 and calls the API on port 8000
directly. If you reach it by anything other than the container IP, set:

```ini
UI_APP_URL=https://cognee.example.com            # the UI origin, allowed by the API's CORS
COGNEE_BACKEND_URL=https://cognee-api.example.com # where the browser finds the API
```

Behind TLS also add `AUTH_TOKEN_COOKIE_SECURE=true`. If the container's IP changes (DHCP), update `UI_APP_URL`.

**Ingesting URLs or server-side files** is off for API callers by default (`ALLOW_HTTP_REQUESTS`,
`ACCEPT_LOCAL_FILE_PATH`). Uploads and text work out of the box.

**Telemetry** is disabled (`TELEMETRY_DISABLED=1`); remove the line to send cognee's usage telemetry.

## Updating

Inside the container (console in the Proxmox UI, or `pct enter <CTID>`):

```bash
update
```

It checks the latest `topoteretes/cognee` GitHub release against the installed one (`~/.cognee`) and, if
newer, stops both services, replaces `/opt/cognee` with the new release, re-syncs the Python environment from
the release's `uv.lock`, rebuilds the UI and starts everything again. `/opt/cognee_data` (settings and all
data) is outside the replaced directory and is not touched. Database migrations run when the API starts.

From the Proxmox host, unattended, with a snapshot to roll back to:

```bash
pct snapshot <CTID> pre-cognee-update && pct exec <CTID> -- env PHS_SILENT=1 update
```

If the new version misbehaves: `pct rollback <CTID> pre-cognee-update`. Delete old snapshots with
`pct delsnapshot <CTID> pre-cognee-update`. (Snapshots need storage that supports them, e.g. ZFS or LVM-thin.)

To run updates on a schedule, put the same line in a cron job on the host.

## Using it from Claude, Cursor and other MCP clients

Run cognee's MCP server on your own machine in **API mode**, so it talks to this container instead of keeping
its own local memory. First create an API key on the UI's **API keys** page, then add to the MCP client config,
e.g. Claude Desktop:

```json
{
  "mcpServers": {
    "cognee": {
      "command": "uvx",
      "args": ["cognee-mcp"],
      "env": {
        "COGNEE_BASE_URL": "http://<container-ip>:8000",
        "COGNEE_API_KEY": "<api key>",
        "COGNEE_API_AUTH_SCHEME": "x-api-key"
      }
    }
  }
}
```

(`API_URL`/`API_TOKEN` are only read by upstream's MCP Docker entrypoint; the `cognee-mcp` command itself reads
the `COGNEE_*` names above. Self-hosted API keys need the `x-api-key` scheme.)

## Logs and troubleshooting

```bash
journalctl -u cognee -f        # API (startup prints the resolved auth posture and the .env it loaded)
journalctl -u cognee-ui -f     # UI
ls /opt/cognee_data/home/.cognee/logs   # cognee's own rotating log files
curl http://127.0.0.1:8000/health
```

## Status

Written 2026-12-01 against cognee v1.6.11 and the community-scripts engine as of 2026-11-30.
Not yet run on a real Proxmox host.
