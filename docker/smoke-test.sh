#!/usr/bin/env bash
#
# Smoke-test a built image: toolchains, CLIs, native gem load, TypeScript and a
# real browser. build.sh runs this before anything reaches `latest`.
#
# Usage: ./smoke-test.sh [image]     (default local/fragua:latest)

set -euo pipefail

IMAGE="${1:-local/fragua:latest}"
ENGINE="${ENGINE:-docker}"

echo "==> Smoke-testing ${IMAGE}"
"$ENGINE" run --rm -i "$IMAGE" bash -s <<'SMOKE'
set -u
fail=0
check() { # name command...
  local name="$1"; shift
  if out="$("$@" 2>&1)"; then
    printf '  ok    %-16s %s\n' "$name" "$(printf '%s' "$out" | head -n1 | cut -c1-60)"
  else
    printf '  FAIL  %-16s %s\n' "$name" "$(printf '%s' "$out" | tail -n1 | cut -c1-100)"; fail=1
  fi
}

check ruby          sh -c 'ruby -v | grep "^ruby 4\.1\.0"'
check rails         rails -v
check node          node -v
check rust          sh -c 'cargo --version && test -e "$(ls /usr/lib/llvm-*/lib/libclang.so* | head -1)"'
check rust-login    bash -lc 'cargo --version'
check mise-volume   sh -c '[ "$MISE_DATA_DIR" = /fragua-data/mise ] && [ "$MISE_SYSTEM_DATA_DIR" = /usr/local/mise ] && echo "$MISE_DATA_DIR"'
check mise-baseline sh -c 'mise where node | grep -q "^/usr/local/mise/installs/node/" && mise where node'
check tsc           tsc -v
check pnpm          pnpm -v
check yarn          yarn -v
check fragua        fragua --version
check recuerd0      recuerd0 version
check equipr        equipr --version
check claude        claude --version
check codex         codex --version
check copilot       copilot --version
check gh            gh --version
check gh-signoff    test -d /root/.local/share/gh/extensions/gh-signoff
check chrome        google-chrome-stable --version
check vips          vips --version
check magick        magick -version
check ffmpeg        ffmpeg -version
check pdftotext     pdftotext -v
check zbarimg       zbarimg --version
check lsof          sh -c 'command -v lsof'
check ruby-pinned   sh -c 'd=$(mktemp -d) && echo 4.0.9 > "$d/.ruby-version" && cd "$d" && mise current ruby | grep -qx 4.0.9 && echo "honors .ruby-version"'
check gems-per-ruby sh -c 'd=$(mktemp -d) && echo 4.0.10 > "$d/.ruby-version" && a=$(ruby -e "print Gem.dir") && cd "$d" && b=$(ruby -e "print Gem.dir") && [ "$a $b" = "/fragua-data/mise/gems/4.1.0 /fragua-data/mise/gems/4.0.10" ] && echo "$a"'
check gem-command   sh -c 'gem install rake -v 13.2.1 --no-document >/dev/null && command -v rake | grep -qx /fragua-data/mise/gems/bin/rake && rake --version'
check reaper        test "$(cat /proc/1/comm)" = tini

mkdir -p /tmp/smoke && cd /tmp/smoke
check ruby-stdlib   ruby -ropenssl -rzlib -rpsych -rreadline -e 'puts OpenSSL::OPENSSL_LIBRARY_VERSION'
printf 'const m: string = "ts ok"; console.log(m);\n' > a.ts
check tsx           tsx a.ts
check node-ts       node a.ts

check agent-browser agent-browser open 'data:text/html,<h1>ok</h1>'
check screenshot    agent-browser screenshot /tmp/smoke/s.png
agent-browser close >/dev/null 2>&1 || true

cat > pw.cjs <<JS
const { chromium } = require("$(NPM_CONFIG_PREFIX= npm root -g)/playwright");
(async () => {
  const b = await chromium.launch({ channel: "chrome" });
  console.log("chrome", b.version());
  await b.close();
})().catch((e) => { console.error(e.message); process.exit(1); });
JS
check playwright    node pw.cjs

exit "$fail"
SMOKE
echo "==> Smoke test passed"
