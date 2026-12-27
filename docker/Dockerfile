FROM ubuntu:26.04

LABEL org.opencontainers.image.source=https://github.com/maquina-app/fragua-tools
LABEL org.opencontainers.image.description="Fragua agent runtime — full Rails stack with all native development libraries, for Docker / OrbStack"
# The definitions are MIT; the image also contains the proprietary fragua binary.
LABEL org.opencontainers.image.licenses="MIT AND LicenseRef-Fragua-Proprietary"

ENV DEBIAN_FRONTEND=noninteractive
ENV XDG_CONFIG_HOME=/fragua-config
ENV FRAGUA_WORKDIR=/fragua-workdir
# Per-tool config dirs, consolidated into two volumes by mount mode:
#   • /fragua-config  (rw)  — fragua + git + claude state/token
#   • /fragua-secrets (ro at runtime) — gh + ssh, the credentials the agent uses
#     but must not overwrite. gh and ssh store secrets in plaintext on Linux.
ENV GH_CONFIG_DIR=/fragua-secrets/gh
ENV GH_NO_UPDATE_NOTIFIER=1
ENV CLAUDE_CONFIG_DIR=/fragua-config/claude
ENV CODEX_HOME=/fragua-config/codex
# GitHub Copilot CLI: config, stored login and session state all live under
# COPILOT_HOME, so they persist in the fragua-config volume. Auto-update is off:
# a run must not swap the binary under the version the agent advertised —
# update it deliberately with `fragua-refresh-cli copilot`.
ENV COPILOT_HOME=/fragua-config/copilot
ENV COPILOT_AUTO_UPDATE=false
# This image runs as root by design (isolated container, no host mounts at
# runtime, isolated named volumes). Claude Code refuses
# --dangerously-skip-permissions as root unless it detects a recognized sandbox;
# IS_SANDBOX=1 is that signal, so the agent can run unattended. Set as ENV so it
# reaches the entrypoint/CMD, interactive shells, and `docker exec` alike.
ENV IS_SANDBOX=1
# Git reads its global config from here → persisted in the fragua-config volume,
# so identity is set once in-container instead of bind-mounting host ~/.gitconfig.
ENV GIT_CONFIG_GLOBAL=/fragua-config/gitconfig
# /usr/local/mise is the IMAGE baseline (Ruby + Node and the npm globals built
# into it). At runtime the entrypoint makes it mise's read-only system dir and
# moves the data dir to the fragua-data volume, so a version a project pins
# (node@22 via its mise.toml) installs ONCE into the volume and survives image
# rebuilds — see fragua-entrypoint.sh and SETUP.md.
ENV MISE_DATA_DIR=/usr/local/mise
ENV MISE_SYSTEM_DATA_DIR=/usr/local/mise
ENV MISE_CONFIG_DIR=/usr/local/mise/config
ENV PATH=/usr/local/mise/shims:/usr/local/mise/bin:$PATH

# ── Native extension libs ─────────────────────────────────────────────────────
# --no-install-recommends drops ~1.2GB (docs, GUI, gfortran, extra fonts). Things
# worth keeping from Recommends are listed explicitly below. Removing files in a
# later layer doesn't shrink the image, so each RUN cleans up after itself.
RUN apt-get update && apt-get install -y --no-install-recommends \
    \
    # build toolchain
    build-essential pkg-config cmake libclang-dev autoconf libtool \
    \
    # SSL / crypto
    libssl-dev \
    \
    # Ruby build deps
    libreadline-dev zlib1g-dev libyaml-dev libffi-dev \
    libgmp-dev libgdbm-dev libdb-dev \
    \
    # compression
    liblzma-dev libbz2-dev libzstd-dev \
    \
    # nokogiri
    libxml2-dev libxslt1-dev libexpat1-dev \
    \
    # databases
    sqlite3 libsqlite3-dev \
    libpq-dev \
    default-libmysqlclient-dev \
    \
    # Redis — hiredis fast client
    libhiredis-dev \
    \
    # gRPC / Protobuf
    libprotobuf-dev protobuf-compiler \
    \
    # image processing
    imagemagick libmagickwand-dev ghostscript libvips-dev libvips-tools \
    libwebp-dev libjpeg-turbo8-dev libpng-dev \
    libheif-dev libheif-plugin-aomenc libheif-plugin-libde265 libexif-dev libraw-dev \
    ffmpeg \
    \
    # PDF text extraction and QR/barcode reading (pdftotext, zbarimg) —
    # app tests that read generated PDFs need them on PATH
    poppler-utils zbar-tools \
    \
    # PDF fonts (Ubuntu 26.04 dropped wkhtmltopdf; use the bundled Chromium)
    fonts-liberation fonts-dejavu fonts-noto-core fonts-noto-cjk fonts-noto-color-emoji \
    \
    # geospatial (rgeo)
    libgeos-dev libproj-dev \
    \
    # font / graphics rendering
    libpango1.0-dev libcairo2-dev \
    \
    # node-gyp — native npm modules
    python3 \
    \
    # network + utils
    curl wget git ca-certificates gnupg openssh-client unzip xz-utils bzip2 \
    less file procps lsof tzdata netbase shared-mime-info dbus tini \
    \
    # rbnacl — JWT, modern crypto
    libsodium-dev \
    \
    # ruby-ldap, enterprise auth
    libsasl2-dev libsasl2-modules \
    \
    # libgdal-dev  # PostGIS / heavy geospatial (+150MB) — uncomment if needed
    \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# ── GitHub CLI ────────────────────────────────────────────────────────────────
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      | dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) \
        signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] \
        https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y --no-install-recommends gh \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# ── SSH known_hosts — let git authenticate to GitHub non-interactively ─────────
# Without this, the agent's first `git@github.com` push fails host-key
# verification ("Host key verification failed") before auth even happens.
RUN mkdir -p /etc/ssh \
    && ssh-keyscan -t rsa,ecdsa,ed25519 github.com 2>/dev/null >> /etc/ssh/ssh_known_hosts

# ── mise ──────────────────────────────────────────────────────────────────────
# Pinned: with 2026.12.19, `ruby` and `bundle` run mise itself when the amd64 image is
# built on an ARM Mac. Before raising it, check that a multi-arch build passes.
ARG MISE_VERSION=2026.12.6
RUN curl -fsSL https://mise.run | MISE_VERSION=v${MISE_VERSION} MISE_INSTALL_PATH=/usr/local/mise/bin/mise sh \
    && mise settings set experimental true

RUN mkdir -p /usr/local/mise/config \
    && cat > /usr/local/mise/config/config.toml <<'EOF'
[settings]
# Honor a project's .ruby-version / .nvmrc / .node-version. mise ignores these
# by default, so a repo that pins Ruby only in .ruby-version would silently get
# the default below instead of its own version.
idiomatic_version_file_enable_tools = ["ruby", "node"]

[tools]
# The first version listed is the default. The others are installed too, so a
# project that pins one of them finds it without a download.
ruby = ["4.1.0", "4.0.10", "4.0.9", "4.0.0"]
node = ["26", "26.7.0"]
EOF

RUN mise install --yes \
    && mise reshim \
    && rm -rf /root/.cache/mise

# ── Rust — compiles gems with no ready-made build for the newest Ruby ─────────
# rubydex, tokenizers, commonmarker and mxc stop at Ruby 4.0. Needs libclang (above).
COPY --from=docker.io/library/rust:1.100.1-slim-trixie /usr/local/rustup /usr/local/rustup
COPY --from=docker.io/library/rust:1.100.1-slim-trixie /usr/local/cargo /usr/local/cargo
ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo PATH=/usr/local/cargo/bin:$PATH

# ── Bundler — system libs for native gems ────────────────────────────────────
RUN bundle config set --global build.nokogiri \
        "--use-system-libraries --with-xml2-include=/usr/include/libxml2" \
    && bundle config set --global build.pg \
        "--with-pg-config=$(which pg_config)" \
    && bundle config set --global build.mysql2 \
        "--with-mysql-config=$(which mysql_config)" \
    && bundle config set --global build.hiredis \
        "--with-hiredis-dir=/usr"

# ── Ruby gems ─────────────────────────────────────────────────────────────────
RUN gem install bundler --no-document \
    && gem install rails --no-document \
    && rm -rf "$(gem env gemdir)"/cache/* /root/.cache/gem

# ── Claude Code + Fragua CLI ──────────────────────────────────────────────────
# Bump CLI_REFRESH to re-fetch the latest Claude Code AND fragua release without
# a full --no-cache rebuild — it busts this layer and everything after it:
#   docker build --build-arg CLI_REFRESH=$(date +%s) ...
ARG CLI_REFRESH=0

# Security updates: runs on --no-cache and --refresh-cli builds alike.
RUN echo "apt refresh=${CLI_REFRESH}" \
    && apt-get update && apt-get upgrade -y --no-install-recommends \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

RUN echo "cli refresh=${CLI_REFRESH}" \
    && npm install -g @anthropic-ai/claude-code \
    && npm cache clean --force

RUN curl -fsSL \
    https://github.com/maquina-app/fragua-tools/releases/latest/download/install.sh | sh

RUN curl -fsSL \
    https://github.com/maquina-app/recuerd0-cli/releases/latest/download/install.sh | sh

RUN curl -fsSL \
    https://github.com/maquina-app/equipr/releases/latest/download/install.sh | sh

RUN npm install -g @openai/codex \
    && npm cache clean --force

RUN npm install -g @github/copilot \
    && npm cache clean --force

# Browser: Google Chrome from its apt repo, so --no-cache/--refresh-cli builds pick
# up patches. Also the path Playwright's `--browser chrome` expects. The build fails
# below MIN_CHROME. Runs as root, so Chrome needs --no-sandbox (Playwright and
# agent-browser pass it); don't configure --sandbox.
ARG MIN_CHROME=156.0.8078.73
RUN curl -fsSL https://dl.google.com/linux/linux_signing_key.pub \
      | gpg --dearmor -o /usr/share/keyrings/google-chrome.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" \
        > /etc/apt/sources.list.d/google-chrome.list \
    && apt-get update && apt-get install -y --no-install-recommends google-chrome-stable \
    && dpkg --compare-versions "$(dpkg-query -W -f='${Version}' google-chrome-stable)" ge "$MIN_CHROME" \
    && ln -sf /usr/bin/google-chrome-stable /usr/local/bin/chromium \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# agent-browser ships binaries for every OS; keep this platform's only.
RUN npm install -g agent-browser playwright \
    && case "$(dpkg --print-architecture)" in arm64) keep=linux-arm64 ;; *) keep=linux-x64 ;; esac \
    && find "$(npm root -g)/agent-browser/bin" -type f -name 'agent-browser-*' ! -name "agent-browser-$keep" -delete \
    && mise reshim \
    && npm cache clean --force
ENV AGENT_BROWSER_EXECUTABLE_PATH=/usr/local/bin/chromium

# Node / TypeScript toolchain. `pnpm add -g` lands in the fragua-data volume.
RUN npm install -g typescript tsx pnpm yarn \
    && mise reshim \
    && npm cache clean --force
ENV PNPM_HOME=/fragua-data/pnpm
ENV PATH=/fragua-data/pnpm/bin:$PATH

RUN gh extension install basecamp/gh-signoff

# ── Gems at runtime — mise points them at a folder per Ruby on the volume ──────
# Compiled gems can't be shared between Rubies: with one GEM_HOME, a volume holding
# Ruby 4.0 gems made `bundle install` fail on 4.1. mise sets GEM_HOME for the Ruby it
# picked (a list when the default lists several). Commands from any gem land in one bin
# on PATH and run under the current Ruby. Written here, after the build's own
# `gem install`s, so those stay in the image.
RUN printf 'gem: --bindir /fragua-data/mise/gems/bin\n' > /usr/local/mise/config/gemrc \
    && cat >> /usr/local/mise/config/config.toml <<'EOF'

[env]
GEM_HOME = { value = "/fragua-data/mise/gems/{% if tools.ruby.version is defined %}{{ tools.ruby.version }}{% else %}{{ tools.ruby[0].version }}{% endif %}", tools = true }
GEMRC = "/usr/local/mise/config/gemrc"
BUNDLE_SYSTEM_BINDIR = "/fragua-data/mise/gems/bin"
EOF

# Config/secret dirs, plus the runtime-toolchain volume mountpoint. The agent's
# own SSH dir is a symlink into the (read-only at runtime) secrets volume, so the
# key lives beside the gh token and the agent can use but not overwrite it.
RUN mkdir -p \
        /fragua-config /fragua-config/claude /fragua-config/codex /fragua-config/copilot \
        /fragua-config/agents/skills \
        /fragua-secrets/gh /fragua-secrets/ssh \
        /fragua-workdir \
        /fragua-data/mise/gems/bin /fragua-data/npm /fragua-data/bin \
        /fragua-data/mise /fragua-data/pnpm-store /fragua-data/corepack \
    && printf '[settings]\ncli_auth_credentials_store = "file"\n' > /fragua-config/codex/config.toml \
    && printf '{"storeTokenPlaintext": true, "autoUpdate": false}\n' > /fragua-config/copilot/settings.json \
    && rm -rf /root/.ssh \
    && ln -s /fragua-secrets/ssh /root/.ssh \
    && chmod 700 /fragua-secrets/ssh \
    && rm -rf /root/.agents \
    && ln -s /fragua-config/agents /root/.agents \
    && rm -rf /root/.claude \
    && ln -s /fragua-config/claude /root/.claude \
    && mkdir -p /root/.cache /root/.local/state \
    && ln -s /fragua-config/equipr/cache /root/.cache/equipr \
    && ln -s /fragua-config/equipr/state /root/.local/state/equipr

# npm CLI promote/install helper — called by fragua-refresh-cli with <bin> <pkg> <mode>
RUN cat > /usr/local/bin/fragua-npm-cli <<'EOF'
#!/bin/sh
set -e
bin=$1; pkg=$2; mode=${3:-all}
# The image's npm globals live under whatever prefix mise set up, not
# /usr/local. Ask npm with the volume prefix unset so we resolve the image
# baseline instead of the volume copy we are about to replace.
ipfx=$(NPM_CONFIG_PREFIX= npm prefix -g 2>/dev/null || true); ipfx=${ipfx:-/usr/local}
base=$ipfx/bin/$bin; bpkg=$ipfx/lib/node_modules/$pkg
vol=/fragua-data/npm/bin/$bin
vpkg=/fragua-data/npm/lib/node_modules/$pkg; do_net=0
ver() { [ -x "$1" ] || return 0; { "$1" --version 2>/dev/null || "$1" version 2>/dev/null; } | grep -oE '[0-9]+(\.[0-9]+)+' | head -n1; }
is_newer() { [ -n "$1" ] || return 1; [ -n "$2" ] || return 0; [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]; }
case "$mode" in
  all)        do_net=1 ;;
  if-missing) [ -x "$vol" ] || do_net=1 ;;
  promote)
    bv=$(ver "$base"); vv=$(ver "$vol")
    if [ -e "$base" ] && { [ ! -e "$vol" ] || is_newer "$bv" "$vv"; }; then
      echo "==> promoting $bin ${vv:-(absent)} -> ${bv:-?} from the image baseline"
      rm -rf "$vpkg"; mkdir -p "$(dirname "$vpkg")"
      cp -a "$bpkg" "$(dirname "$vpkg")/"
      # The baseline bin is a relative symlink into its own node_modules; reuse
      # that target verbatim so the volume link resolves inside the volume.
      tgt=$(readlink "$base" 2>/dev/null || true)
      case "$tgt" in
        ../lib/node_modules/*) ln -sf "$tgt" "$vol" ;;
        *) cp -a "$base" "$vol" ;;
      esac
    fi ;;
esac
# Must not be a bare `[ ... ] && cmd`: that returns 1 when do_net=0 and `set -e`
# would abort the caller mid-way through its CLI list.
if [ "$do_net" = 1 ]; then npm install -g "$pkg"; fi
EOF
RUN chmod +x /usr/local/bin/fragua-npm-cli

# Runtime CLI refresh: maintains the /fragua-data (PATH-first) copies. Entrypoint
# runs it --promote each boot. Keep this file lean (Apple Container Dockerfile limit).
RUN cat > /usr/local/bin/fragua-refresh-cli <<'EOF'
#!/bin/sh
set -e
MODE=all; ONLY=""
for a in "$@"; do
  case "$a" in
    --promote)     MODE=promote ;;
    --if-missing)  MODE=if-missing ;;
    claude|codex|copilot|fragua|recuerd0|equipr) ONLY="$a" ;;
    *) echo "usage: fragua-refresh-cli [--promote|--if-missing] [claude|codex|copilot|fragua|recuerd0|equipr]" >&2; exit 1 ;;
  esac
done
export NPM_CONFIG_PREFIX=/fragua-data/npm
mkdir -p /fragua-data/npm/lib/node_modules/@anthropic-ai /fragua-data/npm/lib/node_modules/@openai /fragua-data/npm/lib/node_modules/@github /fragua-data/npm/bin /fragua-data/bin

# The volume holds arch-specific binaries. If it was filled on another arch
# (image rebuilt or pulled for a different platform) those copies are junk:
# dynamically linked ones fail outright, static ones silently run under QEMU.
# Drop them so this run re-promotes from the image baseline.
ARCH=$(uname -m); STAMP=/fragua-data/.arch
mach() { od -An -tx1 -j18 -N2 "$1" 2>/dev/null | tr -d ' \n'; }
stale=0
if [ -f "$STAMP" ]; then
  [ "$(cat "$STAMP" 2>/dev/null)" = "$ARCH" ] || stale=1
elif [ -e /fragua-data/bin/fragua ] && [ -e /usr/local/bin/fragua ]; then
  # No stamp: volume predates it, so compare ELF machine against the baseline.
  [ "$(mach /fragua-data/bin/fragua)" = "$(mach /usr/local/bin/fragua)" ] || stale=1
fi
if [ "$stale" = 1 ]; then
  echo "==> volume CLI copies are for another arch - clearing so this boot re-promotes"
  rm -rf /fragua-data/npm/lib/node_modules/@anthropic-ai/claude-code \
         /fragua-data/npm/lib/node_modules/@openai/codex \
         /fragua-data/npm/lib/node_modules/@github/copilot \
         /fragua-data/npm/bin/claude /fragua-data/npm/bin/codex /fragua-data/npm/bin/copilot \
         /fragua-data/bin/fragua /fragua-data/bin/recuerd0 /fragua-data/bin/equipr
  # Runtimes a project installed (mise) re-install on first use (shims
  # auto-install a missing pinned version), and gems on the next `bundle install`.
  rm -rf /fragua-data/mise/installs /fragua-data/mise/shims /fragua-data/mise/gems
fi
printf '%s\n' "$ARCH" > "$STAMP" 2>/dev/null || true
want() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }

# version via `--version` (fragua/claude) or the `version` subcommand (recuerd0)
ver() { [ -x "$1" ] || return 0; { "$1" --version 2>/dev/null || "$1" version 2>/dev/null; } | grep -oE '[0-9]+(\.[0-9]+)+' | head -n1; }

is_newer() {
  [ -n "$1" ] || return 1
  [ -n "$2" ] || return 0
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]
}

static_cli() {  # <name> <install-url> — single static binary CLIs (fragua, recuerd0)
  want "$1" || return 0
  base=/usr/local/bin/$1; vol=/fragua-data/bin/$1; do_net=0
  case "$MODE" in
    all)        do_net=1 ;;
    if-missing) [ -x "$vol" ] || do_net=1 ;;
    promote)
      bv=$(ver "$base"); vv=$(ver "$vol")
      if [ ! -x "$vol" ] || is_newer "$bv" "$vv"; then
        echo "==> promoting $1 ${vv:-(absent)} -> ${bv:-?} from the image baseline"
        install -D -m 0755 "$base" "$vol"
      fi ;;
  esac
  if [ "$do_net" = 1 ]; then
    echo "==> installing the latest $1 CLI into the volume"
    curl -fsSL "$2" | sh
    install -D -m 0755 "$base" "$vol"
  fi
}
static_cli fragua   https://github.com/maquina-app/fragua-tools/releases/latest/download/install.sh
static_cli recuerd0 https://github.com/maquina-app/recuerd0-cli/releases/latest/download/install.sh
static_cli equipr   https://github.com/maquina-app/equipr/releases/latest/download/install.sh

if want claude; then fragua-npm-cli claude @anthropic-ai/claude-code "$MODE"; fi
if want codex;  then fragua-npm-cli codex  @openai/codex             "$MODE"; fi
if want copilot; then fragua-npm-cli copilot @github/copilot          "$MODE"; fi

echo "==> active CLIs:"
command -v fragua && fragua --version 2>/dev/null || true
command -v claude && claude --version 2>/dev/null || true
command -v codex && codex --version 2>/dev/null || true
command -v copilot && copilot --version 2>/dev/null || true
command -v recuerd0 && recuerd0 version 2>/dev/null || true
command -v equipr && equipr --version 2>/dev/null || true
EOF
RUN chmod +x /usr/local/bin/fragua-refresh-cli

# ── Entrypoint — load the Claude + Copilot tokens + wire the runtime-toolchain volume ─────
# 1. Claude token: write it into the fragua-config volume once during setup and
#    the agent picks it up on every run — no env needed. An explicit
#    CLAUDE_CODE_OAUTH_TOKEN in the environment still wins if you'd rather pass it.
#    Copilot is the same idea with /fragua-config/copilot-github-token →
#    COPILOT_GITHUB_TOKEN, for a fine-grained token instead of `copilot login`.
#    That variable and no other: Copilot would also read GH_TOKEN, which is gh's.
#    The entrypoint also re-creates Copilot's settings file, because a
#    fragua-config volume made before this image hides the one baked in above —
#    and without storeTokenPlaintext a `copilot login` has no keychain to land in.
# 2. Toolchain redirect: point gem/npm installs at the rw /fragua-data volume so
#    runtime `gem install` / `bundle install` / `npm install -g` survive a
#    rebuild. This is set HERE (runtime), not as a build ENV — otherwise the
#    build-time installs above would target a path the empty volume later hides,
#    and `--refresh-cli` could not refresh them.
RUN cat > /usr/local/bin/fragua-entrypoint.sh <<'EOF'
#!/bin/sh
set -e
if [ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ] && [ -r /fragua-config/claude-oauth-token ]; then
  CLAUDE_CODE_OAUTH_TOKEN="$(cat /fragua-config/claude-oauth-token)"
  export CLAUDE_CODE_OAUTH_TOKEN
fi
if [ -z "${COPILOT_GITHUB_TOKEN:-}" ] && [ -r /fragua-config/copilot-github-token ]; then
  COPILOT_GITHUB_TOKEN="$(cat /fragua-config/copilot-github-token)"
  export COPILOT_GITHUB_TOKEN
fi
if [ ! -e /fragua-config/copilot/settings.json ]; then
  mkdir -p /fragua-config/copilot 2>/dev/null \
    && printf '{"storeTokenPlaintext": true, "autoUpdate": false}\n' > /fragua-config/copilot/settings.json \
    || true
fi
mkdir -p /fragua-data/mise/gems/bin /fragua-data/npm /fragua-data/bin /fragua-data/mise \
  /fragua-data/pnpm-store /fragua-data/corepack 2>/dev/null || true
export NPM_CONFIG_PREFIX=/fragua-data/npm
export MISE_DATA_DIR=/fragua-data/mise
export MISE_SYSTEM_DATA_DIR=/usr/local/mise
export MISE_TRUSTED_CONFIG_PATHS=/fragua-workdir
export MISE_YES=1
export npm_config_store_dir=/fragua-data/pnpm-store
export COREPACK_HOME=/fragua-data/corepack
export PATH="/fragua-data/mise/gems/bin:/fragua-data/npm/bin:/fragua-data/bin:/fragua-data/mise/shims:${PATH}"
fragua-refresh-cli --promote || echo "warn: CLI promote skipped (using whatever is on PATH)" >&2
# Shims for binaries only a volume install provides (e.g. pnpm under a pinned
# Node). The baseline's shims stay in /usr/local/mise/shims, still on PATH; any
# shim is a mise wrapper, so `node` resolves a project's pinned version wherever
# it was installed.
mise reshim 2>/dev/null || echo "warn: mise reshim failed" >&2
exec "$@"
EOF
RUN chmod +x /usr/local/bin/fragua-entrypoint.sh

# Replicate the same exports for shells that bypass the entrypoint — login shells
# (`exec ... bash -l`, /etc/profile.d) and non-login interactive bash
# (`exec ... bash`, /etc/bash.bashrc) — so the token + toolchain paths are present.
RUN cat > /etc/profile.d/fragua-runtime.sh <<'EOF'
if [ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ] && [ -r /fragua-config/claude-oauth-token ]; then
  export CLAUDE_CODE_OAUTH_TOKEN="$(cat /fragua-config/claude-oauth-token)"
fi
if [ -z "${COPILOT_GITHUB_TOKEN:-}" ] && [ -r /fragua-config/copilot-github-token ]; then
  export COPILOT_GITHUB_TOKEN="$(cat /fragua-config/copilot-github-token)"
fi
export NPM_CONFIG_PREFIX=/fragua-data/npm
export MISE_DATA_DIR=/fragua-data/mise
export MISE_SYSTEM_DATA_DIR=/usr/local/mise
export MISE_TRUSTED_CONFIG_PATHS=/fragua-workdir
export MISE_YES=1
export npm_config_store_dir=/fragua-data/pnpm-store
export COREPACK_HOME=/fragua-data/corepack
export PATH="/fragua-data/mise/gems/bin:/fragua-data/npm/bin:/fragua-data/bin:/fragua-data/mise/shims:${PATH}"
EOF

RUN { \
      echo '[ -r /fragua-config/claude-oauth-token ] && export CLAUDE_CODE_OAUTH_TOKEN="$(cat /fragua-config/claude-oauth-token)"'; \
      echo '[ -r /fragua-config/copilot-github-token ] && export COPILOT_GITHUB_TOKEN="$(cat /fragua-config/copilot-github-token)"'; \
      echo 'export NPM_CONFIG_PREFIX=/fragua-data/npm'; \
      echo 'export MISE_DATA_DIR=/fragua-data/mise MISE_SYSTEM_DATA_DIR=/usr/local/mise MISE_TRUSTED_CONFIG_PATHS=/fragua-workdir MISE_YES=1'; \
      echo 'export npm_config_store_dir=/fragua-data/pnpm-store COREPACK_HOME=/fragua-data/corepack'; \
      echo 'export PATH="/fragua-data/mise/gems/bin:/fragua-data/npm/bin:/fragua-data/bin:/fragua-data/mise/shims:${PATH}"'; \
    } >> /etc/bash.bashrc

# Liveness: unhealthy when the daemon's last SUCCESSFUL heartbeat is stale (a
# wedge/partition) or unreadable. Surfaces in `docker ps` and lets an autoheal
# sidecar / orchestrator restart it. Note plain `docker compose` does NOT restart
# on unhealthy alone — the daemon's own liveness watchdog (fragua-cli) force-exits
# on the same condition so `restart: unless-stopped` recovers a wedge regardless;
# this HEALTHCHECK is the belt to that suspenders. 300s matches the daemon's
# livenessMaxStale; start-period covers boot + the first heartbeat.
HEALTHCHECK --interval=30s --timeout=10s --start-period=120s --retries=3 CMD \
  fragua status --json 2>/dev/null \
  | ruby -rjson -rtime -e 'd=(JSON.parse($stdin.read)["daemon"] rescue nil); t=d&&d["last_heartbeat_ok_at"]; exit 1 unless t; exit((Time.now-Time.parse(t))<300 ? 0 : 1)'

# tini is PID 1 so orphaned processes (Chrome's helpers above all) get reaped.
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/fragua-entrypoint.sh"]
CMD ["fragua", "agent", "--workdir", "/fragua-workdir"]
