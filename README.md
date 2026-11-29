# caddy

Docker Compose project for [Caddy](https://caddyserver.com/) as a label-driven
reverse proxy: [`caddy-docker-proxy`](https://github.com/lucaslorentz/caddy-docker-proxy)
reads container labels, generates site blocks, and reloads Caddy without
downtime. The bind-mounted `Caddyfile` supplies global options and
non-Docker sites.

## Services

| Service | Image | Purpose |
|---|---|---|
| `caddy` | `lucaslorentz/caddy-docker-proxy:2.13.1-alpine` | Label-driven edge on `80`, `443` (TCP + UDP/QUIC) |
| `backend-1`, `backend-2` | `hashicorp/http-echo:1.0.0` | Test-only static responders (`compose.test.yml`) |

## Layout

| Path | Purpose |
|---|---|
| `compose.yml` | Base stack: edge, base Caddyfile, Docker socket, volumes |
| `compose.test.yml` | Test overlay: two label-configured backends |
| `Caddyfile` | Read-only base config, extended with label-generated sites |
| `env.example` | Documented template; copy to `.env` |
| `caddy-data`, `caddy-config` | Named volumes for certificates / generated config |
| `docs/docker-compose-guidelines.md` | Stack conventions; basis for the compose scaffolding skill |

## Run

```sh
cp env.example .env && chmod 600 .env
$EDITOR .env            # set CADDY_DOMAIN at minimum
docker compose up -d --wait
curl -k https://localhost/
```

The compose file set is declared in `.env` (`COMPOSE_FILE`), so overlays are
added there instead of passing `-f` flags.

The proxy image is scratch-based and has no probe binary, so it declares no
healthcheck; `up -d --wait` returns when the container is running. The `curl`
above is the probe (expect the "Caddy is up" placeholder from `Caddyfile`).

The default site answers `https://localhost` with a certificate from Caddy's
internal CA, so browsers show a trust warning until that CA is installed.
Set `CADDY_DOMAIN` to a real name and enable the `email` global option in
`Caddyfile` to use ACME.

## Configuration

- `CADDY_DOMAIN` — site hostname substituted into the base Caddyfile
  (default `localhost`).
- `ACME_EMAIL` — ACME account email; empty by default, used once the global
  option is enabled.
- `CADDY_BIND_ADDR` — bind address for published ports; `127.0.0.1` for
  loopback-only, default all interfaces.
- `CADDY_HTTP_PORT` / `CADDY_HTTPS_PORT` — host ports, defaults `80`/`443`.
- `TZ` — container timezone, default `UTC`.

All optional values are commented out in `env.example` with their defaults;
uncomment only the ones being overridden. The complete Caddy and
caddy-docker-proxy environment variable list, with defaults, is documented as
commented entries under `environment:` in `compose.yml`.

## Network

The committed stack is host-agnostic: `caddy` runs only on the project's
default network. Host-specific external networks — LAN macvlan segments,
shared proxy networks — are rendered per deployment by Ansible into an overlay
that is not committed (gitignored as `compose.*.generated.yml`).

Example rendered overlay:

```yaml
services:
  caddy:
    networks:
      - default
      - servers

networks:
  servers:
    external: true
    name: ${SERVERS_NETWORK:-servers}
```

The deployed `.env` lists it after the base file:

```sh
COMPOSE_FILE=compose.yml:compose.networks.generated.yml
```

Render only networks that exist on that host; `external: true` networks are
never created by this stack. Ingress detection covers whatever networks are
attached, so label-configured containers on them are proxied automatically.

Docker's IPAM assigns the macvlan address from the network's subnet/IP range —
this is not DHCP, and the address can change when the container is recreated.
Pin it when DNS or firewall rules need stability:

```yaml
    networks:
      default:
      servers:
        ipv4_address: 10.1.51.10   # inside the network's Docker IP range
```

Keep the pinned address outside the router's DHCP pool. The macvlan IP is
reachable from the LAN, not from the Docker host itself: host↔container
traffic over the parent interface needs a macvlan shim interface.

## Publishing a service

Put the service on the stack's default network and add labels; labels map to
Caddyfile directives (`caddy` is the site address):

```yaml
services:
  app:
    image: example/app:1.2.3
    labels:
      caddy: app.localhost
      caddy.tls: internal
      caddy.reverse_proxy: "{{upstreams 8080}}"
```

- `{{upstreams 8080}}` resolves the container address on the ingress network.
- Ingress networks default to the networks attached to the `caddy` container
  (this stack's default network). Set `CADDY_INGRESS_NETWORKS` explicitly if
  the stack grows additional networks.
- Label changes apply on Docker events. Base `Caddyfile` changes are re-read
  on the proxy's 30s poll.
- Validate the base file with
  `docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile`.
  Do **not** run `caddy reload --config` manually: it replaces the generated
  config and drops the label-defined sites until the next regeneration.

The proxy reads the Docker API through a read-only socket mount. That is
inherent to label discovery; keep the host single-tenant or front the socket
with a socket proxy if that changes.

## Test overlay

`compose.test.yml` adds two static backends whose labels generate their
sites. It overrides nothing in the base stack; the edge picks them up.

| Service | Image | Response / site |
|---|---|---|
| `backend-1` | `hashicorp/http-echo:1.0.0` | `hello from backend-1` at `backend-1.localhost` |
| `backend-2` | `hashicorp/http-echo:1.0.0` | `hello from backend-2` at `backend-2.localhost` |

Select the overlay in `.env` (the base file stays first):

```sh
COMPOSE_FILE=compose.yml:compose.test.yml
docker compose up -d --wait
curl -k --resolve backend-1.localhost:443:127.0.0.1 https://backend-1.localhost/
curl -k --resolve backend-2.localhost:443:127.0.0.1 https://backend-2.localhost/
```

Expected bodies: `hello from backend-1`, `hello from backend-2`. If
`CADDY_HTTPS_PORT` is not `443`, use that port in both `--resolve` and the URL.
Restore the normal stack with `COMPOSE_FILE=compose.yml`.

## TLS

- **Public names:** enable the `email` global option; Caddy obtains and renews
  certificates over HTTP-01 (needs inbound `80`) or TLS-ALPN (needs `443`).
- **LAN names:** add `caddy.tls: internal` to the service labels, or uncomment
  `local_certs` in the `Caddyfile` to cover every site. Caddy's internal CA
  issues certificates, no ACME and no inbound internet access required.
  Export `/data/caddy/pki/authorities/local/root.crt` from the `caddy-data`
  volume to trust it on clients.

## Operations

```sh
docker compose logs -f caddy          # JSON access logs go to stdout
docker compose restart caddy          # also re-reads the base Caddyfile
docker compose down                   # volumes are kept
```

State lives in named volumes; back them up from a throwaway container rather
than by copying container filesystems:

```sh
mkdir -p backups
docker run --rm --volumes-from "$(docker compose ps -q caddy)" \
  -v "$PWD/backups:/backup" alpine \
  tar czf /backup/caddy-data-$(date +%F).tgz -C /data .
```

Conventions and pre-flight checks: `docs/docker-compose-guidelines.md`.

## Known warnings

### UDP receive-buffer size (HTTP/3)

```
failed to sufficiently increase receive buffer size (was: 208 kiB,
wanted: 7168 kiB, got: 416 kiB)
```

Informational, not a failure: HTTP/3 still works, but the kernel caps the UDP
socket buffers at `net.core.rmem_max` / `net.core.wmem_max` (208 KiB by
default), which can drop packets only under high-bandwidth/high-RTT QUIC load.
On a LAN this is negligible.

These sysctls are **global, not namespaced**, so a container `sysctls:` entry
cannot set them (Docker refuses it). Configure the Docker host instead:

```ini
# /etc/sysctl.d/99-quic.conf
net.core.rmem_max = 7500000
net.core.wmem_max = 7500000
```

```sh
sudo sysctl --system
docker compose up -d --force-recreate caddy   # recreate the UDP listener
```

Alternatively, disable HTTP/3: remove the UDP `443` mapping **and** set
`servers { protocols h1 h2 }` globally — removing the mapping alone still
advertises `Alt-Svc: h3` and clients waste a QUIC attempt.

### certutil / trust-store install

```
warning: "certutil" is not available, install "certutil" with
"apt install libnss3-tools" or "yum install nss-tools" and try again
```

Caddy is trying to install its local-CA root into the **container's** trust
stores after the internal CA is first used (system store, NSS via `certutil`,
Java via `JAVA_HOME`). The proxy image is scratch-based, so none of those
backends exist and each logs its own info line (`certutil`, `JAVA_HOME`, …).

Issuance and serving are unaffected. Even a successful install would only
change the container's trust store, not the host's or browsers', and would be
lost on recreate — clients still need
`/data/caddy/pki/authorities/local/root.crt` imported manually.

Silence it by skipping the pointless attempt in the global options:

```caddyfile
{
	skip_install_trust
}
```

Verified on the pinned image: config valid, no warning at runtime, HTTPS still
served from the internal CA. Base `Caddyfile` changes apply on the 30s poll or
via `docker compose restart caddy`.
