# syntax=docker/dockerfile:1.7

# pg18-pgrdf-console — PostgreSQL 18 + pgRDF + the pgRDF console in ONE container.
#
#   docker run -d --name pgrdf -p 127.0.0.1:3303:3303 ghcr.io/sporaxis-com/ociger-pg18-pgrdf-console
#   open http://localhost:3303            the console, already connected
#   http://localhost:3303/mcp             the same database for agents (MCP)
#
# (`127.0.0.1:` keeps it to this machine. The console has no login and reads
# everything in the database, so publishing the port to a network is a decision.)
#
# This repo compiles none of the three: PostgreSQL comes from the official
# image, pgRDF from its attested bundle, and the console from its own attested
# image. Each is added as a layer; the only code built here is this repo's own
# two small Go programs (the PostgreSQL launcher and the supervisor).
#
# No pgCK and no NATS: this is the pgRDF image. The CKP all-in-one is a
# different bundle (bundle-ck-allinone).

# EVERY BASE IMAGE BELOW IS PINNED BY DIGEST, tag kept for the reader. A tag is
# not a pin: postgres:18.7-trixie is rebuilt in place when Debian updates a
# package (measured 2026-12-23 — two pulls of that one tag differed in libc6,
# openssl and zstd). The release workflow builds this image twice (once to
# smoke it, once to publish it) and refuses to publish unless the two are
# identical file by file, which a base that moves between the builds would
# fail. Moving a digest is a deliberate edit, followed by the smoke.

ARG GIT_SHA=unknown
ARG BUNDLE_VERSION=dev
# pgRDF's attested bundle, one artifact per architecture. The defaults name the
# pinned version by tag. The release workflow overrides both with the exact
# manifest digests it has just verified the attestation of
# (scripts/verify-upstream-pg18-pgrdf-console.sh), so what is built from is
# what was verified, not whatever the tag names a minute later.
ARG PGRDF_BUNDLE_AMD64=ghcr.io/styk-tv/pgrdf-bundle:0.6.44-pg18-amd64
ARG PGRDF_BUNDLE_ARM64=ghcr.io/styk-tv/pgrdf-bundle:0.6.44-pg18-arm64
# The console, consumed as a published image pinned BY DIGEST: tag for the
# reader, index digest for the build. scripts/check-versions.sh compares both
# halves with versions.yaml, and the release workflow runs
# `gh attestation verify` on this digest, and on each architecture inside it,
# before anything is built from it.
ARG PGRDF_CONSOLE_IMAGE=ghcr.io/styk-tv/pgrdf-console:0.5.4@sha256:fca753b091d8c306510560737b9b81277a5a53c14e01d7771794d609dda0c57d

FROM --platform=$BUILDPLATFORM golang:1.24-trixie@sha256:5835f052b784aa39f2fe9070def3568605c8bc3fcd810f10402066348b61e716 AS launcher_build
ARG TARGETARCH
WORKDIR /src
COPY go.mod ./
COPY go.sum ./
COPY cmd/ociger-pg-launcher/main.go ./cmd/ociger-pg-launcher/main.go
COPY internal/launcher ./internal/launcher
RUN CGO_ENABLED=0 GOOS=linux GOARCH=$TARGETARCH go build -trimpath -ldflags='-s -w' -o /out/ociger-pg-launcher ./cmd/ociger-pg-launcher

FROM --platform=$BUILDPLATFORM golang:1.24-trixie@sha256:5835f052b784aa39f2fe9070def3568605c8bc3fcd810f10402066348b61e716 AS supervisor_build
ARG TARGETARCH
WORKDIR /src
COPY go.mod ./
COPY go.sum ./
COPY cmd/ociger-supervisor/main.go ./cmd/ociger-supervisor/main.go
COPY internal/supervisor ./internal/supervisor
RUN CGO_ENABLED=0 GOOS=linux GOARCH=$TARGETARCH go build -trimpath -ldflags='-s -w' -o /out/ociger-supervisor ./cmd/ociger-supervisor


# pgRDF: the attested extension bundle, per arch. Same pull as the pg18 base
# bundle, so both carry the same bytes for one versions.yaml pin.
FROM --platform=$BUILDPLATFORM ghcr.io/oras-project/oras:v1.2.2@sha256:cd549d80c4aa89638aea5964a3cd8193a6dd8abf939a43b5d562c24dbab08ff1 AS pgrdf_fetch
ARG TARGETARCH
ARG PGRDF_BUNDLE_AMD64
ARG PGRDF_BUNDLE_ARM64
WORKDIR /work
RUN set -eux; \
  case "$TARGETARCH" in \
    amd64) ref="$PGRDF_BUNDLE_AMD64" ;; \
    arm64) ref="$PGRDF_BUNDLE_ARM64" ;; \
    *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
  esac; \
  /bin/oras pull --output /work "$ref"; \
  mkdir -p /out; \
  tar -xzf "pgrdf-0.6.44-pg18-glibc-${TARGETARCH}.tar.gz" -C /out --strip-components=1; \
  test -s /out/lib/pgrdf.so; \
  test -s /out/share/extension/pgrdf.control; \
  test -s /out/share/extension/pgrdf--0.6.44.sql


# The console: one binary at /pgrdf-console, a CA bundle, and its home folder.
FROM ${PGRDF_CONSOLE_IMAGE} AS console_source


# PostgreSQL: server, initdb, and the two client programs a person needs to
# load data and check the server from inside the container (psql, pg_isready).
# pgRDF requires PostgreSQL >= 18.7 (it does not load on 18.6), so the minor is
# pinned and the smoke asserts the running server's version against it.
# The xterm terminal descriptions are for psql's line editor under
# `docker exec -it`. The last RUN stops the build, rather than the first boot,
# if pgRDF or the console cannot resolve a library on this base.
FROM postgres:18.7-trixie@sha256:5bf055c7e002b432aea71501b03b09c53097f68e4456a87529efb48637fae579 AS postgres_source
RUN set -eux; \
  mkdir -p /out/bin /out/etc /out/usr/lib/postgresql/18/bin /out/usr/lib/postgresql/18/lib /out/usr/share/postgresql /out/usr/share/postgresql/18/extension /out/usr/share/postgresql/18/tsearch_data /out/usr/share/postgresql/18/timezonesets /out/var/lib/postgresql /out/var/run/postgresql; \
  cp -L /bin/sh /out/bin/sh; \
  for b in postgres initdb psql pg_isready; do cp -L "/usr/lib/postgresql/18/bin/$b" "/out/usr/lib/postgresql/18/bin/$b"; done; \
  cp -L /usr/lib/postgresql/18/lib/dict_snowball.so /out/usr/lib/postgresql/18/lib/dict_snowball.so; \
  cp -L /usr/lib/postgresql/18/lib/plpgsql.so /out/usr/lib/postgresql/18/lib/plpgsql.so; \
  cp -L /usr/share/postgresql/18/catalog_version /out/usr/share/postgresql/18/catalog_version; \
  cp -L /usr/share/postgresql/18/errcodes.txt /out/usr/share/postgresql/18/errcodes.txt; \
  cp -L /usr/share/postgresql/18/postgres.bki /out/usr/share/postgresql/18/postgres.bki; \
  cp -L /usr/share/postgresql/18/information_schema.sql /out/usr/share/postgresql/18/information_schema.sql; \
  cp -L /usr/share/postgresql/18/snowball_create.sql /out/usr/share/postgresql/18/snowball_create.sql; \
  cp -L /usr/share/postgresql/18/sql_features.txt /out/usr/share/postgresql/18/sql_features.txt; \
  cp -L /usr/share/postgresql/18/system_functions.sql /out/usr/share/postgresql/18/system_functions.sql; \
  cp -L /usr/share/postgresql/18/system_views.sql /out/usr/share/postgresql/18/system_views.sql; \
  cp -L /usr/share/postgresql/18/system_constraints.sql /out/usr/share/postgresql/18/system_constraints.sql; \
  cp -a /usr/share/postgresql/18/tsearch_data/. /out/usr/share/postgresql/18/tsearch_data/; \
  cp -a /usr/share/postgresql/18/timezonesets/. /out/usr/share/postgresql/18/timezonesets/; \
  cp -L /usr/share/postgresql/postgresql.conf.sample /out/usr/share/postgresql/postgresql.conf.sample; \
  cp -L /usr/share/postgresql/18/postgresql.conf.sample /out/usr/share/postgresql/18/postgresql.conf.sample; \
  cp -L /usr/share/postgresql/18/pg_hba.conf.sample /out/usr/share/postgresql/18/pg_hba.conf.sample; \
  cp -L /usr/share/postgresql/18/pg_ident.conf.sample /out/usr/share/postgresql/18/pg_ident.conf.sample; \
  cp -L /usr/share/postgresql/18/pg_service.conf.sample /out/usr/share/postgresql/18/pg_service.conf.sample; \
  cp -L /usr/share/postgresql/18/psqlrc.sample /out/usr/share/postgresql/18/psqlrc.sample; \
  cp -L /usr/share/postgresql/18/extension/plpgsql.control /out/usr/share/postgresql/18/extension/plpgsql.control; \
  cp -L /usr/share/postgresql/18/extension/plpgsql--*.sql /out/usr/share/postgresql/18/extension/; \
  printf 'root:x:0:0:root:/root:/bin/sh\npostgres:x:999:999:postgres:/var/lib/postgresql:/bin/sh\nconsole:x:65532:65532:pgrdf-console:/home/nonroot:/bin/false\n' > /out/etc/passwd; \
  printf 'root:x:0:\npostgres:x:999:\nconsole:x:65532:\n' > /out/etc/group; \
  for f in /usr/lib/postgresql/18/bin/postgres /usr/lib/postgresql/18/bin/initdb /usr/lib/postgresql/18/bin/psql /usr/lib/postgresql/18/bin/pg_isready /usr/lib/postgresql/18/lib/plpgsql.so /usr/lib/postgresql/18/lib/dict_snowball.so; do \
    ldd "$f" | tr -s '[:space:]' '\n' | grep '^/' | sort -u | xargs -r -I '{}' cp --parents '{}' /out; \
  done; \
  for t in xterm xterm-256color; do \
    f="$(find /usr/share/terminfo /lib/terminfo -name "$t" 2>/dev/null | head -1)"; \
    [ -z "$f" ] || cp --parents "$f" /out; \
  done
COPY --from=pgrdf_fetch /out/lib/pgrdf.so /out/usr/lib/postgresql/18/lib/pgrdf.so
COPY --from=pgrdf_fetch /out/share/extension/ /out/usr/share/postgresql/18/extension/
# The console binary is linked against glibc too (libc, libm, libgcc_s). It is
# brought in here ONLY so ldd can copy what it needs for this arch; the binary
# itself is placed by its own COPY in the final stage.
COPY --from=console_source /pgrdf-console /tmp/pgrdf-console
RUN set -eux; \
  ldd /out/usr/lib/postgresql/18/lib/pgrdf.so | tr -s '[:space:]' '\n' | grep '^/' | sort -u | xargs -r -I '{}' cp --parents '{}' /out; \
  ldd /tmp/pgrdf-console | tr -s '[:space:]' '\n' | grep '^/' | sort -u | xargs -r -I '{}' cp --parents '{}' /out; \
  for f in /out/usr/lib/postgresql/18/lib/pgrdf.so /tmp/pgrdf-console; do \
    if ldd "$f" | grep 'not found'; then echo "unresolved library for $f on this base" >&2; exit 1; fi; \
    if ! ldd "$f" | grep -q 'libc\.so\.6 => /'; then echo "ldd resolved no C library for $f: it gave no usable answer on this platform" >&2; exit 1; fi; \
  done


FROM scratch
ARG GIT_SHA
ARG BUNDLE_VERSION
LABEL org.opencontainers.image.revision="${GIT_SHA}"
LABEL org.opencontainers.image.source="https://github.com/sporaxis-com/oci-germination"
LABEL org.opencontainers.image.version="${BUNDLE_VERSION}"
LABEL org.opencontainers.image.title="ociger-pg18-pgrdf-console"
LABEL org.opencontainers.image.description="PostgreSQL 18 with pgRDF and the pgRDF console in one container: the console's UI, /api and /mcp on port 3303, already connected to the database. Read-only by default. Scratch base, no pgCK, no NATS."
LABEL ck.bundle.role="prod"
LABEL ck.bundle.never-prod="false"

# Layer 1 — PostgreSQL 18 with pgRDF installed (files only; nothing runs yet).
COPY --from=postgres_source /out/ /

# Layer 2 and 3 — this repo's launcher and supervisor.
COPY --from=launcher_build /out/ociger-pg-launcher /usr/local/bin/ociger-pg-launcher
COPY --from=supervisor_build /out/ociger-supervisor /usr/local/bin/ociger-supervisor

# Layer 4 — THE CONSOLE, its own layer: the one binary, byte for byte as its
# attested image ships it.
COPY --from=console_source /pgrdf-console /usr/local/bin/pgrdf-console
# What the console's own image carries beside the binary: the CA bundle (for
# the https fetches it can be asked to make, e.g. a JWKS address when logins
# are on) and the home folder its backups go to, owned by the user it runs as.
COPY --from=console_source /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=console_source --chown=65532:65532 /home/nonroot/ /home/nonroot/

# First-boot SQL: CREATE EXTENSION pgrdf and the console's read-only role.
COPY bundles/bundle-pg18-pgrdf-console/init.sql /etc/ociger/pgrdf-console-init.sql

ENV PATH=/usr/local/bin:/usr/lib/postgresql/18/bin:/usr/bin:/bin
ENV PGDATA=/var/lib/postgresql/data
ENV OCIGER_SHARED_PRELOAD_LIBRARIES=pgrdf
ENV OCIGER_INITDB_SQL_FILE=/etc/ociger/pgrdf-console-init.sql
ENV OCIGER_SUPERVISOR_PROFILE=pgrdf-console

# ── WHO MAY REACH POSTGRESQL — declared here, visible in `docker inspect` ──
# Inside the container (loopback and the unix socket) PostgreSQL trusts the
# caller: that is how the console connects with no password, and how
# `docker exec -it <name> psql` works. From OUTSIDE the container a password
# is required (scram-sha-256), and the postgres role has none until the
# operator supplies OCIGER_POSTGRES_PASSWORD at first start. So publishing
# port 5432 without that variable exposes a database nobody can log in to,
# rather than an open one. No password is baked into this image.
ENV OCIGER_PG_HBA_REMOTE=scram-sha-256

# ── THE CONSOLE'S SETTINGS — its own variable names, unchanged ──
# The role it connects as is pgrdf_mcp__<PGRDF_INSTANCE>; init.sql creates
# exactly that one, so changing PGRDF_INSTANCE means creating the role too.
ENV PGRDF_INSTANCE=pgrdf
ENV PGRDF_DOOR=pgrdf
ENV PGRDF_HOST=127.0.0.1
ENV PGRDF_PORT=5432
ENV PGRDF_DB=postgres
# Read-only, and reachable through `docker run -p`: the console refuses to
# listen beyond loopback unless it cannot write (this pair) or logins are on.
ENV PGRDF_POSTURE=read-only
ENV CONSOLE_ALLOW_REMOTE=1
ENV HOST=0.0.0.0
ENV PORT=3303
# /mcp is served from the start. `-e CONSOLE_MCP=off` starts with it off (503).
ENV CONSOLE_MCP=on
# The address the console prints and shows for /mcp. Set it to the address
# people actually use when the port is mapped elsewhere.
ENV CONSOLE_PUBLIC_URL=http://localhost:3303
ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
# psql inside the container: connect as postgres to database postgres, and no
# pager or history file (this image has neither `more` nor a home for root).
ENV PGUSER=postgres
ENV PGDATABASE=postgres
ENV PSQL_PAGER=""
ENV PSQL_HISTORY=/dev/null

EXPOSE 3303 5432
VOLUME ["/var/lib/postgresql/data"]

# Liveness of the console only: it says the server answers, not that the
# database does. GET /api/door reports the database.
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD ["/usr/local/bin/pgrdf-console", "--health"]

ENTRYPOINT ["/usr/local/bin/ociger-supervisor"]
