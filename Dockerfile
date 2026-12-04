# syntax=docker/dockerfile:1
ARG SOURCE_DATE_EPOCH=0

FROM ghcr.io/zewelor/ruby:4.0.10-slim@sha256:6b896afad58de3f77ef504747457012c1cf4d40b9f80e0900e0b32543e59866b AS base

WORKDIR /app

ARG SOURCE_DATE_EPOCH
ARG DEV_PACKAGES="build-essential git libyaml-dev openssh-client curl jq file xz-utils"
ARG WATCHEXEC_VERSION="2.4.3"
# Bump this snapshot when updating the installed Debian packages.
ARG DEBIAN_SNAPSHOT=20261204T000000Z

# We mount whole . dir into app, so vendor/bundle would get overwritten
ENV BUNDLE_PATH=/bundle \
  BUNDLE_BIN=/bundle/bin \
  BUNDLE_VERSION=system \
  GEM_HOME=/bundle \
  PATH="/bundle/bin:${PATH}"

# The Ruby base image creates app as UID/GID 1000:1000.
# Local rootless Compose overrides this user to access host-owned bind mounts.

# Install image tools.
# hadolint ignore=SC2086,DL3008
RUN <<EOF
set -eu
. /etc/os-release
cat > /etc/apt/sources.list.d/debian.sources <<SOURCES
Types: deb
URIs: https://snapshot.debian.org/archive/debian/${DEBIAN_SNAPSHOT}/
Suites: ${VERSION_CODENAME} ${VERSION_CODENAME}-updates
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.pgp
Check-Valid-Until: no

Types: deb
URIs: https://snapshot.debian.org/archive/debian-security/${DEBIAN_SNAPSHOT}/
Suites: ${VERSION_CODENAME}-security
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.pgp
Check-Valid-Until: no
SOURCES
chown app:app /app
apt-get update -o APT::Update::Error-Mode=any
apt-get install -y --no-install-recommends imagemagick
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
rm -f /var/log/apt/history.log /var/log/apt/term.log /var/log/dpkg.log \
    /var/log/alternatives.log /var/cache/ldconfig/aux-cache
EOF

FROM base AS basedev

# install dev dependencies
# hadolint ignore=SC2086,DL3008
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean && \
    apt-get update -o APT::Update::Error-Mode=any && \
    apt-get install -y --no-install-recommends \
    $DEV_PACKAGES && \
    rm -rf /tmp/* /var/tmp/* && \
    rm -f /var/log/apt/history.log /var/log/apt/term.log /var/log/dpkg.log \
    /var/log/alternatives.log /var/cache/ldconfig/aux-cache

# Install watchexec for development containers (replaces rerun)
# hadolint ignore=DL3003
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) \
        watchexec_arch="x86_64-unknown-linux-gnu"; \
        watchexec_sha256="0c7cd5bf16542fb66f5094ff968ee6ff9c22a18cfbc0e1228897a6f0a28bf71a" ;; \
      arm64) \
        watchexec_arch="aarch64-unknown-linux-gnu"; \
        watchexec_sha256="abaceb25bf4d0267dbcc81218404f588569b0b29e86c0e61304789add0b0021b" ;; \
      *) echo "Unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    tmpdir="$(mktemp -d)"; \
    curl -fsSL -o "$tmpdir/watchexec.tar.xz" "https://github.com/watchexec/watchexec/releases/download/v${WATCHEXEC_VERSION}/watchexec-${WATCHEXEC_VERSION}-${watchexec_arch}.tar.xz"; \
    printf '%s  %s\n' "$watchexec_sha256" "$tmpdir/watchexec.tar.xz" > "$tmpdir/watchexec.sha256"; \
    sha256sum -c "$tmpdir/watchexec.sha256"; \
    tar -C "$tmpdir" -xJf "$tmpdir/watchexec.tar.xz"; \
    install -m 0755 "$(find "$tmpdir" -type f -name watchexec -print -quit)" /usr/local/bin/watchexec; \
    rm -rf "$tmpdir"

FROM basedev AS dev

WORKDIR /

ENV BUNDLE_AUTO_INSTALL=false \
    BUNDLE_CLEAN=true

RUN mkdir -p "$BUNDLE_PATH" && \
    chown -R 1000:1000 "$BUNDLE_PATH"

USER 1000:1000

FROM basedev AS baseliveci

# Workdir is declared in this Dockerfile's base stage
# hadolint ignore=DL3045
COPY --chown=1000:1000 --chmod=0644 Gemfile Gemfile.lock ./

FROM baseliveci AS ci

# hadolint ignore=SC2086
RUN mkdir -p $BUNDLE_PATH && \
    chown -R 1000:1000 $BUNDLE_PATH

RUN bundle install "-j$(nproc)" --retry 3 && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git && \
    find "$BUNDLE_PATH" -path '*/extensions/*' -type f \( -name gem_make.out -o -name mkmf.log \) -delete && \
    find "$BUNDLE_PATH" -type d -perm /022 -exec chmod go-w {} +

FROM baseliveci AS live_builder

ENV BUNDLE_WITHOUT="development:test:jekyll_plugins"

RUN bundle install "-j$(nproc)" --retry 3 && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git && \
    find "$BUNDLE_PATH" -path '*/extensions/*' -type f \( -name gem_make.out -o -name mkmf.log \) -delete && \
    find "$BUNDLE_PATH" -type d -perm /022 -exec chmod go-w {} +

FROM base AS live

# We enable `BUNDLE_DEPLOYMENT` so that bundler won't take the liberty to upgrade any gems.
# APP_ENV for sinatra
ENV BUNDLE_DEPLOYMENT="1" \
  BUNDLE_WITHOUT="development:test:jekyll_plugins" \
  RUBYOPT='--disable-did_you_mean' \
  APP_ENV="production"

# Workdir is declared in this Dockerfile's base stage
# hadolint ignore=DL3045
COPY --chown=1000:1000 --from=live_builder $BUNDLE_PATH $BUNDLE_PATH
# hadolint ignore=DL3045
COPY --chown=1000:1000 --chmod=u=rwX,go=rX . ./

USER 1000:1000

CMD ["ruby", "bin/server.rb"]
