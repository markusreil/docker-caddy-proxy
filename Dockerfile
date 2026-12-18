# Build the base Caddyfile into the image instead of bind-mounting ./Caddyfile.
# Selection is driven by build args:
#
#   LOCAL_CERTS=true|false          use Caddy's internal CA for all sites
#   USE_CUSTOM_CA=true|false        use an existing CA (ca.crt + ca.key)
#
# When USE_CUSTOM_CA=true the CA material is bind-mounted at runtime from
# CA_CERT_PATH/CA_KEY_PATH (see compose.yml volumes).
FROM alpine:3.21 AS selector
ARG LOCAL_CERTS=true
ARG USE_CUSTOM_CA=false
WORKDIR /out
COPY . /src
RUN set -e; \
    if [ "${USE_CUSTOM_CA}" = "true" ]; then \
        cp /src/Caddyfile.custom-ca /out/Caddyfile; \
    elif [ "${LOCAL_CERTS}" = "true" ]; then \
        cp /src/Caddyfile /out/Caddyfile; \
    else \
        cp /src/Caddyfile.acme /out/Caddyfile; \
    fi

FROM lucaslorentz/caddy-docker-proxy:2.13.1-alpine
COPY --from=selector /out/Caddyfile /etc/caddy/Caddyfile