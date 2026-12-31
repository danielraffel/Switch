#!/bin/bash
set -eu
root="$(cd "$(dirname "$0")" && pwd)"
sandbox=$(mktemp -d)
cleanup() {
  case "$sandbox" in
    */tmp.*) /usr/bin/find "$sandbox" -depth -delete ;;
  esac
}
trap cleanup EXIT
export HOME="$sandbox"
export PATH="$HOME/bin:$PATH"
mkdir "$HOME/bin" "$HOME/.switch_shortcuts"
touch "$HOME/.switch_shortcuts/demo"
ln -s "$HOME/.switch_shortcuts/demo" "$HOME/.switch_shortcuts/current"
cat > "$HOME/bin/ssh" <<'EOF'
#!/bin/bash
printf '<%s>\n' "$@" > "$HOME/called"
exit "${SSH_TEST_RC:-0}"
EOF
chmod 700 "$HOME/bin/ssh"
s() { bash "$root/switch.sh" "$@"; }
fail() { echo "FAIL $*" >&2; exit 1; }
f="$HOME/.switch_ssh_config"
printf 'demo:ssh -i ~/.ssh/old user@host\nother:ssh backup\n' > "$f"
cp "$f" "$HOME/original"
s ssh set-alias demo example-host >/dev/null
grep -qx 'demo:ssh example-host' "$f" || fail alias
grep -qx 'other:ssh backup' "$f" || fail unrelated
cmp "$HOME/original" "$f".bak.* || fail backup
s ssh set-alias demo example-host >/dev/null
test "$(ls "$f".bak.* | wc -l)" -eq 1 || fail idempotence
s ssh demo -- printf hello
test "$(cat "$HOME/called")" = "$(printf '<example-host>\n<printf>\n<hello>')" || fail forwarding
s ssh
grep -qx '<example-host>' "$HOME/called" || fail current
# Accept a relative current link after restoring the shortcuts on another Mac.
ln -sfn demo "$HOME/.switch_shortcuts/current"
s ssh -- true
grep -qx '<example-host>' "$HOME/called" || fail "relative shortcut"
if s ssh demo -- -V; then fail "remote must start with a command"; fi
python3 -I -c 'import os, sys; sys.exit((os.stat(sys.argv[1]).st_mode & 0o777) != 0o600)' "$f" || fail permissions
s ssh demo -- 'echo literal; touch "$HOME/local"'
test ! -e "$HOME/local" || fail 'local shell interpretation'
if SSH_TEST_RC=37 s ssh demo -- true; then fail exit; else test "$?" = 37 || fail exit; fi
if s ssh set-alias demo '-bad'; then fail 'option'; fi
if s ssh set-alias missing example-host; then fail 'unknown shortcut'; fi
if s ssh '.*'; then fail regex; fi
if s ssh demo true; then fail 'missing delimiter'; fi
cp "$HOME/original" "$f"
s ssh demo -- true
test "$(cat "$HOME/called")" = "$(printf '<-i>\n<%s/.ssh/old>\n<user@host>\n<true>' "$HOME")" || fail legacy
printf 'demo:ssh other\n' >> "$f"
if s ssh demo; then fail duplicate; fi
if s ssh set-alias demo host; then fail duplicate-write; fi
test ! -e "$HOME/.zshrc" && test ! -e "$HOME/.bashrc" || fail 'profile changed'
mv "$f" "$HOME/previous"
ln -s "$HOME/previous" "$f"
if s ssh set-alias demo other; then fail symlink; fi
unlink "$f"
s ssh set-alias demo restored
grep -qx 'demo:ssh restored' "$f" || fail missing
test ! -e "$HOME/.switch_config" || fail "SSH changed account config"
echo "Switch SSH checks passed"
