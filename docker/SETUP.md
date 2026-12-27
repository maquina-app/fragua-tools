# Fragua on Docker / OrbStack — full setup guide

Run the [Fragua](https://fragua.app) agent in an isolated container on macOS
using **Docker** or **[OrbStack](https://orbstack.dev)**, with a complete Rails
stack and all native development libraries pre-installed.

**Why this setup:** maximum isolation + full stack. Agent runs — `bundle
install`, DB migrations, asset compilation, image processing, PDF generation —
all stay inside the `fragua-workdir` volume. All four volumes survive container
restarts and image rebuilds, so there's no re-login and no lost work after
an update. Nothing in your Mac's `~/` is exposed to agent writes.

> OrbStack is recommended on Apple silicon (lighter, faster, better SSH-agent
> handling), but plain Docker Desktop works too.

> **Already running the older five-volume layout** (`fragua-gh`, `fragua-ssh`,
> `fragua-claude`)? **Back up first**, then migrate — see
> [Migrating from the five-volume layout](#migrating-from-the-five-volume-layout)
> at the end before you rebuild.

---

## Phase 1 — Install the runtime + host tools

### 1a. Install OrbStack (or Docker Desktop)

```bash
brew install orbstack          # recommended
# — or — download Docker Desktop from docker.com/products/docker-desktop
docker --version && docker info
```

### 1b. Install Claude Code on your Mac (the only host tool needed)

Because the agent runs **entirely inside the container**, the only tool you need
on the Mac — besides Docker/OrbStack — is **Claude Code**, used once to mint the
agent's token (`claude setup-token`, Phase 3b; it needs a browser). Everything
else (`git`, `gh`, `fragua`, Ruby/Node) lives in the image, and all sign-ins
happen inside the container in Phase 3.

```bash
npm install -g @anthropic-ai/claude-code   # or the native installer; skip if already installed
```

> No host `gh auth login` / `fragua login` / `claude login` — those are done
> inside the container, so nothing on your Mac is wired into the agent.

---

## Phase 2 — Get the image

### Option A — pull the published image (fastest)

```bash
# 1. (only if the package is private) authenticate to GHCR
#    use a PAT with `read:packages`
docker login ghcr.io -u <github-username>

# 2. pull the image
docker pull ghcr.io/maquina-app/fragua-docker:latest

# 3. tag it locally so the guide's `local/fragua:latest` works
docker tag ghcr.io/maquina-app/fragua-docker:latest local/fragua:latest

# 4. confirm it's present
docker image ls | grep fragua
```

> Pulling avoids the 10–15 min build — you get the exact published image. To
> pin a specific build instead of `latest`, replace the tag in steps 2–3.

### Option B — build it yourself

From this directory (contains the `Dockerfile` and `build.sh`):

```bash
./build.sh --no-push                # builds ghcr.io/...:latest locally, no push
# or directly:
docker build -t local/fragua:latest .
```

The first build takes **~10–15 min** — the native-library layer is large.
Cached rebuilds are fast.

> `build.sh` already tags the result `local/fragua:latest` (the name this guide
> uses), so no manual `docker tag` is needed. If you rebuild while the agent is
> running, stop and remove the container (`docker stop fragua-agent && docker rm
> fragua-agent`) then re-run it (Phase 4b).

---

## Phase 3 — Create volumes + one-time setup (host-independent)

This setup keeps **everything inside named volumes** — credentials, Git identity,
and a dedicated SSH key — so the running agent depends on **nothing** from your
Mac (no `~/.gitconfig` bind, no SSH-agent forwarding, no token env). The only
host action is generating the Claude token once (it needs a browser).

### 3a. Create the four named volumes

```bash
docker volume create fragua-config     # fragua token, git identity, claude token + state → /fragua-config
docker volume create fragua-secrets    # gh token + SSH keypair → /fragua-secrets (ro at runtime)
docker volume create fragua-workdir    # agent work             → /fragua-workdir (FRAGUA_WORKDIR)
docker volume create fragua-data       # claude + fragua + recuerd0 + equipr CLIs, runtime gems + node modules → /fragua-data

# confirm all four exist before running the agent
docker volume ls | grep fragua
```

| Volume           | Mount path        | Runtime mode | Holds                                              |
| ---------------- | ----------------- | ------------ | -------------------------------------------------- |
| `fragua-config`  | `/fragua-config`  | `rw`         | fragua token + status/DB, `gitconfig` (`GIT_CONFIG_GLOBAL`), claude token + state (`CLAUDE_CONFIG_DIR=/fragua-config/claude`), codex + copilot login and state (`CODEX_HOME`, `COPILOT_HOME`), equipr config + skills cache/state (`/fragua-config/equipr`) + equipr-installed skills (`~/.claude` → `/fragua-config/claude`) |
| `fragua-secrets` | `/fragua-secrets` | `ro`*        | gh token (`GH_CONFIG_DIR=/fragua-secrets/gh`) + SSH keypair (`/root/.ssh` → `/fragua-secrets/ssh`) |
| `fragua-workdir` | `/fragua-workdir` | `rw`         | clones, `bundle install`, DBs, assets (`FRAGUA_WORKDIR`) |
| `fragua-data`    | `/fragua-data`    | `rw`         | `claude` + `fragua` + `recuerd0` + `equipr` CLIs (installed on first boot), plus runtime `gem install` / `bundle install` / `npm install -g` output (`GEM_HOME`, `NPM_CONFIG_PREFIX`), runtime versions a project pins (`MISE_DATA_DIR=/fragua-data/mise`, e.g. Node 22), and the pnpm store + corepack cache |

\* `fragua-secrets` is mounted **`rw` during the one-time setup below** (so you can
write the gh token + SSH key) and **`ro` for every normal run** — the agent uses
the credentials but can't overwrite them.

### 3b. Generate the Claude token on your Mac (one host step)

Claude Code's interactive `/login` uses a browser OAuth **redirect** that can't
complete in a headless container (you'd get `Invalid OAuth Request / Unknown
scope`). Generate a long-lived token on your Mac instead — you'll paste it into
the volume in the next step so the container never needs it from the host again:

```bash
# on the Mac — completes in your browser, prints a token
claude setup-token
```

Copy the printed token; you'll paste it inside the container below.

### 3c. One-time setup inside the container

Two steps — **Git identity** and the **SSH key** — let you choose:

- **Option A — reuse your existing host identity + key.** Copies them once into
  the volumes. Nothing new to register on GitHub. *Requires a passphrase-less
  private key* (a copied key can't prompt for a passphrase in the headless agent).
- **Option B — create a fresh identity + key for the container.** ⚠️ A new key
  and identity **must be registered on GitHub** (the steps below do this with
  `gh ssh-key add`), and commits will be attributed to the new name/email.

> **Recommendation:** if your existing key is **passphrase-protected**, use
> **Option B** rather than Option A. A copied passphrase key can't be unlocked in
> the headless agent, so the only way to make Option A work would be to strip its
> passphrase — leaving an unencrypted copy of your personal key in the volume.
> Option B gives the container its own dedicated, passphrase-less key you can
> revoke independently on GitHub, which is the safer posture for an autonomous
> agent anyway.

Start the setup shell. The two `host-*` mounts at the end are needed **only for
Option A** (to copy your files in) — omit them for Option B:

Mount `fragua-secrets` **`rw`** for setup (it's `ro` at runtime). The config-dir
env vars (`XDG_CONFIG_HOME`, `GH_CONFIG_DIR`, `CLAUDE_CONFIG_DIR`,
`GIT_CONFIG_GLOBAL`) are baked into the image, so they don't need `--env` here.
The two `host-*` mounts are needed **only for Option A** — omit them for Option B:

```bash
docker run --rm -it \
  -v fragua-config:/fragua-config:rw \
  -v fragua-secrets:/fragua-secrets:rw \
  -v ${HOME}/.ssh:/host-ssh:ro \              # Option A only
  -v ${HOME}/.gitconfig:/host-gitconfig:ro \  # Option A only
  local/fragua:latest bash

# ── inside the container ──────────────────────────────────────────────
# 0. Create the secret subdirs (the empty volume hides the image's baked dirs)
mkdir -p /fragua-secrets/gh /fragua-secrets/ssh && chmod 700 /fragua-secrets/ssh
mkdir -p /fragua-config/codex    # ensure CODEX_HOME exists (volume hides image-baked dirs)
mkdir -p /fragua-config/copilot  # same for COPILOT_HOME

# 1. GitHub CLI — device-code flow works headless (opens a code + URL).
#    --insecure-storage forces the token into GH_CONFIG_DIR=/fragua-secrets/gh on
#    the volume; without it gh may save to an in-VM keyring that doesn't persist.
#    (This image ships dbus, so gh otherwise prefers the keyring.)
gh auth login --insecure-storage

# 1b. Let git authenticate over HTTPS using the gh token (writes a credential
#     helper into the persisted /fragua-config/gitconfig). Without this, HTTPS
#     clones/pushes fail with "could not read Username for https://github.com";
#     SSH-protocol git works regardless.
gh auth setup-git

# 2. Git identity + SSH key — do EITHER Option A or Option B.
#    /root/.ssh is a symlink → /fragua-secrets/ssh, so keys land in the volume.

#   ── Option A · reuse host identity + key (copy once) ────────────────
cp /host-gitconfig /fragua-config/gitconfig
cp /host-ssh/id_ed25519 /host-ssh/id_ed25519.pub /root/.ssh/   # or id_rsa / id_ecdsa
chmod 600 /root/.ssh/id_*
ssh -o IdentitiesOnly=yes -i /root/.ssh/id_ed25519 -T git@github.com   # "Hi <you>!"

#   ── Option B · fresh identity + key (must register on GitHub) ───────
git config --global user.name  "Your Name"
git config --global user.email "you@example.com"
ssh-keygen -t ed25519 -f /root/.ssh/id_ed25519 -N "" -C "fragua-docker"
gh auth refresh -h github.com -s admin:public_key      # grant key-management scope
gh ssh-key add /root/.ssh/id_ed25519.pub --title "fragua-docker"   # ← registers it
ssh -o IdentitiesOnly=yes -i /root/.ssh/id_ed25519 -T git@github.com   # "Hi <you>!"

# 3. Claude token — write it into the config volume (the image's entrypoint
#    reads this file on every run, so no env is ever needed)
printf '%s' 'PASTE_THE_setup-token_VALUE' > /fragua-config/claude-oauth-token
chmod 600 /fragua-config/claude-oauth-token
export CLAUDE_CODE_OAUTH_TOKEN="$(cat /fragua-config/claude-oauth-token)"
claude -p "reply with the single word: ok"             # confirms the token works

# 4. Fragua
fragua login                               # paste your AgentToken from fragua.app → Settings
fragua doctor

# 5. recuerd0 (optional) — add your account; XDG_CONFIG_HOME=/fragua-config means
#    the config lands at /fragua-config/recuerd0/config.yaml (persists in the volume)
recuerd0 account add personal --api-url https://YOUR_SERVER --token YOUR_API_TOKEN
recuerd0 workspace list                    # confirms it works

# 6. Codex CLI (optional) — CODEX_HOME=/fragua-config/codex is set automatically,
#    so auth state persists in the fragua-config volume across rebuilds.
#    Option A — API key (simplest; pass at run-time or prefix commands):
#      CODEX_API_KEY=sk-... codex "your prompt"
#    Option B — device-code login (one-time; writes auth.json to $CODEX_HOME):
#      Force file storage first — default "auto" mode may try the in-container keyring
#      (dbus is present) and not write auth.json, losing the token on recreate.
printf '[settings]\ncli_auth_credentials_store = "file"\n' >> "$CODEX_HOME/config.toml"
codex login --device-auth                  # follow the printed URL + code in your browser
ls "$CODEX_HOME/auth.json"                 # confirm auth.json was written

# 6b. GitHub Copilot CLI (optional) — COPILOT_HOME=/fragua-config/copilot is set
#     automatically, so its login AND its session state persist in the
#     fragua-config volume. It needs a Copilot plan on the GitHub account you
#     sign in with; a Copilot Free plan runs only the "Fusion (auto)" engine.
#     The container has no keychain, so the login must be stored as a file:
cat "$COPILOT_HOME/settings.json"          # expect "storeTokenPlaintext": true
#     (missing? printf '{"storeTokenPlaintext": true, "autoUpdate": false}\n' > "$COPILOT_HOME/settings.json")
#     Option A — device-code login (one-time):
copilot login --device-code                # follow the printed URL + code in your browser
#     Option B — a fine-grained personal access token with the "Copilot Requests"
#     permission (classic tokens are rejected), loaded on every start:
#       printf '%s' 'github_pat_...' > /fragua-config/copilot-github-token
#       chmod 600 /fragua-config/copilot-github-token
#     It is exported as COPILOT_GITHUB_TOKEN on purpose — Copilot would also read
#     GH_TOKEN, which belongs to gh.
#     Copilot's own help says it will also use an existing `gh auth login`. That has
#     not been confirmed inside this image, and `fragua doctor` does not count it,
#     so use A or B if you want Copilot runs here.
fragua doctor                              # the copilot line names where the login comes from

# 7. agent-browser — headless browser automation. Nothing to log in or set up:
#    it's installed globally and pointed at the baked-in Google Chrome via
#    AGENT_BROWSER_EXECUTABLE_PATH, so it's ready the moment the container starts.
agent-browser --help                       # confirms it's on PATH

# 8. equipr (optional) — installs skills/commands/MCP servers into the agents.
#    Config, the source-clone cache, and state persist in the fragua-config volume
#    (XDG_CONFIG_HOME=/fragua-config; cache/state are symlinked there), and skills
#    installed for claude land in /fragua-config/claude/skills (~/.claude symlink),
#    so both the cache and the installed skills survive a rebuild.
equipr --version                           # confirms it's on PATH
# e.g.: equipr install <source> --agent claude-code
exit
```

> **⚠️ Option B = new GitHub identity.** Pushes use a brand-new SSH key, so it
> must be on your account (`gh ssh-key add`, or GitHub → Settings → SSH keys),
> and commits are attributed to the name/email you set — not your usual host
> identity. Option A avoids both, since it reuses what's already on your account.

> Everything now lives in volumes: the `fragua`/`git`/`claude` tokens in
> `fragua-config`, and the `gh` token + SSH key together in `fragua-secrets`. The
> image trusts GitHub's host key via baked-in `known_hosts`, so `git@github.com`
> never prompts.

> **Tip — git over HTTPS instead of SSH:** if your repos use `https://github.com`
> remotes, skip the SSH key entirely and run `gh auth setup-git` in step 1 to
> have `gh` act as git's credential helper. Use the SSH key for `git@github.com:`
> remotes.

---

## Phase 4 — Run the agent

### 4a. Mount table

Every mount is an **internal named volume** — there are **no host paths** and no
SSH-agent forwarding. The running agent is fully decoupled from your Mac.

| Source                       | Destination       | Mode             |
| ---------------------------- | ----------------- | ---------------- |
| `fragua-config` (named vol)  | `/fragua-config`  | `rw` (internal)  |
| `fragua-secrets` (named vol) | `/fragua-secrets` | `ro`             |
| `fragua-workdir` (named vol) | `/fragua-workdir` | `rw` (internal)  |
| `fragua-data` (named vol)    | `/fragua-data`    | `rw` (internal)  |

#### Why these mounts — and what's writable

- **`fragua-config` → `rw` (internal)** — the fragua agent writes its status and
  a local DB here, so it must be writable. It also holds the Git identity
  (`gitconfig`), the Claude token file (read by the entrypoint — no env needed),
  and Claude Code's session/project state (`/fragua-config/claude`). Internal
  named volume, so writes never reach your Mac.
- **`fragua-secrets` → `ro`** — the GitHub CLI token and the SSH key, together.
  Read-only at runtime: the agent uses them but can't rewrite or corrupt them.
  (It was `rw` during setup *only* so you could write them.)
- **`fragua-workdir` → `rw` (internal)** — all agent output (`git clone`,
  `bundle install`, DB files, compiled assets) lands here.
- **`fragua-data` → `rw` (internal)** — the `claude` + `fragua` + `recuerd0` + `equipr`
  CLIs (installed on first boot, updatable via `fragua-refresh-cli` — see Lifecycle), plus
  runtime-installed gems + global node modules + their bins, so a `gem install` /
  `bundle install` / `npm install -g` the agent runs survives a rebuild instead
  of being re-fetched each time.

> **Key takeaway:** there are no host mounts at all. Every writable target is an
> **internal named volume**, so writes never reach your Mac. The GitHub token and
> SSH key stay read-only.

### 4b. Start the container

```bash
docker run \
  --detach \
  --name fragua-agent \
  --restart unless-stopped \
  --shm-size=1g \
  --log-opt max-size=10m --log-opt max-file=3 \
  -v fragua-config:/fragua-config:rw \
  -v fragua-secrets:/fragua-secrets:ro \
  -v fragua-workdir:/fragua-workdir:rw \
  -v fragua-data:/fragua-data:rw \
  local/fragua:latest
```

> `--shm-size` stops Chrome crashing on Docker's 64MB default, and `--log-opt` caps
> the log file. `compose.yaml` already sets both.

> The config-dir env vars (`XDG_CONFIG_HOME`, `GH_CONFIG_DIR`,
> `CLAUDE_CONFIG_DIR`, `GIT_CONFIG_GLOBAL`) are baked into the image, and the
> entrypoint loads the Claude token from the volume — so the run line needs only
> the volume mounts. No host shell state required.

Check **fragua.app → Agents** — the machine appears online within seconds.
A workspace's own `.mise.toml` overrides the global Ruby/Node version when the
agent enters that directory.

---

## Lifecycle

```bash
# follow logs / inspect the workdir
docker logs --follow fragua-agent
docker exec -it fragua-agent bash      # inspect workdir, run rails cmds

# rebuild — all volumes survive, no re-setup needed
docker exec fragua-agent fragua prune --yes
docker stop fragua-agent && docker rm fragua-agent
docker build --no-cache -t local/fragua:latest .
# re-run 4b — no re-login, workdir + gem/node cache preserved

# update the CLIs (Claude Code + fragua + recuerd0 + equipr) a running agent uses — no rebuild:
docker exec fragua-agent fragua-refresh-cli           # all (or: claude / codex / copilot / fragua / recuerd0 / equipr)
# (refresh only the image's offline baseline instead: ./build.sh --refresh-cli)

# inspect the workdir without touching the running agent
docker run --rm -v fragua-workdir:/data:ro alpine ls -la /data

# drop the runtime gem/node cache + CLIs (re-bootstrapped on next start, keeps creds)
docker volume rm fragua-data && docker volume create fragua-data

# nuclear — wipes all work + every credential (forces full re-setup, incl. SSH key)
docker rm -f fragua-agent
docker volume rm fragua-workdir fragua-config fragua-secrets fragua-data
```

> No host coupling means **no re-create after a Mac reboot** — the agent doesn't
> depend on the SSH agent socket anymore.

---

## Project runtimes (Node, Ruby versions)

The image ships a baseline of each runtime in `/usr/local/mise`: Ruby 4.1.0 (the
default) plus 4.0.10, 4.0.9 and 4.0.0, and Node 26. At runtime that directory is mise's
read-only **system** dir and mise's **data** dir is the `fragua-data` volume (`/fragua-data/mise`). So:

- A version a project needs but the image lacks (say Node 22) installs **once** into
  the volume and is reused by every later run, and kept across image rebuilds.
- The baseline is never copied: mise finds it in the system dir.
- mise manages gems too: `gem install` and `bundle install` use `/fragua-data/mise/gems/<ruby
  version>`, so projects on different Rubies don't share compiled gems. The first
  install for a new Ruby takes longer, because some gems compile. Volumes from older
  images also have `/fragua-data/gems`, which is no longer used and can be deleted.
- pnpm's store (`/fragua-data/pnpm-store`) and corepack (`/fragua-data/corepack`) are
  on the volume too, so `pnpm install` in a fresh worktree links from the cache.

**Best: pin the version in the project.** Commit a `mise.toml` (or `.tool-versions`)
to the repo:

```toml
[tools]
node = "22"
```

Inside that checkout `node` is then 22, with no setup step. A plain
`.ruby-version`, `.nvmrc` or `.node-version` works too: the image turns on
mise's `idiomatic_version_file_enable_tools` for Ruby and Node, which mise
leaves off by default (without it, a repo that pins Ruby only in
`.ruby-version` silently runs the image's default). The shims install it
on first use (`MISE_YES=1`), and `/fragua-workdir` is trusted
(`MISE_TRUSTED_CONFIG_PATHS`), so there's no trust prompt. Put the rest of the
bootstrap (`corepack enable && pnpm install --frozen-lockfile`, database setup) in
the repo's `bin/setup` and mention it in its `CLAUDE.md`. The agent runs whatever
bootstrap the repo documents.

**A project on another Ruby that pins it nowhere mise reads** (no `mise.toml`,
`.tool-versions` or `.ruby-version`): add `MISE_RUBY_VERSION` as a **workspace
secret** in Fragua (for example `MISE_RUBY_VERSION=3.4.7`). Fragua exports
workspace secrets into the agent's environment, so every `ruby`, `bundle` and
`bin/rails` the agent runs uses that version, and the stop-time test check
inherits it. Committing a `mise.toml` is still better: it also fixes the
version for people working on the repo outside Fragua.

**From the container's shell** (to install ahead of time, or to check what's there):

```bash
docker exec -it fragua-agent bash         # interactive bash loads the runtime env
mise install node@22                       # lands in /fragua-data/mise/installs/node/22.x
mise ls node                               # baseline (system) + volume versions
mise where node@22                         # → /fragua-data/mise/installs/node/22.…
cd /fragua-workdir/<…>/<project> && node -v   # follows the project's mise.toml
```

Use an **interactive** shell (`bash` or `bash -l`). A bare
`docker exec fragua-agent mise install …` skips the shell setup, still sees the
image's `MISE_DATA_DIR=/usr/local/mise`, and installs into the container layer,
which is gone at the next rebuild. Non-interactively, use
`docker exec fragua-agent bash -lc 'mise install node@22'`.

**On a container built before this change** (its daemon still uses
`/usr/local/mise`), you can install onto the volume now and link it in. The link
is lost when the container is recreated (re-run the `ln`), but the install itself
is kept:

```bash
docker exec -it fragua-agent bash
MISE_DATA_DIR=/fragua-data/mise MISE_SYSTEM_DATA_DIR=/usr/local/mise mise install node@22
v=$(ls /fragua-data/mise/installs/node | grep '^22\.' | sort -V | tail -n1)
ln -sfn /fragua-data/mise/installs/node/$v /usr/local/mise/installs/node/$v
mise reshim && mise where node@22
```

The volume holds arch-specific binaries. If it was filled on another architecture,
the entrypoint clears `/fragua-data/mise/installs` along with the CLI copies, and
the pinned versions re-install on first use.

## Backing up your credentials — and moving them to another machine

Everything that would force you through the Phase 3 setup again — the gh token,
the SSH keypair, the Claude/Codex/Copilot/fragua tokens, your Git identity and the
recuerd0 config — lives in the `fragua-config` + `fragua-secrets` volumes.
`fragua-backup` packs exactly those files into **one archive** you can `scp`
anywhere and restore into another machine's volumes. Everything else in the
volumes is disposable: the workdir is re-cloned and gems / node modules / CLIs
re-install themselves.

```bash
./fragua-backup                     # → ./fragua-backups/fragua-backup-<ts>.tgz
./fragua-backup --encrypt           # → ...tgz.gpg, asks for a passphrase
./fragua-backup -o ~/fragua.tgz     # write it where you want
```

Both volumes are mounted **read-only**, so a backup is safe while the agent is
running. Files that don't exist yet (a tool you never logged into) are skipped
with a note rather than failing. What goes in:

| Source                                  | Holds                          |
| --------------------------------------- | ------------------------------ |
| `/fragua-secrets/gh/*`                  | gh CLI token + `hosts.yml`     |
| `/fragua-secrets/ssh/*`                 | SSH keypair used for `git push`|
| `/fragua-config/claude-oauth-token`     | Claude Code token              |
| `/fragua-config/codex/config.toml`      | Codex CLI config               |
| `/fragua-config/codex/auth.json`        | Codex CLI credentials          |
| `/fragua-config/copilot/settings.json`  | Copilot CLI settings           |
| `/fragua-config/copilot/config.json`    | Copilot CLI stored login       |
| `/fragua-config/copilot-github-token`   | Copilot token, if you use one  |
| `/fragua-config/fragua/config.toml`     | fragua CLI config              |
| `/fragua-config/fragua/token`           | fragua agent token             |
| `/fragua-config/gitconfig`              | Git identity + credential helper |
| `/fragua-config/recuerd0/config.yaml`   | recuerd0 config                |

Inside, the archive mirrors the mount points (`fragua-config/…`,
`fragua-secrets/…`) plus a `MANIFEST.txt`, so `tar tzf` tells you what you have
and you can pull a single file out by hand.

### The runner name + process count

`fragua/config.toml` carries two fields that are per-machine: `runner_name` and
`concurrency` (how many processes the agent runs). **Two runners sharing one
name will compete for the same work**, so a clone destined for a second machine
needs its own. The backup pauses to confirm both:

```
fragua config.toml — confirm what this archive should record
(press Enter to keep the current value; the live volume is unchanged)
  runner name [mac-mini]:
  concurrency — how many processes [3]:
```

Only the **archive copy** is edited — the volume is read-only throughout, so
this machine's runner keeps its own identity. For scripts:

```bash
./fragua-backup --encrypt --runner-name linux-box --concurrency 2   # set both
./fragua-backup --yes                                               # keep both
```

Anything other than a positive integer for `concurrency` is rejected. A restore
prints the runner name and process count it's about to write.

### Encryption

`--encrypt` produces a `.tgz.gpg` (gpg symmetric, AES-256) and prompts for a
passphrase twice. Use it for anything that leaves the machine — an unencrypted
archive holds your **SSH private key and every API token in plaintext**.

The script drives gpg with `--pinentry-mode loopback` and an explicit passphrase
fd, so it needs neither `GPG_TTY` nor a pinentry program and behaves the same
over ssh or in a script. Encrypting by hand with a pipe does *not*:

```bash
tar czf - -C dir . | gpg -c > out.gpg
# gpg: problem with the agent: Inappropriate ioctl for device
```

gpg's data is coming from the pipe, so pinentry has to find a terminal on its
own — and with `GPG_TTY` unset it can't. Either `export GPG_TTY=$(tty)` (worth
adding to `~/.zshrc` regardless) or just use `./fragua-backup --encrypt`.

### Restoring / cloning to another machine

The target needs Docker, the fragua image, this script, and the four volumes —
nothing else. No Phase 3 logins, no `claude setup-token`.

```bash
# 1. on this Mac
./fragua-backup --encrypt --runner-name linux-box --concurrency 2
scp fragua-backups/fragua-backup-<ts>.tgz.gpg you@other-host:~/

# 2. on the other machine
docker volume create fragua-config && docker volume create fragua-secrets
docker volume create fragua-workdir && docker volume create fragua-data
./fragua-backup --restore ~/fragua-backup-<ts>.tgz.gpg    # prompts for passphrase
docker compose up -d
```

Restoring over an existing setup works the same — stop the agent first so it
re-reads the credentials:

```bash
docker stop fragua-agent
./fragua-backup --restore ./fragua-backups/<file>   # confirms before overwriting
docker compose up -d --force-recreate
```

Restore re-applies the modes the tools require (`700` on `ssh/`, `600` on the
private key and tokens) and makes everything `root`-owned, which a `tar`
round-trip across machines otherwise loses. It detects encryption from the
file's contents, so a renamed archive still works, and it also accepts a folder
produced by an earlier version of this script. `--yes` skips the confirmation
prompt.

> The same SSH key and gh token now exist on two machines — both push to GitHub
> as you. That's usually the point, but revoke/rotate if a machine is retired.

> If `gh` reports "not authenticated" after a restore onto a much newer image,
> the `hosts.yml` schema changed; re-run `gh auth login --insecure-storage` in a
> `--bash` session. The SSH key, Claude, Codex, Copilot and fragua tokens are plain files
> and always restore cleanly.

---

## Troubleshooting

- **`mise: not found` while building** — the image installs mise into
  `/usr/local/mise/bin` (on `PATH`); if you've modified the Dockerfile, keep
  `MISE_INSTALL_PATH=/usr/local/mise/bin/mise` on the install line.
- **`git` push fails "Permission denied (publickey)"** — the SSH key in
  `fragua-secrets` isn't registered on GitHub. With **Option B** run `gh ssh-key add`
  (Phase 3c); with **Option A** make sure you copied a key already on your
  account. Test with `ssh -i /root/.ssh/id_ed25519 -T git@github.com`.
- **SSH key asks for a passphrase / hangs** — a copied **Option A** key has a
  passphrase, which can't be entered headless. Use a passphrase-less key, or
  switch to **Option B** (a fresh key with `-N ""`).
- **`git@github.com` push fails "Host key verification failed"** — the image
  seeds `known_hosts` at build time; if you stripped that line, re-add the
  `ssh-keyscan github.com` step or pass `-o StrictHostKeyChecking=accept-new`.
- **HTTPS git fails "could not read Username for `https://github.com`"** — no git
  credential helper is wired to the gh token (the agent was set up SSH-only).
  Run `gh auth setup-git` once inside the container; it writes the helper into
  `/fragua-config/gitconfig` (rw) and persists. Verify with
  `printf 'protocol=https\nhost=github.com\n\n' | git credential fill`.
- **`claude` `/login` fails with "Invalid OAuth Request / Unknown scope"** — the
  browser redirect flow can't complete in a headless container. Don't use
  `/login`; run `claude setup-token` on your **Mac** and write the result to
  `/fragua-config/claude-oauth-token` (Phase 3b–3c).
- **`claude -p` says "not logged in" at runtime** — the token file is missing or
  empty. Check `/fragua-config/claude-oauth-token` exists in the `fragua-config`
  volume; the image's entrypoint reads it on every run. (An explicit
  `--env CLAUDE_CODE_OAUTH_TOKEN` overrides the file if you prefer.)
- **`--dangerously-skip-permissions cannot be used with root/sudo privileges`** —
  Claude Code blocks that flag as root unless it detects a recognized sandbox. The
  image runs as root by design and sets `IS_SANDBOX=1` (a `Dockerfile` `ENV`, so it
  reaches the entrypoint, shells, and `docker exec`) to signal the isolated
  container. If you hit this, you're on an older image built before that env var —
  rebuild, or set `IS_SANDBOX=1` in the environment when invoking `claude`.
- **`gh` says "not logged in" at runtime** — the `fragua-secrets` volume isn't
  mounted or is empty. Re-run the Phase 3c `gh auth login --insecure-storage`.
- **`gh` asks you to authenticate on every run / the token never persists** — this
  image ships `dbus`, so plain `gh auth login` saves the token to an in-VM keyring
  that isn't on the volume. Fix: (1) confirm `echo $GH_CONFIG_DIR` prints
  `/fragua-secrets/gh` — an old image prints `/fragua-gh`, which isn't mounted, so
  the token is discarded on exit; rebuild + re-tag `local/fragua:latest` if so.
  (2) Re-run `gh auth login --insecure-storage` and verify with
  `grep -c oauth_token /fragua-secrets/gh/hosts.yml` (expect > 0).
- **`gh`/`git` can't write at runtime ("read-only file system")** — expected:
  `fragua-secrets` is `ro` at runtime by design. To rotate the token or key,
  re-run the Phase 3c setup shell (which mounts it `:rw`).
- **Runtime `gem install` / `npm i -g` vanished after a rebuild** — confirm the
  `fragua-data` volume is mounted (Phase 4). Without it, those installs live in the
  container's writable layer and are discarded on `rm`.
- **Rebuilt with a newer `fragua`/`claude` but the agent still runs the old version**
  — the CLIs run from the `fragua-data` volume, which is first on PATH and persists
  across rebuilds, so the image's newer copy was being shadowed. On boot the
  entrypoint now runs `fragua-refresh-cli --promote`, which copies the image baseline
  into the volume whenever the image ships a **newer** version — so the version bump
  is adopted automatically once a *new container* runs that entrypoint. A plain
  `docker start` reuses the old container (old entrypoint run), so recreate it after
  a rebuild: `docker stop fragua-agent && docker rm fragua-agent`, then re-run Phase
  4b. To update without a rebuild, force a network pull:
  `docker exec fragua-agent fragua-refresh-cli`.
- **Agent doesn't appear online** — confirm `fragua login` succeeded inside the
  container (Phase 3c) and that the `fragua-config` volume is mounted in Phase 4.
- **Native gems fail to load after upgrading from an Ubuntu 24.04 image**
  (`cannot open shared object file`) — gems in the `fragua-data` volume were
  compiled against the old system libraries. Run `gem pristine --all` or
  `bundle pristine` in the affected project, or wipe the volume (see Lifecycle).
- **`wkhtmltopdf: not found`** — Ubuntu 26.04 no longer packages it. Render PDFs
  with Chrome (for example through Playwright's `page.pdf()`).
- **Chrome: `Running as root without --no-sandbox is not supported`** — the agent
  runs as root, so remove any `--sandbox` flag, including from a Playwright MCP
  config. Use `--browser chrome` on its own.
- **Chrome crashes or tabs die on heavy pages** — add `--shm-size=1g` to the run
  line. `compose.yaml` already sets it.
- **`linux/amd64` host can't run an arm64 image** — `./build.sh` publishes
  amd64 + arm64 on every push; re-pull `latest` on the host and recreate the
  container. Symptom to watch for: `docker run` prints only a platform
  `WARNING`, then everything runs slowly under QEMU and Chromium dies with
  `GPU process isn't usable` / `qemu: uncaught target signal 6 (Aborted)`.
  Confirm with `docker image inspect local/fragua:latest --format '{{.Architecture}}'`.

---

## Migrating from the five-volume layout

Older images used five volumes — `fragua-config`, `fragua-gh`, `fragua-ssh`,
`fragua-claude`, `fragua-workdir`. The current image uses four: `fragua-config`
(now also holds Claude state under `claude/`), `fragua-secrets` (gh + ssh, `ro` at
runtime), `fragua-workdir`, and the new `fragua-data`. Migrate in three steps.

### 1. Back up every existing volume to the host

Mount all five old volumes read-only plus the current host directory, and tar each
one out. Tarballs land in `./fragua-backups/` on your Mac.

```bash
docker run --rm -it \
  -v fragua-config:/v/config:ro \
  -v fragua-gh:/v/gh:ro \
  -v fragua-ssh:/v/ssh:ro \
  -v fragua-claude:/v/claude:ro \
  -v fragua-workdir:/v/workdir:ro \
  -v "$PWD":/backup:rw \
  local/fragua:latest bash -c '
    mkdir -p /backup/fragua-backups
    for v in config gh ssh claude workdir; do
      tar czf /backup/fragua-backups/$v.tgz -C /v/$v . ;
    done
    ls -la /backup/fragua-backups'
```

Confirm `config.tgz`, `gh.tgz`, `ssh.tgz`, `claude.tgz` exist and are non-empty
before continuing. (`workdir.tgz` may be large; the agent re-clones, so it's
optional to keep.)

### 2. Build the new image + create the new volumes

```bash
./build.sh --no-push                       # or: docker build -t local/fragua:latest .
docker volume create fragua-config
docker volume create fragua-secrets
docker volume create fragua-workdir
docker volume create fragua-data
```

> If you'd rather start the new `fragua-config` clean, skip the restore below and
> just re-run the Phase 3c setup. The restore only saves you re-doing the logins.

### 3. Restore the backup into the new layout

`gh` and `claude` move into subdirectories; everything else keeps its place.

```bash
docker run --rm -it \
  -v fragua-config:/fragua-config:rw \
  -v fragua-secrets:/fragua-secrets:rw \
  -v "$PWD/fragua-backups":/backup:ro \
  local/fragua:latest bash -c '
    tar xzf /backup/config.tgz -C /fragua-config
    mkdir -p /fragua-config/claude /fragua-secrets/gh /fragua-secrets/ssh
    tar xzf /backup/claude.tgz -C /fragua-config/claude
    tar xzf /backup/gh.tgz     -C /fragua-secrets/gh
    tar xzf /backup/ssh.tgz    -C /fragua-secrets/ssh
    chmod 700 /fragua-secrets/ssh
    chmod 600 /fragua-secrets/ssh/id_* 2>/dev/null || true'
```

Then start the agent normally (Phase 4b). `fragua-data` starts empty — the
`claude` + `fragua` + `recuerd0` + `equipr` CLIs are installed on first boot, and gems / node
modules re-install on first use; all of it persists from then on.

> If `gh` reports "not authenticated" after the restore, the backed-up `hosts.yml`
> was written by an older `gh` schema (and this image prefers a keyring anyway).
> Just re-run the login in a `--bash` session: `gh auth login --insecure-storage`.
> The SSH key restore is schema-agnostic and needs no redo.

Once the agent is online and `git push` works, you can delete the old volumes:

```bash
docker volume rm fragua-gh fragua-ssh fragua-claude
```
