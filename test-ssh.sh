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
printf 'demo:person@example.invalid:example:Example\n' > "$HOME/.switch_config"
s info | grep -q '^\* demo' || fail 'missing relative current marker'
for flag in help --help -h; do
    s "$flag" > "$HOME/help"
    grep -q 'switch NAME ssh' "$HOME/help" && grep -q 'switch ssh NAME' "$HOME/help" &&
        grep -q 'switch auth --manual' "$HOME/help" || fail help
done
cat > "$HOME/.switch_shortcuts/demo" <<'EOF'
#!/bin/bash
echo selected > "$HOME/selected"
EOF
chmod 700 "$HOME/.switch_shortcuts/demo"
PATH="$PATH:$HOME/.switch_shortcuts" s demo ssh
test -f "$HOME/selected" || fail 'profile-first form did not activate'
grep -qx '<restored>' "$HOME/called" || fail 'profile-first form changed SSH alias'
mv "$HOME/selected" "$HOME/previous-selection"
s ssh demo
test ! -e "$HOME/selected" || fail 'direct connection activated a profile'
grep -qx '<restored>' "$HOME/called" || fail 'direct form changed SSH alias'
printf '#!/bin/bash\nfalse\necho wrong\n' > "$HOME/.switch_shortcuts/broken"
chmod 700 "$HOME/.switch_shortcuts/broken"
printf 'broken:ssh unexpected\n' >> "$f"
if PATH="$PATH:$HOME/.switch_shortcuts" s broken ssh; then fail "failed selection continued"; fi
test "$(readlink "$HOME/.switch_shortcuts/current")" = "$HOME/.switch_shortcuts/demo" || fail "current changed"
grep -qx '<restored>' "$HOME/called" || fail "connected after a failed selection"
sed -i '' '/^broken:/d' "$f"
unlink "$HOME/.switch_shortcuts/broken"
cp "$root/switch.sh" "$HOME/bin/switch"
chmod 700 "$HOME/bin/switch"
if "$HOME/bin/switch" fleet --help 2>/dev/null; then fail 'missing companion accepted'; fi
printf '#!/bin/bash\nprintf "%%s\\n" "$@"\n' > "$HOME/bin/switch-fleet"
chmod 700 "$HOME/bin/switch-fleet"
test "$("$HOME/bin/switch" fleet plan --all)" = "$(printf 'plan\n--all')" || fail 'fleet arguments'
ln -sfn "$HOME/.switch_shortcuts/demo" "$HOME/.switch_shortcuts/current"
s export "$HOME/demo" >/dev/null
test "$(stat -f '%Lp' "$HOME/demo.tar.gz")" = 600 || fail "archive permissions"
cp "$f" "$HOME/exported"
printf 'demo:ssh previous\n' > "$f"
cp "$f" "$HOME/before"
python3 -I - "$HOME" <<'PY'
import io, sys, tarfile
from pathlib import Path
home = Path(sys.argv[1])
for test in ("path", "symlink", "missing", "duplicate", "other", "bad_link", "missing_script", "bad_meta"):
    with tarfile.open(home / (test + ".tar.gz"), "w:gz") as tar:
        def add(name, target=None, data=b""):
            item = tarfile.TarInfo(name)
            if target:
                item.type = tarfile.SYMTYPE
                item.linkname = target
            item.size = len(data)
            tar.addfile(item, io.BytesIO(data))
        add(".switch_config", data=b"missing:account:project:demo\n" if test == "missing_script" else b"")
        if test != "missing":
            add(".switch_ssh_config")
        if test == "path":
            add(".switch_shortcuts/../other")
        if test == "symlink":
            add(".switch_shortcuts/demo", "/etc/hosts")
        if test == "duplicate":
            add(".switch_config")
        if test == "other":
            add(".ssh/config")
        if test == "bad_link":
            add(".switch_shortcuts/current", "absent")
        if test == "bad_meta":
            add("._.switch_config", data=b"not metadata")
with tarfile.open(home / "demo.tar.gz", "r:gz") as original, \
        tarfile.open(home / "legacy.tar.gz", "w:gz") as legacy:
    for member in original:
        path = Path(member.name)
        extra = tarfile.TarInfo(str(path.with_name("._" + path.name)))
        data = b"\x00\x05\x16\x07" + bytes(80)
        extra.size = len(data)
        legacy.addfile(extra, io.BytesIO(data))
        legacy.addfile(member, original.extractfile(member) if member.isreg() else None)
PY
for test in path symlink missing duplicate other bad_link missing_script bad_meta; do
    if s import "$HOME/$test.tar.gz" >/dev/null 2>&1; then fail "import accepted $test"; fi
    cmp "$HOME/before" "$f" || fail "failed import changed shortcuts"
    test -L "$HOME/.switch_shortcuts/current" || fail "failed import lost current"
done
test ! -e "$HOME/.ssh/config" || fail "import wrote unrelated files"
s import "$HOME/demo.tar.gz" >/dev/null
test "$(readlink "$HOME/.switch_shortcuts/current")" = demo || fail "restored nonportable link"
cmp "$HOME/exported" "$f" || fail "restore"
cmp "$HOME/before" "$HOME"/.switch_backup_*/.switch_ssh_config || fail "previous config not saved"
s import "$HOME/legacy.tar.gz" >/dev/null
test ! -e "$HOME/.switch_shortcuts/._demo" && test ! -e "$HOME/._.switch_config" || fail "metadata extracted"
s info | grep -q '^\* demo' || fail 'restored current marker'
s ssh -- true
grep -qx '<restored>' "$HOME/called" || fail 'restored routing'
test ! -e "$HOME/.zshrc" && test ! -e "$HOME/.bashrc" || fail 'shell profile changed'
echo "Switch SSH checks passed"
