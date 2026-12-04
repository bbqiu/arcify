#!/bin/zsh
# Installs (or updates) Arcify: builds it, installs it to ~/Applications, and opens it.
set -euo pipefail
cd "${0:A:h}"

say() { print -P "%B==>%b $1"; }

if [[ "$(uname -s)" != Darwin ]]; then echo "Arcify only runs on macOS."; exit 1; fi
major=$(sw_vers -productVersion | cut -d. -f1)
if (( major < 14 )); then echo "Arcify needs macOS 14 (Sonoma) or later."; exit 1; fi
if [[ "$(uname -m)" != arm64 ]]; then echo "Arcify is built for Apple silicon Macs."; exit 1; fi

if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swiftc >/dev/null 2>&1; then
  say "Arcify needs Apple's command line tools. Starting their installer…"
  xcode-select --install 2>/dev/null || true
  echo "When that installer finishes, run this same command again."
  exit 1
fi

if [[ -d .git ]] && git remote get-url origin >/dev/null 2>&1; then
  say "Getting the latest version…"
  git pull --ff-only --quiet || echo "   (Couldn't update; installing the version you have.)"
fi

say "Building Arcify (about a minute)…"
./build.sh --install >/tmp/arcify-build.log 2>&1 || { echo "Build failed. Details: /tmp/arcify-build.log"; tail -20 /tmp/arcify-build.log; exit 1; }

say "Arcify is installed and running. Look for the ▤ icon in your menu bar."
cat <<'EOF'

Next steps:
  1. The Settings window opens on first launch. Pick the features and shortcuts you want.
  2. In Chrome, press Control-Tab. When macOS asks whether Arcify can control Google Chrome, click Allow.
  3. For link routing, click "Make Default…" under Settings → General.
EOF
