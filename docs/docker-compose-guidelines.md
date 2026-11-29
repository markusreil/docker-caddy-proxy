# Docker Compose stack guidelines

Status: **living document** · started 2026-11-28 · basis for the compose
scaffolding/operations skill

Scope: conventions for every compose project in `docker-clusters/`. Each
project keeps its own README; this file holds the rules that apply to all of
them and the decision log for exceptions. Update it in the same session a new
rule or exception is introduced — a stale rule is worse than none.

Worked example: the `caddy/` project in this repository.

## 1. Hard rules

| # | Rule |
|---|---|
| R1 | Persistent state lives in **named Docker volumes**. No host bind mounts for data, databases, uploads, certificates, or logs. |
| R2 | Bind mounts are allowed **only** for read-only configuration files that are deliberately edited on the host (`:ro`, single file, no directory trees). Each one is listed in the exception register (§5) and commented in `compose.yml`. |
| R3 | Images are pinned to an exact `x.y.z` tag (optionally `-alpine`). No `latest`, no floating `2`, no implicit `:latest`. Verify the tag exists before committing it. |
| R4 | Every committed compose project has `compose.yml`, `env.example`, `.gitignore`, and `README.md`. `.env` is never committed (gitignored, mode `600`). |
| R5 | Required configuration fails fast: `${VAR:?message}` in compose, so the stack refuses to start instead of booting half-configured. Optional values use `${VAR:-default}` and are documented in `env.example`. |
| R6 | The edge publishes ports; application stacks do not. Application ingress is an overlay file selected via `COMPOSE_FILE`. |
| R7 | Every long-running service has `restart: unless-stopped`, bounded `json-file` logging, and a healthcheck where the image supports one. |
| R8 | A change is not done until `docker compose config -q` passes; behavior changes additionally need the stack exercised (`up -d --wait`, then the relevant request/endpoint). |

Rationale for R1: named volumes survive `docker compose down`, are prefixed by
the compose project so stacks cannot collide, are included in
`docker volume ls`/backup tooling, and avoid host path, UID/GID, and SELinux
coupling. A bind mount silently ties the stack to one host's directory layout
and permissions.

## 2. Project layout

```
<project>/
├── compose.yml            # base stack; may include x-defaults anchor
├── compose.<mode>.yml     # optional ingress overlays (dev, proxy, macvlan)
├── env.example             # documented template, committed
├── .env                    # local values, gitignored, chmod 600
├── .gitignore
├── README.md               # services, layout, run book, ingress modes
├── Caddyfile               # read-only bind mount (edge stacks only)
└── docs/                   # project-local notes when they outgrow README
```

One repository per stack. Do not put two unrelated stacks in one compose file;
compose has no service-level project isolation.

## 3. compose.yml conventions

```yaml
# Conventions and rationale: docs/docker-compose-guidelines.md
name: ${COMPOSE_PROJECT_NAME:-<stack>}

x-defaults: &defaults
  restart: unless-stopped
  logging:
    driver: json-file
    options:
      max-size: "10m"
      max-file: "3"
```

- Set `name:` from `COMPOSE_PROJECT_NAME` so volume/network names are stable
  regardless of the checkout directory name.
- Merge `x-defaults` into every service with `<<: *defaults`.
- Share a repeated service shape (same image + env + volumes) with a second
  anchor; do not copy-paste.
- Use `depends_on: {service: {condition: service_healthy}}` for real
  dependencies once the dependency has a healthcheck.
- Healthchecks must use a binary the image actually ships. Alpine-based
  images generally have BusyBox `wget` but no `curl`; verify, do not assume.
  Scratch-based images (`hashicorp/http-echo`, `caddy-docker-proxy`) have no
  shell or probe binary: set `healthcheck: {disable: true}` with a comment and
  document the external probe in the README.
- Set `TZ: ${TZ:-UTC}` on services whose logs/schedules are time-sensitive.
- No `version:` key (obsolete). No `container_name:` unless an external system
  requires a fixed name; it breaks scaling and project isolation.

## 4. Networking and ingress

- Default bridge network for services that need egress (web apps, workers).
- `internal: true` network for databases, caches, and anything that must not
  reach the internet.
- Only the edge joins both the external proxy network and the app network.
- Ingress modes (application stacks, from the netbox precedent):

| Mode | `COMPOSE_FILE` | Ingress |
|---|---|---|
| Local/dev | `compose.yml:compose.dev.yml` | loopback publish, e.g. `127.0.0.1:8000:8080` |
| Shared proxy | `compose.yml:compose.nginx-proxy.yml` | joins external `${PROXY_NETWORK:-nginx-proxy}`, sets `VIRTUAL_HOST` |
| Dedicated IP | `compose.yml:compose.macvlan.yml` | in-stack proxy on a macvlan address |

- An edge stack (Caddy/nginx) is the exception to R6: it publishes `80`/`443`
  in the base file because publishing is its function.
- Publish ports with an explicit bind address. `127.0.0.1` for local-only,
  `0.0.0.0` when the LAN must reach it. Document every published port in the
  README table.
- Make host ports configurable (`${SERVICE_HTTP_PORT:-8080}:8080`) to avoid
  collisions on shared hosts.
- Publish UDP only when the protocol needs it (QUIC/HTTP3, DNS, WireGuard).
- Host-specific external network membership (macvlan LAN, shared proxies) is
  rendered per deployment as an overlay (e.g. by Ansible) and added to
  `COMPOSE_FILE`; the committed base stays network-agnostic, and generated
  overlays are gitignored. Parameterize network names in env, not membership.

## 5. Volumes and the bind-mount exception register

Default: `volumes: { service-data: }` and mount at the image's documented state
path. Never use `driver_opts` with `device:`/`o: bind` to fake a bind mount.

Backups operate on volumes from a throwaway container (`--volumes-from`), not by
copying host paths.

Exception register — every bind mount in any stack must appear here:

| Stack | Mount | Mode | Justification |
|---|---|---|---|
| `caddy` | `./Caddyfile:/etc/caddy/Caddyfile` | `ro` | Human-edited server config; must be reviewable/diffable in git and reloadable without rebuilding an image. Contains no secrets or state. |
| `caddy` | `/var/run/docker.sock:/var/run/docker.sock` | `ro` | `caddy-docker-proxy` must read container labels and addresses to generate sites; label-driven ingress is this family's chosen edge. The read-only socket still exposes the Docker API, so the host stays single-tenant. |

Rules for adding an exception: read-only, no state written back, no
credentials, documented in `compose.yml` next to the mount and in the project
README. Everything except the Docker API socket must be a single config file;
writable mounts, secret files, and host directories are rejected.

## 6. Configuration and secrets

- `env.example` is the contract: every variable the stack reads appears
  there, required ones with a placeholder value. Optional variables stay
  commented out **with their default assignment** (`# VAR=default`), so
  copying the template leaves every default in effect; only `COMPOSE_FILE`
  is active. Uncomment a line to override it.
- `COMPOSE_FILE` is declared in `env.example` and lists every compose file in
  merge order (base first). Overlays are selected by editing that line, not by
  ad-hoc `-f` flags, so the file set is reviewable and identical for every
  invocation.
- `.env` is gitignored and `chmod 600`; README's run book creates it.
- High-value secrets (API keys, database passwords) may use file-based secrets
  under `secrets/` (gitignored, mode `0400`) when the image supports
  `*_FILE` variables; otherwise environment variables with `:?` are accepted
  for lab use and noted as such.
- Never bake secrets into images, compose files, or Caddyfiles that are
  committed. Caddy's `basicauth` hashes are derived credentials — still do not
  commit plaintext.

## 7. Image and lifecycle conventions

- Pin the tag **and verify it resolves** before writing it:
  `docker manifest inspect <image>:<tag>` (or the registry API when the daemon
  cannot reach the registry).
- Prefer `-alpine` variants unless the project needs glibc or a vendor base.
- Upgrades are a reviewed diff of the tag in `compose.yml`, followed by
  `docker compose config -q` and a healthcheck-backed `up -d --wait`.
- Caddy upgrades: check the release notes for Caddyfile directive changes,
  then `caddy validate` before reload.

## 8. Caddy stacks (worked example: `caddy/`)

Caddy is the default edge in this cluster family, in label-driven mode:
`lucaslorentz/caddy-docker-proxy` generates sites from container labels and
reloads Caddy gracefully. Plain `caddy` cannot read labels.

- The edge image is pinned (`2.13.1-alpine`). Labels are ordinary Caddyfile
  directives: `caddy` (site address), `caddy.reverse_proxy: "{{upstreams 8080}}"`,
  `caddy.tls: internal`, and so on.
- `Caddyfile` is the config exception, `:ro`. The proxy extends it through
  `CADDY_DOCKER_CADDYFILE_PATH=/etc/caddy/Caddyfile`; it does not replace it.
- The Docker API socket from §5 is required; label discovery does not work
  without it.
- Ingress networks default to the networks attached to the proxy container.
  In a single-network stack that is the project's default network and
  auto-detection is reliable. Set `CADDY_INGRESS_NETWORKS` explicitly once
  extra networks exist.
- Label changes apply on Docker events. Base Caddyfile changes are re-read on
  the 30s polling interval. Never run `caddy reload --config` by hand: it
  replaces the generated config and drops label-defined sites until the next
  regeneration. Restart the container to force a re-read.
- The proxy image is scratch-based: no shell or probe binary. It declares
  `healthcheck: {disable: true}` and the README documents the host-side HTTP
  probe; `up -d --wait` only waits for running.
- `/data` (certificates, ACME account, local CA) and `/config` (generated
  config autosave) are named volumes. Losing `/data` means re-issuing every
  certificate; include it in backups.
- Caddy logs JSON access logs to stdout; retention is the Docker log driver's
  job (R7), not a log file inside the volume.
- Environment substitution uses `{$VAR:default}`. Compose passes
  `CADDY_DOMAIN`, `ACME_EMAIL`, `TZ`.
- TLS mode is explicit per deployment:
  - public name → global `email`, ACME over HTTP-01/TLS-ALPN, inbound `80`/`443`
    required;
  - LAN name → label `caddy.tls: internal` (per site) or global `local_certs`
    in the Caddyfile; distribute `/data/caddy/pki/authorities/local/root.crt`
    to clients.
- Certificates are **per host** by default; the internal CA issues them
  without DNS or rate limits. Wildcards (`*.home.arpa`) are opt-in: they need
  a wildcard site block, cover one label only, and make Caddy terminate TLS
  for unconfigured names too. `tls_automate_names` (2.11.6+) is unavailable in
  the pinned proxy image (Caddy 2.11.4); Caddy ≥2.10 reuses a managed wildcard
  for configured subdomains.
- Publish TCP `80`/`443` and UDP `443` (HTTP/3). Drop the UDP mapping where
  QUIC is unusable; clients fall back to TCP.
- The base Caddyfile keeps commented samples (reverse proxy, file server,
  redirect) and a working placeholder site, so the stack serves something
  before any labels exist.
- Test services stay in `compose.test.yml` and override nothing in the base
  stack; they only add label-configured backends.
- The full Caddy and caddy-docker-proxy environment variable list, with
  defaults, lives as commented entries under `environment:` in `compose.yml`.
  `.env`/`env.example` carry only deployment variables; image/plugin knobs
  are not wired through it.

## 9. Validation and operations

Run from the project directory, in this order:

```sh
docker compose config -q                 # syntax, interpolation, required vars
docker compose up -d --wait              # start; blocks on healthchecks
docker compose ps                        # health/state
docker compose logs --tail=100 <service>
```

- `config -q` also catches unset `:?` variables — run it after every edit,
  including `env.example`-driven changes.
- `up -d --wait` must return 0; a healthcheck failure is a failed change.
- Exercise the actual surface for behavior changes: `curl -k https://localhost/`
  for the Caddy placeholder, the app's health endpoint for app stacks.
- Tear down with `docker compose down`; volumes are intentionally retained.
  Use `down -v` only when data loss is the explicit goal.
- Config reloads prefer in-process reload (`caddy reload`, `nginx -s reload`)
  over restarting the container.

## 10. Scaffolding checklist (skill input)

For a new stack `<name>`:

1. Create `<name>/` with a git repository; add `.gitignore` (`.env`, `backups/`,
   logs, editor dirs).
2. Choose images and verify exact tags.
3. Write `compose.yml` with `name:`, `x-defaults`, services, healthchecks,
   `depends_on` conditions, networks, and named volumes.
4. Decide ingress: loopback publish, shared proxy network, or dedicated edge;
   base publishes nothing unless the stack *is* the edge.
5. Write `env.example` covering every variable, required ones with values.
6. Sample config files (e.g. `Caddyfile`) committed and mounted read-only;
   register the exception (§5).
7. Write `README.md`: services table, layout table, run book, configuration,
   ingress/TLS notes, operations, backup command.
8. Validate: `docker compose config -q`; then `up -d --wait` and probe the
   surface; tear down or leave running per the task.
9. Report the check run and its result; do not commit or push unless asked.

## 11. Skill operating rules

- Read this file and the project README before editing a stack.
- Preserve R1/R2: reject or push back on bind mounts for state and on writable
  config mounts.
- Never invent image tags; verify against the registry.
- Never weaken a healthcheck to make `up --wait` pass — fix the service.
- Never auto-commit, auto-push, or tag. Git writes happen only on explicit
  request in the current turn.
- Keep `env.example` and README in sync with every compose change in the same
  edit batch.
- Update the decision log below when a convention changes.

## Decision log

| Date | Decision | Rationale |
|---|---|---|
| 2026-11-29 | Local TLS uses per-host certificates; wildcard certificates are opt-in only. | Internal CA issues per-host certs without DNS or rate limits; a wildcard adds a catch-all site and only pays off at scale. |
| 2026-11-28 | The environment template is `env.example` (unhidden), not `.env.example`. | Hidden dotfiles are easy to miss in editors and file browsers; `env.example` stays visible while `.env` remains the runtime file. |
| 2026-11-28 | Optional env variables stay commented out with their default assignment (`# VAR=default`); only `COMPOSE_FILE` is active in `env.example`. | Copying the template applies the defaults exactly; overrides are opt-in and reviewable. |
| 2026-11-28 | Named volumes are the default for all state; no bind mounts. | Portability, permissions, project-scoped names, volume-based backup. |
| 2026-11-28 | Read-only config files are the only mount exception; the Docker API socket is the one non-file entry. Register maintained in §5. | Config must be editable/reviewable on the host without rebuilding images; labels cannot be read without the socket. |
| 2026-11-28 | Label-driven ingress is the base design: `lucaslorentz/caddy-docker-proxy:2.13.1-alpine` in `compose.yml`, Docker socket read-only in the base stack. Test backends pin `hashicorp/http-echo:1.0.0` and stay in `compose.test.yml`. | Label configuration was the goal from the start; plain Caddy cannot read labels. Test services remain isolated in the overlay. |
| 2026-11-28 | Scratch-based images (proxy, http-echo) declare no healthcheck; probes run from the host. | No shell or probe binary in the image; a fake process check would hide failures. |
| 2026-11-28 | TLS mode is an explicit deployment choice: ACME for public names, `caddy.tls: internal` or `local_certs` for LAN. | Avoids silently attempting ACME on internal names; LAN deployments have no inbound internet. |
| 2026-11-28 | The compose file set is declared in `.env` via `COMPOSE_FILE`; overlays are appended there. | One reviewable source of truth for which files merge; no per-invocation `-f` drift. |
