# Docker Compose stack guidelines

Status: **living document** · started 2026-11-28 · basis for the compose
scaffolding/operations skill

Scope: conventions for every compose project in `docker-clusters/`. Each
project keeps its own README; project-specific decisions, deviations, and
exceptions live there. Update this file when a convention changes — a stale
rule is worse than none.

## 1. Hard rules

| # | Rule |
|---|---|
| R1 | Persistent state lives in **named Docker volumes**. No host bind mounts for data, databases, uploads, certificates, or logs. |
| R2 | Bind mounts are allowed **only** for read-only configuration files that are deliberately edited on the host (`:ro`, single file, no directory trees). Each project lists its exceptions in its README and comments them in `compose.yml`. |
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
├── compose.<mode>.yml     # optional overlays (committed or deployment-rendered)
├── env.example             # documented template, committed
├── .env                    # local values, gitignored, chmod 600
├── .gitignore
├── README.md               # services, layout, run book, exceptions, decisions
├── test/                   # Robot suites when tests exist (see §9)
└── docs/                   # project-local notes when they outgrow README
```

One repository per stack. Do not put two unrelated stacks in one compose file;
compose has no service-level project isolation. Project-specific config files
(read-only bind mounts) are named and documented in the project README.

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
  Scratch-based images with no shell or probe binary set
  `healthcheck: {disable: true}` with a comment and document the host-side
  probe in the README.
- Set `TZ: ${TZ:-UTC}` on services whose logs/schedules are time-sensitive.
- No `version:` key (obsolete). No `container_name:` unless an external system
  requires a fixed name; it breaks scaling and project isolation.

## 4. Networking, ingress, and service discovery

- Default bridge network for services that need egress (web apps, workers).
- `internal: true` network for databases, caches, and anything that must not
  reach the internet.
- Only the edge joins both the shared ingress network and the app network.
- Ingress modes (application stacks):

| Mode | `COMPOSE_FILE` | Ingress |
|---|---|---|
| Local/dev | `compose.yml:compose.dev.yml` | loopback publish, e.g. `127.0.0.1:8000:8080` |
| Shared proxy | `compose.yml:compose.proxy.yml` | joins an external proxy network |
| Dedicated IP | `compose.yml:compose.macvlan.yml` | in-stack proxy on a macvlan address |

- An edge stack (proxy/web server) is the exception to R6: it publishes
  `80`/`443` in the base file because publishing is its function.
- Publish ports with an explicit bind address. `127.0.0.1` for local-only,
  `0.0.0.0` when the LAN must reach it. Document every published port in the
  README table.
- Make host ports configurable (`${SERVICE_HTTP_PORT:-8080}:8080`) to avoid
  collisions on shared hosts.
- Publish UDP only when the protocol needs it (QUIC/HTTP3, DNS, WireGuard).
- A stable cross-project ingress network may be **owned by the edge stack**
  under a fixed, env-parameterized `name:` (e.g.
  `${INGRESS_NETWORK:-ingress}`); downstream projects reference it as
  `external: true` with the same name. Ownership is acceptable when the edge is
  the only producer of that traffic; backends attach before/with the edge, and
  Docker keeps the network while endpoints exist. Prefer bootstrapped external
  only when consumers must start independently of the edge.
- Host-specific external network membership (macvlan LAN, shared proxies) is
  rendered per deployment as an overlay (e.g. by Ansible) and added to
  `COMPOSE_FILE`; the committed base stays network-agnostic, and generated
  overlays are gitignored. Parameterize network names in env, not membership.
- **Ingress opt-in is by label.** A service is published only when it carries
  the edge controller's label prefix (cluster: `caddy.*`); absence means no
  site is generated. There is no central list of published services.
- **Dashboard opt-in is independent.** A service appears in the cluster
  homepage only when it carries `homepage.*` labels. Ingress labels do not
  imply dashboard visibility, and vice versa; add only the keys a service
  needs (group, name, icon, href, description, widget).

## 5. Volumes and bind-mount exceptions

Default: `volumes: { service-data: }` and mount at the image's documented state
path. Never use `driver_opts` with `device:`/`o: bind` to fake a bind mount.

Backups operate on volumes from a throwaway container (`--volumes-from`), not by
copying host paths.

Bind mounts are the exception: read-only, no state written back, no
credentials, single file, documented in `compose.yml` and in the project's
README exception register (stack, mount, mode, justification). The one accepted
non-file exception is a read-only local Docker API socket for a controller that
needs it; justify it and keep the host single-tenant. Test-only read-only
fixtures are governed by §9.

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
- Never bake secrets into images, compose files, or committed config files.

## 7. Image and lifecycle conventions

- Pin the tag **and verify it resolves** before writing it:
  `docker manifest inspect <image>:<tag>` (or the registry API when the daemon
  cannot reach the registry).
- Prefer `-alpine` variants unless the project needs glibc or a vendor base.
- Upgrades are a reviewed diff of the tag in `compose.yml`, followed by
  `docker compose config -q` and `up -d --wait` (with a healthcheck where the
  image provides one; probe the surface otherwise).
- Config-changing upgrades: validate the config with the service's own tool
  before restart, or let its controller reconcile and verify the surface.

## 8. Validation and operations

Run from the project directory, in this order:

```sh
docker compose config -q                 # syntax, interpolation, required vars
docker compose up -d --wait              # start; waits for health where defined
docker compose ps                        # health/state
docker compose logs --tail=100 <service>
```

- `config -q` also catches unset `:?` variables — run it after every edit,
  including `env.example`-driven changes.
- `up -d --wait` must return 0; a failed healthcheck (where the image defines
  one) is a failed change. If the image has no healthcheck, probe its surface.
- Exercise the actual surface for behavior changes: the service's health or
  HTTP endpoint, not just container state.
- Tear down with `docker compose down`; volumes are intentionally retained.
  Use `down -v` only when data loss is the explicit goal.
- Use in-process reload only where it does not discard generated state.
  Controllers that generate their own config must not be hand-reloaded; edit
  the source config and let the controller reconcile, or restart the container.

## 9. Testing

Robot Framework suites live in `test/`; `test/test.sh` creates a venv under
`test/.venv`, installs `test/requirements.txt`, runs every suite under
`test/suites/`, and writes reports to `test/out` (both gitignored).

- **Share only version-controlled read-only inputs.** The compose file(s) and
  the checked-in read-only config they mount are the contract. A **contract
  suite** starts the stack unchanged (only project, ports and names isolated),
  validates the config and serves its surface. Config that is not part of the
  checked-in standard goes under `test/fixtures/` and is mounted at the same
  target in a separate mechanism suite. Tests must not read the root `.env`,
  `env.example`, generated overlays, or scripts.
- Keep the two roles separate: **contract** (checked-in compose + config) and
  **mechanism/behavior** (fixtures). Shared compose invocation lives in
  `test/resources/stack.resource`.
- Fixtures replace read-only mounts **by target** (Compose merges `volumes`
  lists by target, so socket/state mounts are inherited) and rename owned
  networks through env vars. Avoid `!override`: it duplicates mounts and hides
  base changes.
- **No env file.** Pass an explicit empty file
  (`--env-file test/fixtures/empty.env`) so Compose cannot load the project's
  `.env`. Do not invoke tests through `COMPOSE_FILE`; pass `-f` explicitly.
- **All variables are defined in the suite.** Use
  `Set Environment Variable` in suite setup for every Compose-interpolated
  variable, including empty, fixed and project-name values. Do not rely on
  shell defaults or ambient environment.
- **Avoid clashes with live stacks.** Use a dedicated project name per area
  (`-p <stack>-robot-<area>`), a fixed high host-port range, and names derived
  from that project for containers/networks. Never reuse a live stack's
  project, port, or network name; rename owned networks through env vars.
- **Deterministic setup and teardown.** Suite setup runs
  `down -v --remove-orphans` first, then `up -d`, then polls the surface.
  Teardown removes containers, volumes, and networks. Suites must be safe to
  run while live stacks exist on the same host.
- One suite per area (`test/suites/NN_<area>.robot`). `test/test.sh` picks up
  everything in that directory; run a single suite by passing its path.

## 10. Scaffolding checklist (skill input)

For a new stack `<name>`:

1. Create `<name>/` with a git repository; add `.gitignore` (`.env`, `backups/`,
   logs, editor dirs, and `test/out/`/`test/.venv/` when tests exist).
2. Choose images and verify exact tags.
3. Write `compose.yml` with `name:`, `x-defaults`, services, healthchecks,
   `depends_on` conditions, networks, and named volumes.
4. Decide ingress: loopback publish, shared proxy network, or dedicated edge;
   base publishes nothing unless the stack *is* the edge.
5. Write `env.example` covering every variable, required ones with values.
6. Sample/config files committed and mounted read-only; list the exception in
   the README.
7. Write `README.md`: services table, layout table, run book, configuration,
   ingress/TLS notes, operations, backup command, exception register,
   project decision log.
8. Add `test/`: a contract suite over the checked-in compose and config, plus
   mechanism suites with `test/fixtures` only for non-standard config; run
   `test/test.sh`.
9. Validate: `docker compose config -q`; then `up -d --wait` and probe the
   surface; tear down or leave running per the task.
10. Report the check run and its result; do not commit or push unless asked.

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
- Keep project-specific behavior, decisions, and deviations in the project
  README; this file stays generic.
- Follow §9 for tests: contract suite over the checked-in compose/config,
  fixtures only for non-standard config, and `test/test.sh` after behavior
  changes.
- Update the decision log below when a convention changes.

## Decision log

| Date | Decision | Rationale |
|---|---|---|
| 2026-11-30 | Services opt in to ingress (`caddy.*`) and dashboard visibility (`homepage.*`) through their own labels; absence means not published/listed. | Keeps exposure explicit and local to the service; no central registration list to drift or leak. |
| 2026-11-28 | Named volumes are the default for all state; no bind mounts. | Portability, permissions, project-scoped names, volume-based backup. |
| 2026-11-28 | Read-only config files are the mount exception; a read-only Docker API socket is the one accepted non-file entry. | Config must be editable/reviewable on the host without rebuilding images; controllers may need the API. |
| 2026-11-28 | The environment template is `env.example` (unhidden), not `.env.example`. | Hidden dotfiles are easy to miss in editors and file browsers. |
| 2026-11-28 | Optional env variables stay commented out with their default assignment (`# VAR=default`); only `COMPOSE_FILE` is active in `env.example`. | Copying the template applies the defaults exactly; overrides are opt-in and reviewable. |
| 2026-11-28 | The compose file set is declared in `.env` via `COMPOSE_FILE`; overlays are appended there. | One reviewable source of truth for which files merge; no per-invocation `-f` drift. |
| 2026-11-28 | Images without a shell/probe declare no healthcheck; probes run from the host. | A fake process check would hide failures. |
| 2026-11-30 | Test suites pass an explicit empty `--env-file` and define every Compose variable in the suite with isolated project/port/network names. | Keeps tests independent of deployment env files and live stacks. |
| 2026-11-30 | Test fixtures avoid `!override`: mounts are replaced by target and owned networks renamed via env vars. | Compose merges volume lists by target and env parameterization isolates network names, so fixtures inherit base mounts and cannot drift. |
| 2026-11-30 | The checked-in compose file and read-only config are the contract: a dedicated contract suite uses them unchanged; fixtures cover non-standard config. | Read-only config is version-controlled and safe to share; testing the real config catches drift while fixtures keep behavior assertions focused. |
