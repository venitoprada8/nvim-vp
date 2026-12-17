#!/usr/bin/env bash
# Validates a Debian server for this Neovim config.
# Windows config path : C:\Users\venpra\AppData\Local\nvim
# Linux config path   : ${XDG_CONFIG_HOME:-$HOME/.config}/nvim
# Usage: bash scripts/validate-debian.sh
# Exit code: 0 = no FAIL, 1 = at least one FAIL.

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/nvim"
MIN_NVIM="0.11.2"
JDK_SERVER=25
FAILS=0
WARNS=0

ok()   { printf '[ OK ] %s\n' "$1"; }
warn() { printf '[WARN] %s\n' "$1"; WARNS=$((WARNS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAILS=$((FAILS + 1)); }

# returns 0 when $1 >= $2 (dotted versions)
version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]; }

echo "== OS =="
if [ -r /etc/os-release ] && grep -qi '^ID=debian' /etc/os-release; then
  ok "Debian detected"
else
  warn "Not Debian (script targets Debian)"
fi

echo "== Neovim =="
if command -v nvim >/dev/null 2>&1; then
  NVIM_V="$(nvim --version | head -n1 | sed -E 's/^NVIM v?([0-9.]+).*/\1/')"
  if version_ge "$NVIM_V" "$MIN_NVIM"; then
    ok "nvim $NVIM_V (>= $MIN_NVIM)"
  else
    fail "nvim $NVIM_V is older than $MIN_NVIM (install the official tarball, not apt)"
  fi
else
  fail "nvim not found in PATH"
fi

echo "== Config files =="
if [ -d "$CONFIG_DIR" ]; then
  ok "config dir: $CONFIG_DIR"
else
  fail "config dir missing: $CONFIG_DIR"
fi
for f in init.lua lazy-lock.json lazyvim.json lua/config/lazy.lua \
  lua/plugins/java.lua lua/plugins/dbee.lua lua/plugins/mason.lua; do
  if [ -f "$CONFIG_DIR/$f" ]; then ok "$f"; else fail "missing $f"; fi
done

echo "== Required tools =="
for t in git curl unzip tar gcc make rg fd fzf jq go node npm python3; do
  if command -v "$t" >/dev/null 2>&1; then
    ok "$t"
  elif [ "$t" = "fd" ] && command -v fdfind >/dev/null 2>&1; then
    warn "fd missing, only fdfind found (sudo ln -sf \"\$(which fdfind)\" /usr/local/bin/fd)"
  else
    fail "$t not found"
  fi
done

echo "== Java (jdtls) =="
SDK_JAVA="$HOME/.sdkman/candidates/java"
if [ -d "$SDK_JAVA" ]; then
  FOUND=0
  for d in "$SDK_JAVA"/*/; do
    n="$(basename "$d")"
    [ "$n" = "current" ] && continue
    case "$n" in
      "$JDK_SERVER"*) FOUND=1 ;;
    esac
  done
  if [ "$FOUND" -eq 1 ]; then
    ok "JDK $JDK_SERVER in SDKMAN"
  else
    fail "JDK $JDK_SERVER missing (sdk install java 25-tem)"
  fi
  ls "$SDK_JAVA" | grep -v '^current$' | sed 's/^/       jdk: /'
else
  fail "SDKMAN java dir missing: $SDK_JAVA"
fi

echo "== dbee =="
CONN="$HOME/.config/dbee/connections.json"
if [ -f "$CONN" ]; then
  ok "connections file present"
  if command -v jq >/dev/null 2>&1 && ! jq empty "$CONN" >/dev/null 2>&1; then
    fail "connections.json is not valid JSON"
  fi
  if grep -Eqi '"password"[[:space:]]*:[[:space:]]*"[^{]' "$CONN"; then
    warn "connections.json may hold a literal password (use env/exec templates)"
  fi
else
  warn "no $CONN (copy it with scp; dbee will have no connections)"
fi

echo "== Plugins (headless) =="
if command -v nvim >/dev/null 2>&1 && [ -d "$CONFIG_DIR" ]; then
  LAZY_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/nvim/lazy"
  if [ -d "$LAZY_DIR/lazy.nvim" ]; then
    ok "lazy.nvim installed"
  else
    warn "plugins not installed yet: nvim --headless \"+Lazy! restore\" +qa"
  fi
  if timeout 120 nvim --headless "+lua print('startup ok')" +qa 2>&1 | grep -q 'startup ok'; then
    ok "nvim starts headless without errors"
  else
    fail "nvim headless startup failed (run: nvim --headless +qa and read the error)"
  fi
fi

echo "== Clipboard =="
if [ -n "$DISPLAY" ] && command -v xclip >/dev/null 2>&1; then
  ok "xclip + DISPLAY"
else
  warn "no X clipboard; rely on OSC52 over SSH (nvim >= 0.10)"
fi

echo
echo "Result: $FAILS fail, $WARNS warn"
[ "$FAILS" -eq 0 ]
