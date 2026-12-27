# caddy

Docker Compose project for [Caddy](https://caddyserver.com/) as a label-driven
reverse proxy: [`caddy-docker-proxy`](https://github.com/lucaslorentz/caddy-docker-proxy)
reads container labels, generates site blocks, and reloads Caddy without
downtime. The base `Caddyfile` is baked into the image at build time (see
`Dockerfile`) and supplies global options and non-Docker sites.

## Services

| Service | Image | Purpose |
|---|---|---|
| `caddy` | `lucaslorentz/caddy-docker-proxy:2.13.1-alpine` | Label-driven edge on `80`, `443` (TCP + UDP/QUIC) |

## Layout

| Path | Purpose |
|---|---|
| `compose.yml` | Base stack: edge, base Caddyfile (built into image), Docker socket, volumes |
| `Dockerfile` | Build stage selecting the base Caddyfile from build args |
| `Caddyfile` | Default base config (local_certs on) |
| `Caddyfile.acme` | Base config for public ACME certificates (local_certs off) |
| `Caddyfile.custom-ca` | Base config issuing from an existing CA (ca.crt + ca.key) |
| `env.example` | Documented template; copy to `.env` |
| `test/` | Robot contract/mechanism suites; reports in `test/out` (gitignored) |
| `caddy-data`, `caddy-config` | Named volumes for certificates / generated config |

## Run

```sh
cp env.example .env && chmod 600 .env
docker compose up -d --wait
curl -k https://localhost/
```

The compose file set is declared in `.env` (`COMPOSE_FILE`), so overlays are
added there instead of passing `-f` flags.

The container healthcheck reads Caddy's admin API
(`http://127.0.0.1:2019/config/`) with the BusyBox `wget` the image ships, so
`docker compose up -d --wait` returns once Caddy is running with its config
loaded (`docker compose ps` shows `healthy`). The `curl` above probes the
served surface (expect the "Caddy is up" placeholder from `Caddyfile`). The
probe is independent of the site name and TLS mode; keep Caddy's admin
listener at its default `localhost:2019` (the healthcheck needs it).

The default site answers `https://localhost` with a certificate from Caddy's
internal CA, so browsers show a trust warning until that CA is installed.
To serve a real name, set `CADDY_DOMAIN` in `.env` before the first start and
enable the `email` global option in `Caddyfile` to use ACME.

## Configuration

- `CADDY_DOMAIN` — site hostname substituted into the base Caddyfile
  (default `localhost`).
- `ACME_EMAIL` — ACME account email; empty by default, used once the global
  option is enabled.
- `CADDY_BIND_ADDR` — bind address for published ports; `127.0.0.1` for
  loopback-only, default all interfaces.
- `CADDY_HTTP_PORT` / `CADDY_HTTPS_PORT` — host ports, defaults `80`/`443`.
- `COMPOSE_PROJECT_NAME` — project name; prefixes volumes and networks
  (default `caddy`).
- `WEB_PROXY_NETWORK` — name of the owned cross-project ingress network
  (default `web-proxy`).
- `TZ` — container timezone, default `UTC`.
- `LOCAL_CERTS` — build-time switch for the base config: `true` uses
  Caddy's internal CA (`Caddyfile`), `false` uses ACME (`Caddyfile.acme`).
  Default `true`.
- `CA_CERT_PATH` / `CA_KEY_PATH` — when set, build uses
  `Caddyfile.custom-ca` and bind-mounts these files into the container
  (CA with `pathlen >= 1`, or use the built-in `sign_with_root` variant).

All optional values are commented out in `env.example` with their defaults;
uncomment only the ones being overridden. The complete Caddy and
caddy-docker-proxy environment variable list, with defaults, is documented as
commented entries under `environment:` in `compose.yml`.

## Network

### Shared ingress network

By default `caddy` joins the stack's default network and `web-proxy`, the
stable cross-project ingress network owned by this stack. A deployment whose
client-facing ingress is a different network (e.g. macvlan) overrides the
service's network list with `networks: !override` (see Macvlan). Only one
caddy instance in the cluster owns the bridged path; additional instances
stay off it (see Multiple instances and VLANs). Downstream projects attach
to `web-proxy` as external and put their ingress labels there:

```yaml
# downstream compose.yml
services:
  app:
    networks:
      - web-proxy

networks:
  web-proxy:
    external: true
```

`web-proxy` has a fixed-name default (`WEB_PROXY_NETWORK`, default
`web-proxy`) so consumers can reference it; a deployment that renames it must
set the same name in every downstream project. Docker refuses to remove it
while any consumer endpoint exists, so `docker compose down` on this stack
leaves it in place while backends are attached; it is recreated by the next
`up` on a fresh host.

### Macvlan

Host-specific external networks — LAN macvlan segments, extra shared
segments — are still rendered per deployment by Ansible into an overlay that is
not committed (gitignored as `compose.*.generated.yml`). The macvlan network
itself must already exist on the host, e.g.:

```sh
docker network create -d macvlan \
  --subnet=<subnet> --gateway=<gateway> \
  --ip-range=<docker-pool> -o parent=<parent-interface> <macvlan-network>
```

The subnet/gateway/pool and parent must match the host's L2 segment; Docker
IPAM allocates container addresses from the pool (there is no DHCP).

Example rendered overlay:

```yaml
services:
  caddy:
    # !override replaces the base `default` + `web-proxy` list instead of
    # merging into it. List every network this instance needs.
    networks: !override
      macvlan: {}          # client-facing ingress (pin ipv4_address if needed)
      web-proxy: {}        # omit for a macvlan-only instance

networks:
  macvlan:
    external: true
    name: ${MACVLAN_NETWORK:-macvlan}
```

`networks: !override` is required whenever the base network list is not the
set this deployment wants. Compose merges service `networks` by default, so a
plain overlay that adds `macvlan` leaves `default` and `web-proxy` attached
too. The container's routing table then has a directly connected route only
for each attached Docker network; it has no route for the client's LAN subnet
(e.g. a different VLAN). Replies to such clients use the container's default
gateway. If that default is a bridge network (`default` or `web-proxy`), the
reply leaves via the Docker bridge/host instead of the ingress network's
gateway (the LAN router that actually reaches the client's network). That is
the wrong path: asymmetric routing that can bypass stateful firewalls or
break UDP/QUIC. The ingress network's gateway must be the default.

Which network wins the default route depends on the Docker/Compose version:
`gw_priority` selects it explicitly on Docker ≥28 with Compose ≥2.33.1;
older engines ignore it and fall back to network-name order. Verify the
result with `docker inspect`/`ip route` after deploy. For a macvlan-ingress
instance, make the macvlan network the default gateway (or give it the highest
`gw_priority`). For a bridge-only instance, `web-proxy` can be the default.

The deployed `.env` lists it after the base file:

```sh
COMPOSE_FILE=compose.yml:compose.networks.generated.yml
```

Render only networks that exist on that host; `external: true` networks are
never created by this stack. Ingress detection covers whatever networks are
attached, so label-configured containers on them are proxied automatically.

Docker's IPAM assigns the macvlan address from the network's subnet/IP range —
this is not DHCP, and the address can change when the container is recreated.
Pin it when DNS or firewall rules need stability (inside the `!override`
mapping):

```yaml
    networks: !override
      macvlan:
        ipv4_address: <macvlan-ip>   # inside the network's Docker IP range
      web-proxy: {}
```

Keep the pinned address outside the router's DHCP pool. The macvlan IP is
reachable from the LAN, not from the Docker host itself: host↔container
traffic over the parent interface needs a macvlan shim interface.

A container attached to a macvlan network cannot publish host ports: Docker
disables port mappings for it (`macvlan driver does not support port
mappings`). In macvlan mode clients reach caddy on its macvlan IP; the
published ports in the base file are inert. Pin the macvlan address when DNS
or firewall rules need stability.

Backends do not need a macvlan attachment to be proxied; keep them on the
bridge/shared ingress network. Macvlan is only caddy's client-facing path.

### Direct exposure (bypassing caddy)

Macvlan membership does not force services through the proxy. Both direct
paths remain available:

- **Bridged host interface:** publish a service's port on the host
  (`ports: ["0.0.0.0:8080:8080"]`) and reach it at the host IP; no labels.
- **Macvlan:** attach the service itself to the external network; Docker
  assigns an address (pin `ipv4_address` for stability) and clients use that
  IP directly. Use the macvlan IP, not host port publishing, which is
  unavailable for macvlan-attached containers.

Direct paths are independent of proxying; the edge only publishes services
carrying `caddy.*` labels on its ingress networks.

### Multiple instances and VLANs

- **One caddy per L2 segment/VLAN.** If backends span VLANs or disjoint
  networks, deploy a separate caddy compose project per segment, each with its
  own project name, volumes, ports, and macvlan network.
- **Never attach one caddy to multiple macvlans.** Multiple macvlan
  attachments cause default-route/egress ambiguity and cross-VLAN traffic
  inside the proxy.
- **Only one instance owns the shared default/bridged ingress.** One caddy is
  responsible for `web-proxy` (and its published host ports). Additional
  instances should be macvlan-only, or use their own distinct bridge networks;
  sharing the bridge ingress produces duplicate sites and host-port conflicts.
  The bridge owner must not join a macvlan network: Docker disables port
  mappings for macvlan-attached containers, so the two roles belong on
  separate instances.
- Each instance manages only the labels/backends reachable on its own ingress
  networks; keep `CADDY_INGRESS_NETWORKS` scoped accordingly when in doubt.

## Publishing a service

Put the service on `web-proxy` (or the stack's own default network for
same-project test services) and add labels; labels map to Caddyfile directives
(`caddy` is the site address):

```yaml
services:
  app:
    image: example/app:1.2.3
    networks:
      - web-proxy
    labels:
      # HTTP ingress: without caddy.* labels no site is generated.
      caddy: app.localhost
      caddy.tls: internal
      caddy.reverse_proxy: "{{upstreams 8080}}"
      # Dashboard: independent of ingress; without homepage.* labels the
      # service is not listed.
      homepage.group: Apps
      homepage.name: Example
      homepage.icon: example.svg
      homepage.href: https://app.localhost/
      homepage.description: Example service

networks:
  web-proxy:
    external: true
```

- Ingress is opt-in: the proxy ignores services without `caddy.*` labels.
- Dashboard visibility is independent: `homepage.*` labels are read by the
  homepage dashboard only; they do not affect proxying. Add only the keys the
  service needs (group, name, icon, href, description, widget).
- `{{upstreams 8080}}` resolves the container address on the ingress network.
- The base `Caddyfile` is extended, not replaced: the proxy appends the
  label-generated sites (`CADDY_DOCKER_CADDYFILE_PATH`).
- Ingress networks default to the networks attached to the `caddy` container
  (the base set is `default` and `web-proxy`; a deployment overlay may replace
  it with `networks: !override`, e.g. to add macvlan). Set
  `CADDY_INGRESS_NETWORKS` explicitly if that scope should be narrowed.
- Label changes apply on Docker events. Base `Caddyfile` changes require a
  rebuild (`docker compose up -d --build`) because the file is baked into
  the image.
- Validate the base file with
  `docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile`.
  Do **not** run `caddy reload --config` manually: it replaces the generated
  config and drops the label-defined sites until the next regeneration.

The proxy reads the Docker API through a read-only socket mount. That is
inherent to label discovery; keep the host single-tenant or front the socket
with a socket proxy if that changes.

## TLS

- **Public names:** enable the `email` global option; Caddy obtains and renews
  certificates over HTTP-01 (needs inbound `80`) or TLS-ALPN (needs `443`).
- **LAN names:** add `caddy.tls: internal` to the service labels, or uncomment
  `local_certs` in the `Caddyfile` to cover every site. Caddy's internal CA
  issues certificates, no ACME and no inbound internet access required.
  Export `/data/caddy/pki/authorities/local/root.crt` from the `caddy-data`
  volume to trust it on clients.
To issue from an existing CA instead, use `Caddyfile.custom-ca`: it
configures the `pki` app with the supplied `ca.crt`/`ca.key` and enables
`local_certs`. Mount the CA files as shown in that file.

Certificates are **per host** by default; the internal CA issues each hostname
without DNS validation. Wildcards (e.g. `*.home.arpa`) are opt-in: a wildcard
site block covers one label only and makes Caddy terminate TLS for
unconfigured names too. `tls_automate_names` (Caddy 2.11.6+) is not available
in the pinned image (Caddy 2.11.4); Caddy ≥2.10 reuses a managed wildcard for
configured subdomains.

### Double TLS (HTTPS upstream)

When a downstream server itself serves TLS (self-signed or internal CA), keep
its TLS enabled and have Caddy terminate the client-facing TLS and re-encrypt
to the upstream — TLS client→Caddy, TLS Caddy→upstream. This is also required
for gRPC/HTTP-2 clients: many servers only negotiate HTTP/2 over TLS, so a
plain-HTTP upstream breaks streaming even though simple HTTP requests work.

Configure it through labels like any other site; no Caddyfile change is
needed:

```yaml
services:
  app:
    networks:
      - web-proxy
    labels:
      caddy: app.localhost
      caddy.tls: internal
      # https:// is explicit: Caddy otherwise assumes plain HTTP upstream.
      caddy.reverse_proxy: "https://{{upstreams 8443}}"
      caddy.reverse_proxy.transport: http
      # Argument-less directive: empty label value emits an empty block line.
      caddy.reverse_proxy.transport.tls_insecure_skip_verify: ""
```

That generates:

```caddyfile
app.localhost {
	reverse_proxy https://<upstream>:8443 {
		transport http {
			tls_insecure_skip_verify
		}
	}
	tls internal
}
```

- `tls_insecure_skip_verify` is for self-signed or SAN-less upstream certs;
  traffic is still encrypted, but Caddy does not authenticate the upstream.
  If the upstream CA is known, mount it into the caddy container and replace
  skip-verify with `tls_trusted_ca_certs <path>` (plus `tls_server_name` when
  the certificate's SAN does not match the upstream address).
- `transport http` without `versions` keeps Caddy's default HTTP/1.1 + HTTP/2
  negotiation over TLS, which upstream gRPC servers rely on.
- The upstream must be reachable on an ingress network attached to caddy
  (`web-proxy` here) so `{{upstreams 8443}}` resolves; it needs no published
  ports.
- Clients connect to the public `https://app.<domain>:443` (explicit `:443`
  when a client requires a port) and trust Caddy's CA; they never need the
  upstream certificate.

## Operations

```sh
docker compose logs -f caddy          # JSON access logs go to stdout
docker compose up -d --build          # rebuild after base Caddyfile changes
docker compose down                   # volumes are kept
```

Certificate and CA state lives in `caddy-data` (`caddy-config` is regenerated);
back it up from a throwaway container rather than by copying container
filesystems:

```sh
mkdir -p backups
docker run --rm --volumes-from "$(docker compose ps -q caddy)" \
  -v "$PWD/backups:/backup" alpine \
  tar czf /backup/caddy-data-$(date +%F).tgz -C /data .
```

Image upgrade: diff the pinned tag, run `docker compose config -q` and
`docker compose up -d --wait`, validate the base `Caddyfile` with the new
image, then probe the surface.

## Tests

`test/test.sh` runs the Robot suites — contract over the checked-in
`compose.yml`/`Caddyfile`, plus mechanism suites using fixtures — and writes
reports to `test/out`. Mechanism suites cover default-network label routing
and macvlan ingress. The macvlan suite creates a disposable TEST-NET network on
the default-route interface (override with `MACVLAN_PARENT`) and skips when
macvlan is unavailable.

## Project-specific notes

This stack follows the cluster-wide compose conventions. The exceptions and
decisions specific to this project are recorded here.

### Bind-mount exceptions

| Mount | Mode | Justification |
|---|---|---|
| `${CA_CERT_PATH}:/etc/caddy/ca.crt` | `ro` | Existing CA certificate for the custom-CA variant (only when `CA_CERT_PATH` is set). |
| `${CA_KEY_PATH}:/etc/caddy/ca.key` | `ro` | Existing CA private key for the custom-CA variant (only when `CA_KEY_PATH` is set). |
| `/var/run/docker.sock:/var/run/docker.sock` | `ro` | `caddy-docker-proxy` reads container labels and addresses. Read-only still exposes the Docker API; the host stays single-tenant. |

Mechanism fixtures use the same read-only pattern with a `Caddyfile` under
`test/fixtures`.

### Dashboard labels

The `caddy` service opts into homepage with its own labels; `homepage.href`
follows `CADDY_DOMAIN`. Backends opt in independently with their `homepage.*`
labels (see Publishing a service).

### Decision log

| Date | Decision | Rationale |
|---|---|---|
| 2026-11-28 | Label-driven ingress is the base design: `lucaslorentz/caddy-docker-proxy:2.13.1-alpine` in `compose.yml`, Docker socket read-only. Test backends pin `hashicorp/http-echo:1.0.0` in `test/fixtures/`. | Plain Caddy cannot read labels; test services remain isolated. |
| 2026-11-30 | The edge stack owns the `web-proxy` network (env-parameterized name, default `web-proxy`); downstream projects reference it as external with the same name. | At most one proxy forwards traffic, so the network's only user is the edge; ownership keeps creation coupled to its consumer and avoids the boot-time external-network dependency seen before. |
| 2026-11-28 | Scratch-based fixture images (e.g. `http-echo`) declare no healthcheck; probes run from the host. | No shell or probe binary in the image; a fake process check would hide failures. |
| 2026-11-29 | Local TLS uses per-host certificates; wildcards are opt-in. | Internal CA issues per-host certs without DNS or rate limits; a wildcard adds a catch-all site and only pays off at scale. |
| 2026-11-28 | TLS mode is an explicit deployment choice: ACME for public names, `caddy.tls: internal` or `local_certs` for LAN. | Avoids silently attempting ACME on internal names; LAN deployments have no inbound internet. |
| 2026-12-23 | Deployment overlays that add a non-bridge ingress (e.g. macvlan) replace caddy's service networks with `networks: !override`, explicitly listing the networks the instance needs. | Compose merges service networks; the container has no route for clients' LAN subnets, so leaving `default` attached can make it the default gateway and send replies via the bridge/host path instead of the ingress network's gateway. |
| 2026-12-27 | `caddy` uses an in-container healthcheck: BusyBox `wget` GET on its admin API (`http://127.0.0.1:2019/config/`). | The Alpine-based proxy image ships `busybox` `wget`; the admin API confirms Caddy is running with config loaded regardless of site name or TLS mode. Supersedes the 2026-11-28 no-healthcheck entry for the proxy. |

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
Java via `JAVA_HOME`). The Alpine-based proxy image ships BusyBox and `curl`
but has no `certutil` or `JAVA_HOME`, so those backends are absent and Caddy
logs its own info line (`certutil`, `JAVA_HOME`, …).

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
