# PrintOS Web Setup

The web application is an adapter to the existing CUPS and Bash toolkit. It
does not replace CUPS, its queue, or the toolkit's job history, role, or quota
stores. Run the API on the Ubuntu/Debian print server; the frontend can be
served separately behind an HTTPS reverse proxy.

## Render PostgreSQL setup

The repository-root `render.yaml` declares a PostgreSQL database and backend
service. It connects the service through `DATABASE_URL` and runs
`alembic upgrade head` before starting Uvicorn, so the web-owned tables exist
after deployment. Render's PostgreSQL URL is normalized to the installed
Psycopg 3 driver by `api.config`.

To use it, sync the Blueprint in Render and attach the declared database to the
backend service. The included `free` plans are for evaluation; check Render's
current limits and expiration policy before relying on them for persistent
production data. Keep the frontend's `VITE_API_BASE_URL` set to the backend
origin; the frontend adds `/api` itself.

This provisions only the web application's PostgreSQL tables. The API still
requires the Linux CUPS host and restricted bridge described below for login
role checks and printer operations. Render's standard web service does not
provide CUPS, Linux printer accounts, or the required privileged bridge, so
this Blueprint alone does not make the complete printer-management adapter
operational on Render.

## Linux server installation

1. Complete the existing server installation in `docs/SETUP_GUIDE.md`.
2. Create the API service account and upload staging directory:

   ```bash
   sudo useradd --system --no-create-home --shell /usr/sbin/nologin \
     --groups lp printos-api
   sudo install -d -o printos-api -g lp -m 0730 /opt/printer_system/data/api-uploads
   sudo install -d -o printos-api -g printos-api -m 0750 /var/lib/printos-api
   sudo chmod 0750 /opt/printer_system/modules/api_bridge.sh
   ```

3. Install Python dependencies in a dedicated environment and migrate the
   web-owned tables:

   ```bash
   sudo python3 -m venv /opt/printos-api-venv
   sudo /opt/printos-api-venv/bin/pip install -r /opt/printer_system/backend/requirements.txt
   sudo install -d -m 0750 /etc/printos-api
   sudo cp /opt/printer_system/.env.example /etc/printos-api/printos-api.env
   sudoedit /etc/printos-api/printos-api.env
   cd /opt/printer_system/backend
   sudo chown root:printos-api /etc/printos-api/printos-api.env
   sudo chmod 0640 /etc/printos-api/printos-api.env
   sudo -u printos-api bash -c \
     'set -a; source /etc/printos-api/printos-api.env; set +a; cd /opt/printer_system/backend; /opt/printos-api-venv/bin/alembic upgrade head'
   ```

   For production, use PostgreSQL by setting `DATABASE_URL` to a
   `postgresql+psycopg://` URL. Keep credentials in the protected service
   environment, not the frontend. SQLite is the default development/single-host
   database.

4. Install the sudoers entry from `deploy/printos-api.sudoers` after confirming
   the service username and absolute bridge path:

   ```bash
   sudo install -o root -g root -m 0440 deploy/printos-api.sudoers /etc/sudoers.d/printos-api
   sudo visudo -cf /etc/sudoers.d/printos-api
   ```

   The API account can invoke only the fixed `api_bridge.sh` executable. The
   bridge validates operation names, argument shapes, identities, destinations,
   upload paths, and job ownership before dispatching to existing modules.
   Never grant the API account a general root shell or unrestricted `sudo`.
   The systemd unit allows the narrow group-file writes required by the existing
   role module; review these paths if that module's behavior changes.

5. Install `deploy/printos-api.service` as
   `/etc/systemd/system/printos-api.service`, check its `ReadWritePaths` and
   environment-file path, then enable it:

   ```bash
   sudo install -o root -g root -m 0644 deploy/printos-api.service /etc/systemd/system/printos-api.service
   sudo systemctl daemon-reload
   sudo systemctl enable --now printos-api
   sudo systemctl status printos-api
   ```

   The unit binds the API to loopback. Put a TLS-terminating reverse proxy in
   front of it and set `CORS_ORIGINS` to the exact frontend origin.

## Provision web logins

Web accounts are not system accounts. Each one is mapped to a pre-existing
Linux username, and the existing access/quota module assigns the matching CUPS
role. No public registration or OS-account creation endpoint is exposed.

After running the SQL migration, provision the first administrator from a
trusted shell on the CUPS host:

```bash
cd /opt/printer_system/backend
sudo -H /opt/printos-api-venv/bin/python -m api.cli create-user printadmin admin
```

The command prompts for a password, requires a matching Linux account, applies
the role through `modules/05_access_quota.sh`, and stores a scrypt password
hash. Further users can be provisioned by an authenticated administrator in
**Users & access**. Create their Linux accounts separately first.

## Frontend development and build

```bash
cd /opt/printer_system/frontend
npm ci
npm run dev
npm run build
```

Vite proxies `/api` to `http://127.0.0.1:8000` during development. Start the
API in a separate terminal from `backend/`:

```bash
python3 -m venv .venv
. .venv/bin/activate
pip install -r requirements.txt
alembic upgrade head
uvicorn api.main:app --host 127.0.0.1 --port 8000
```

Run API tests from `backend/` with `python -m pytest`. These tests use an
isolated SQLite database and mocked bridge results; they do not represent live
CUPS verification. Install the test dependencies with
`pip install -r requirements-dev.txt`.

## API capabilities and boundaries

- OpenAPI is available at `/docs` on the API host.
- Printer, active job, history, quota, process, and host metrics endpoints read
  actual CUPS/toolkit/Linux state. Process and system-monitoring endpoints are
  administrator-only.
- Job submission is streamed to a size-limited staging directory and then
  validated by the existing file/history module. The API also rejects request
  bodies larger than the configured file limit plus multipart overhead.
  Cancellation is restricted to the job owner or an administrator.
- Scheduling calls the existing FCFS, SJF, SRTF, non-preemptive priority, and
  Round Robin functions. Preemptive priority is not implemented by the
  existing backend and is therefore not advertised.
- Printer creation/editing, host setup, and process signals remain on the
  server-side administrative CLI. The web UI does not simulate those actions.
- SQL stores web credentials, sessions, and web audit events. Existing
  `job_history.db`, `quota.db`, and `roles.db` remain authoritative for their
  current CLI workflows; no migration of those files is implied.

## Validation boundary

Use an Ubuntu/Debian CUPS host for end-to-end checks: authenticate a provisioned
user, submit a supported file, verify the live CUPS job and persistent toolkit
history, cancel an owned pending job, compare scheduling output with the CLI,
and verify role/quota denials. This Windows workstation cannot run CUPS,
systemd, Linux groups, `/proc` process inspection, or the existing Bash suite.
