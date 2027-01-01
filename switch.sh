#!/bin/bash

# Directory for the shortcuts
SHORTCUT_DIR="$HOME/.switch_shortcuts"

# Path to store the configuration details
CONFIG_FILE="$HOME/.switch_config"

# Path to store SSH commands
SSH_CONFIG_FILE="$HOME/.switch_ssh_config"

# Function to add the shortcut directory to PATH if not already present
add_to_path() {
    if [[ ! -d "$SHORTCUT_DIR" ]]; then
        mkdir -p "$SHORTCUT_DIR"
    fi

    if ! echo "$PATH" | grep -q "$SHORTCUT_DIR"; then
        export PATH="$PATH:$SHORTCUT_DIR"
        # Add this to .bashrc or .zshrc for persistence
        echo "export PATH=\"\$PATH:$SHORTCUT_DIR\"" >> "$HOME/.bashrc"
        echo "export PATH=\"\$PATH:$SHORTCUT_DIR\"" >> "$HOME/.zshrc"
    fi
}

# Reading, connecting and checking an archive must not initialize an account
# or append to the user's shell profiles.
case "${1:-}" in
    ssh|auth|fleet|info|help|-h|--help|import|export) ;;
    *)
        (umask 077; mkdir -p "$SHORTCUT_DIR" && touch "$CONFIG_FILE" "$SSH_CONFIG_FILE") || exit 1
        add_to_path ;;
esac

display_help() {
    cat <<'HELP'
Switch · Google Cloud profiles and SSH

  switch info                     List profiles and show the active one
  switch NAME                     Select the Google account and project
  switch NAME ssh                 Select that profile first, then connect
  switch ssh NAME [-- COMMAND]    Connect without changing Google profiles
  switch ssh                      Connect using the current shortcut
  switch ssh cmd [NAME]           Show the stored SSH command

  switch auth                     Check all logins and pause before each sign-in
  switch auth NAME [NAME ...]     Check just these profiles
  switch auth --check             Check only, without opening a browser
  switch auth --safari [NAME]     Pick a Safari window by profile before sign-in
  switch auth --safari-window NAME  Open a local profile window without signing in
  switch auth --manual NAME       Open the link yourself in the right Safari profile
  switch auth --force NAME        Request a fresh sign-in for a named profile
  switch fleet --help             Manage SSH keys with the optional switch-fleet tool

  switch ssh set-alias NAME HOST  Use an alias from ~/.ssh/config
  switch add SSH_COMMAND          Add SSH to the active profile
  switch remove                   Remove SSH from the active profile
  switch create NAME              Save a Google profile
  switch update NAME              Edit a saved profile
  switch export PATH              Back up profile and shortcut files
  switch import ARCHIVE           Restore a trusted Switch backup

Example for a shortcut paired with the SSH alias switch-work
  switch work ssh       Select work and connect
  switch ssh work       Connect directly
  ssh switch-work       Use the same Host entry and key directly in OpenSSH

Only the first form changes the active Google profile.
HELP
}

# Pass the program via -c so gcloud and the ready prompt keep the terminal.
auth_profiles() {
    local program
    IFS= read -r -d '' program <<'PY' || :
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys

parser = argparse.ArgumentParser(prog="switch auth", description="Check saved Google logins and repair one at a time.")
parser.add_argument("profiles", nargs="*", metavar="NAME", help="defaults to all saved profiles")
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--check", action="store_true", help="report only, never open a browser")
mode.add_argument("--force", action="store_true", help="fresh sign-in for named profiles, even if valid")
mode.add_argument("--safari-window", action="store_true", help="open a local Safari profile for one name without Google sign-in")
parser.add_argument("--safari", action="store_true", help="pick a matching Safari profile window before login (macOS)")
parser.add_argument("--manual", action="store_true", help="open the Google link in your chosen browser profile yourself")
args = parser.parse_args()
if args.force and not args.profiles:
    parser.error("name the profile(s) to refresh with --force")
if args.manual and args.check:
    parser.error("--manual applies only to sign-in")
remote = bool(os.environ.get("SSH_CONNECTION") or os.environ.get("SSH_TTY"))
if args.safari_window:
    if len(args.profiles) != 1 or args.manual or args.safari:
        parser.error("use --safari-window on its own with one saved profile")
    if not sys.stdin.isatty() or not sys.stdout.isatty():
        parser.error("choose a window in an interactive terminal")
if remote and (args.safari_window or (args.safari and not args.check)):
    parser.error("choose the Safari profile on your local Mac, then use --manual over SSH")
cli = shutil.which("gcloud")
if not args.safari_window and not cli:
    parser.error("install the Google Cloud CLI and put gcloud on PATH")
if not args.safari_window and any(os.environ.get("CLOUDSDK_AUTH_" + key) for key in (
        "ACCESS_TOKEN", "ACCESS_TOKEN_FILE", "CREDENTIAL_FILE_OVERRIDE", "IMPERSONATE_SERVICE_ACCOUNT")):
    parser.error("run without Google credential overrides to check individual accounts")

profiles = {}
try:
    fd = os.open(Path.home() / ".switch_config", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, encoding="utf-8") as stream:
        st = os.fstat(fd)
        if (not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o022
                or st.st_nlink != 1 or st.st_size > 1048576):
            parser.error("unsafe account file")
        for i, line in enumerate(stream, 1):
            if not line.strip():
                continue
            name, email, project, _ = line.rstrip("\n").split(":", 3)
            if (not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", name) or name in profiles
                    or not re.fullmatch(r"[a-zA-Z0-9_+%][a-zA-Z0-9._+%-]*@[a-zA-Z0-9.-]+", email)
                    or not project):
                parser.error(f"invalid or duplicate profile on line {i}")
            profiles[name] = email
except (OSError, ValueError):
    parser.error("cannot read saved profiles. Check ~/.switch_config")
if not profiles:
    parser.error("create a profile first with switch create NAME")
accounts = {}
for name in dict.fromkeys(args.profiles or profiles):
    if name not in profiles:
        parser.error("unknown profile. Use switch info to list profiles")
    email = profiles[name]
    accounts.setdefault(email.casefold(), (email, []))[1].append(name)

env = dict(os.environ, CLOUDSDK_CORE_DISABLE_FILE_LOGGING="true", CLOUDSDK_CORE_LOG_HTTP="false",
           CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK="true")
def stored():
    try:
        result = subprocess.run([cli, "auth", "list", "--format=value(account)", "--quiet"],
                                env=env, capture_output=True, stdin=subprocess.DEVNULL, timeout=75, check=True)
        return set(result.stdout.decode().casefold().splitlines())
    except (OSError, subprocess.SubprocessError, UnicodeError):
        return None

def state(email, available):
    if available is None:
        return "unverified"
    if email.casefold() not in available:
        return "signed out"
    # A locally listed account may have an expired or revoked refresh grant.
    # Discard token output at the OS boundary. Never copy it into Switch.
    try:
        probe = subprocess.run([cli, "auth", "print-access-token", "--account=" + email, "--quiet"],
                               env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                               stderr=subprocess.PIPE, timeout=75)
    except (OSError, subprocess.SubprocessError):
        return "unverified"
    if probe.returncode == 0:
        return "ready"
    if any(hint in probe.stderr.lower() for hint in (
            b"invalid_grant", b"invalid_rapt", b"reauthentication", b"reauth required",
            b"credentials have been revoked", b"expired or revoked", b"no credentials available")):
        return "stale"
    return "unverified"

# Select from Safari's own menu. Never read browsing data or send a login URL
# to a script. A thin native helper verifies that the selection made a NEW
# profile window. The Google CLI remains responsible for the entire login.
SAFARI_HELPER = r"""
import AppKit
import ApplicationServices

func attribute<T>(_ item: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(item, name as CFString, &value) == .success else { return nil }
    return value as? T
}
func children(_ item: AXUIElement) -> [AXUIElement] { attribute(item, kAXChildrenAttribute) ?? [] }
func title(_ item: AXUIElement) -> String { attribute(item, kAXTitleAttribute) ?? "" }
func unique(_ items: [AXUIElement]) -> AXUIElement {
    guard items.count == 1 else { exit(13) }
    return items[0]
}
func desktopAvailable() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return session[kCGSessionOnConsoleKey as String] as? Bool == true
        && session["CGSSessionScreenIsLocked"] as? Bool != true
}
guard desktopAvailable() else { exit(15) }
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari")
guard apps.count == 1, let safari = apps.first else { exit(11) }
guard AXIsProcessTrusted() else { exit(12) }
let app = AXUIElementCreateApplication(safari.processIdentifier)
AXUIElementSetMessagingTimeout(app, 2)
guard let menu: AXUIElement = attribute(app, kAXMenuBarAttribute) else { exit(13) }
let file = unique(children(menu).filter { title($0) == "File" })
let submenu = unique(children(file).flatMap(children).filter { title($0) == "New Window" })
var options: [String: AXUIElement] = [:]
for item in children(submenu).flatMap(children) {
    let label = title(item)
    guard label.hasPrefix("New "), label.hasSuffix(" Window"), label.count > 11 else { continue }
    let name = String(label.dropFirst(4).dropLast(7))
    guard options[name] == nil, !name.isEmpty else { exit(13) }
    options[name] = item
}
guard !options.isEmpty else { exit(13) }
if let selected = ProcessInfo.processInfo.environment["SWITCH_CHOSEN_WINDOW"] {
    guard let item = options[selected], attribute(item, kAXEnabledAttribute) == true,
          let before: [AXUIElement] = attribute(app, kAXWindowsAttribute) else { exit(13) }
    guard desktopAvailable(), before.allSatisfy({ attribute($0, kAXRoleAttribute) == "AXWindow" })
        else { exit(15) }
    guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { exit(14) }
    for _ in 0..<50 {
        Thread.sleep(forTimeInterval: 0.1)
        guard desktopAvailable() else { exit(15) }
        if let focused: AXUIElement = attribute(app, kAXFocusedWindowAttribute),
           let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute),
           windows.count == before.count + 1,
           !before.contains(where: { CFEqual($0, focused) }),
           windows.contains(where: { CFEqual($0, focused) }),
           (title(focused).hasPrefix(selected + " — ") || title(focused).hasSuffix(" — " + selected)) {
            print("opened")
            exit(0)
        }
    }
    exit(14)
}
let data = try JSONSerialization.data(withJSONObject: options.keys.sorted())
FileHandle.standardOutput.write(data)
"""

def safari_menu(selected=None):
    if sys.platform != "darwin":
        raise ValueError("Safari window selection requires macOS.")
    env = {"HOME": str(Path.home()), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"}
    if selected is not None:
        env["SWITCH_CHOSEN_WINDOW"] = selected
    try:
        subprocess.run(["/usr/bin/xcode-select", "-p"], env=env, timeout=4, check=True,
                       stdin=subprocess.DEVNULL, capture_output=True)
        result = subprocess.run(["/usr/bin/swift", "-"], input=SAFARI_HELPER.encode(),
                                capture_output=True, env=env, timeout=25)
    except (OSError, subprocess.SubprocessError):
        raise ValueError("Safari selection requires working Apple Command Line Tools.")
    if result.returncode:
        reason = {11: "Open Safari first.", 12: "This terminal lacks Accessibility access.",
                  13: "Could not read a unique Safari File → New Window menu in English.",
                  14: "Could not confirm the new Safari profile window. Check Safari.",
                  15: "Safari needs an unlocked local desktop."}
        raise ValueError(reason.get(result.returncode, "Safari window selection is unavailable."))
    if selected is not None:
        if result.stdout.strip() != b"opened":
            raise ValueError("Could not verify the selected Safari window.")
        return
    try:
        names = json.loads(result.stdout)
    except ValueError:
        names = None
    if (not isinstance(names, list) or not 0 < len(names) <= 256 or
            any(not isinstance(n, str) or not n.isprintable() or n != n.strip() or
                not 0 < len(n) <= 200 for n in names) or len(set(names)) != len(names)):
        raise ValueError("Cannot safely display the Safari profile names.")
    return names

def suggest(options, email, labels):
    # Match whole names or delimited fields. Never select by substring.
    fields = {name: {part.strip().casefold() for part in re.split(r"[|,()\[\]<>]|\s+[—–-]\s+|\s+", name)}
              for name in options}
    for hints in ({email.casefold()}, {email.split("@")[0].casefold()},
                  {label.casefold() for label in labels}):
        matches = [name for name in options if fields[name] & hints]
        if matches:
            return matches[0] if len(matches) == 1 else None
    return None

def pick_window(email, labels):
    try:
        options = safari_menu()
        suggested = suggest(options, email, labels)
        show = not suggested
        while True:
            if show:
                for i, name in enumerate(options, 1):
                    print(f"  {i:>2}  {name}")
                show = False
            if suggested:
                print(f"Suggested Safari profile  {suggested}")
            choice = input(("Return to open suggestion · " if suggested else "") +
                           "number or l list · m choose manually · s skip · q stop  ").strip().lower()
            if choice in ("m", "s", "q"):
                return choice
            if choice == "l":
                show = True
                continue
            if suggested and choice in ("", "y", "yes"):
                selected = suggested
            elif choice.isascii() and choice.isdigit() and len(choice) <= 3 and 1 <= int(choice) <= len(options):
                selected = options[int(choice) - 1]
            else:
                print("Select a listed profile or press m to switch windows yourself.")
                continue
            safari_menu(selected)
            print(f"✓ Opened Safari profile  {selected}")
            return "opened"
    except ValueError as error:
        print(f"{error} Switch profiles yourself or use switch auth --manual.")
        return "m"

def main():
    if args.safari_window:
        email, names = next(iter(accounts.values()))
        print(f"Local Safari window    {names[0]}  ·  {email}", flush=True)
        if pick_window(email, names) == "opened":
            return 0
        print("No window selected. Google sign-in has not started.")
        return 1
    print("Google sign-in    Your active account and project will stay selected.", flush=True)
    available = stored()
    hints = None
    if args.safari and args.check:
        try:
            hints = safari_menu()
        except ValueError as error:
            print(error)
    pending = []
    ready = 0
    for email, names in accounts.values():
        label = ", ".join(names)
        outcome = state(email, available)
        print(f"  {outcome:12}  {label}  ·  {email}", flush=True)
        if hints:
            print("    Safari suggestion  " + (suggest(hints, email, names) or "choose from the list at sign-in"))
        if outcome == "ready" and not args.force:
            ready += 1
        elif outcome != "unverified" or args.force:
            pending.append((names, email))
        else:
            print("  Could not verify this account. Check gcloud and your network before retrying.")
    if pending and not args.check and not (sys.stdin.isatty() and sys.stdout.isatty()):
        print("Run switch auth in an interactive terminal to sign in.")
    elif not args.check:
        for index, (names, email) in enumerate(pending, 1):
            label = ", ".join(names)
            print(f"\n[{index}/{len(pending)}]  {label}  ·  {email}")
            if args.safari:
                choice = pick_window(email, names)
                if choice == "s":
                    continue
                if choice == "q":
                    break
            print("Check your local Safari profile for this email, then return to Terminal." if remote else
                  "Check the Safari profile for this email, then return to Terminal.")
            if args.manual:
                print("Paste the link from gcloud into your chosen window and complete the flow here.")
            else:
                print("Google will open in your default browser. Use --manual if links open elsewhere.")
            while True:
                choices = "s skip · q stop" if remote else "p Safari profiles · s skip · q stop"
                answer = input(f"Press Return or y when ready   [{choices}]  ").strip().lower()
                if answer == "p" and remote:
                    print("Choose your local Safari window on the computer in front of you.")
                    continue
                if answer == "p":
                    answer = pick_window(email, names)
                if answer in ("", "y", "yes", "s", "skip", "q", "quit"):
                    break
            if answer in ("q", "quit"):
                break
            if answer in ("s", "skip"):
                continue
            login = [cli, "auth", "login", email, "--no-activate", "--force"]
            if args.manual:
                login.append("--no-launch-browser")
            if subprocess.call(login, env=env) != 0:
                print(f"Sign-in did not complete for {label}.")
            elif state(email, stored()) == "ready":
                ready += 1
                print(f"✓ Completed and verified  {label}  ·  {email}", flush=True)
            else:
                print(f"Could not confirm {email}. Check the account you selected.")
    print(f"\nSummary    {ready}/{len(accounts)} accounts ready · {len(accounts)-ready} still need attention")
    return int(ready != len(accounts))

try:
    sys.exit(main())
except (EOFError, KeyboardInterrupt):
    sys.exit("Stopped. Run switch auth again to check the remaining accounts.")
PY
    python3 -I -c "$program" "$@"
}

# Enhanced for flexible yes/no input
prompt_for_input() {
    local input_var=$1
    local prompt_message=$2
    local confirmation

    while true; do
        echo "$prompt_message"
        IFS= read -r "${input_var?}" || return 1
        echo "You entered: ${!input_var}"
        read -r -p "Is this correct? (yes/no): " confirmation || return 1
        case $confirmation in
            [Yy]* ) break;;  # Accepts y, Y, yes, Yes, etc.
            [Nn]* ) echo "Please enter the correct information.";;
            * ) echo "Please answer yes or no.";;
        esac
    done
}

# Function to create a new shortcut
create_shortcut() {
    local shortcut_name=$1
    local account="" project="" description=""

    # Check for empty shortcut name
    if [[ -z "$shortcut_name" ]]; then
        echo "Please provide a name for the shortcut."
        return
    fi

    # Check for existing shortcut
    if grep -q "^$shortcut_name:" "$CONFIG_FILE"; then
        echo "Shortcut '$shortcut_name' already exists."
        return
    fi

    # Request gCloud account and project
    prompt_for_input account "Enter the gCloud account (eg gmail address): " || return 1
    prompt_for_input project "Enter the gCloud project ID: " || return 1
    
    # Request description of what will be running on the infra
    prompt_for_input description "Enter a description for this setup: " || return 1

    # Create the shortcut script
    local script_path="$SHORTCUT_DIR/$shortcut_name"
    {
        echo "#!/bin/bash"
        printf 'gcloud config set account %q\n' "$account"
        printf 'gcloud config set project %q\n' "$project"
        echo "gcloud config get-value account"
        echo "gcloud config get-value project"
    } > "$script_path" || return 1
    chmod +x "$script_path"

    # Save the configuration details
    echo "$shortcut_name:$account:$project:$description" >> "$CONFIG_FILE"

    echo "Shortcut '$shortcut_name' created successfully."
}

# Function to update an existing shortcut with the option to change the shortcut name
update_shortcut() {
    local shortcut_name=$1
    local new_description=""

    # Check for empty shortcut name
    if [[ -z "$shortcut_name" ]]; then
        echo "Please provide the name of the shortcut to update."
        return
    fi

    # Check if the shortcut exists
    if ! grep -q "^$shortcut_name:" "$CONFIG_FILE"; then
        echo "Shortcut '$shortcut_name' does not exist."
        return
    fi

    echo "Do you want to update the shortcut name from '$shortcut_name'? (yes/no)"
    read -r update_name_confirm || return 1
    if [[ "$update_name_confirm" =~ ^[Yy] ]]; then
        while true; do
            echo "What name do you want to update the shortcut to:"
            read -r new_shortcut_name || return 1
            echo "You entered: $new_shortcut_name"
            echo "Is this correct? (yes/no)"
            read -r confirm_new_name || return 1
            if [[ "$confirm_new_name" =~ ^[Yy] ]]; then
                if grep -q "^$new_shortcut_name:" "$CONFIG_FILE"; then
                    echo "A shortcut with the name '$new_shortcut_name' already exists. Please choose a different name."
                else
                    # Rename in CONFIG_FILE and SSH_CONFIG_FILE if exists
                    sed -i '' "s/^$shortcut_name:/$new_shortcut_name:/" "$CONFIG_FILE"
                    if grep -q "^$shortcut_name:" "$SSH_CONFIG_FILE"; then
                        sed -i '' "s/^$shortcut_name:/$new_shortcut_name:/" "$SSH_CONFIG_FILE"
                    fi
                    # Rename the shortcut script file
                    mv "$SHORTCUT_DIR/$shortcut_name" "$SHORTCUT_DIR/$new_shortcut_name"
                    shortcut_name=$new_shortcut_name
                    echo "Shortcut name updated successfully."
                    break
                fi
            elif [[ "$confirm_new_name" =~ ^[Nn] ]]; then
                echo "Please enter the name again."
            else
                echo "Invalid response. Please answer 'yes' or 'no'."
            fi
        done
    fi

    # Proceed with other updates (Account, Project ID, Description)
    # Extract current account and project
    current_account=$(grep "^$shortcut_name:" "$CONFIG_FILE" | cut -d ':' -f 2)
    current_project=$(grep "^$shortcut_name:" "$CONFIG_FILE" | cut -d ':' -f 3)

    echo "Current account: $current_account"
    echo "Current project: $current_project"
    # Optional: Prompt for updating account and project if needed

    # Request new description
    prompt_for_input new_description "Enter a new description for this setup: " || return 1
    # Update the configuration file with new details
    sed -i '' "s/^$shortcut_name:.*/$shortcut_name:$current_account:$current_project:$new_description/" "$CONFIG_FILE"

    echo "Shortcut '$shortcut_name' updated successfully."
}


# Function to remove an existing shortcut
remove_shortcut() {
    local shortcut_name=$1

    # Check for empty shortcut name
    if [[ -z "$shortcut_name" ]]; then
        echo "Please provide the name of the shortcut to remove."
        return
    fi

    # Confirm removal
    echo "Are you sure you want to remove shortcut '$shortcut_name'? (yes/no)"
    read -r confirmation || return 1
    if [[ "$confirmation" != "yes" ]]; then
        echo "Removal cancelled."
        return
    fi

    # Ensure the shortcut exists within the controlled environment
    if [[ -f "$SHORTCUT_DIR/$shortcut_name" ]]; then
        rm "$SHORTCUT_DIR/$shortcut_name"
        sed -i '' "/^$shortcut_name:/d" "$CONFIG_FILE"
        echo "Shortcut '$shortcut_name' removed successfully."
    else
        echo "Shortcut '$shortcut_name' does not exist in the controlled environment."
    fi
}

# Pass SSH its arguments directly. Keep stdin available for interactive SSH.
# The stored value stays compatible with older versions: ssh <alias>.
switch_ssh_route() {
    local program
    IFS= read -r -d '' program <<'PY' || :
import fcntl, os, re, shlex, stat, sys, tempfile
from pathlib import Path

config, shortcuts, action, name, *args = sys.argv[1:]
path = Path(config)
def require(value, error):
    if not value:
        sys.exit(error)
def valid(value):
    return re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", value)
require(valid(name), "Choose a valid shortcut name.")
flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
if action == "set-alias":
    require(len(args) == 1 and valid(args[0]), "Usage: switch ssh set-alias SHORTCUT HOST")
    require((Path(shortcuts) / name).is_file(), "Unknown shortcut.")
    flags |= os.O_CREAT
try:
    held = os.fdopen(os.open(path, flags, 0o600), "rb")
    info = os.fstat(held.fileno())
    require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
            and info.st_nlink == 1 and not info.st_mode & 0o022, "Unsafe SSH shortcut file.")
    fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
    require(os.path.samestat(info, path.lstat()), "Shortcut file changed. Retry.")
    data = held.read()
except OSError:
    sys.exit("Cannot safely open SSH shortcuts. Check the file and try again.")
lines = data.decode().splitlines(keepends=True)
matches = [i for i, line in enumerate(lines) if line.startswith(name + ":")]
require(len(matches) <= 1, "Duplicate SSH shortcut. Resolve the duplicate before continuing.")
if action == "set-alias":
    replacement = name + ":ssh " + args[0] + "\n"
    if matches:
        lines[matches[0]] = replacement
    else:
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n"
        lines.append(replacement)
    updated = "".join(lines).encode()
    if updated == data:
        sys.exit(0)
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=path.name + ".bak.", delete=False) as backup:
        backup.write(data)
        backup.flush()
        os.fsync(backup.fileno())
    require(Path(backup.name).read_bytes() == data, "Backup failed.")
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        temp = Path(f.name)
        try:
            f.write(updated)
            f.flush()
            os.fsync(f.fileno())
            require(os.path.samestat(info, path.lstat()) and path.read_bytes() == data, "Concurrent edit. Retry.")
            os.replace(temp, path)
        finally:
            if temp.exists():
                temp.unlink()
    print("SSH shortcut updated. Backup saved at", backup.name)
    sys.exit(0)
require(matches, "No SSH command for this shortcut.")
command = lines[matches[0]].partition(":")[2].rstrip()
try:
    words = shlex.split(command)
except ValueError:
    sys.exit("Invalid SSH command quoting.")
require(len(words) >= 2 and words[0] in ("ssh", "/usr/bin/ssh"), "Expected ssh or /usr/bin/ssh.")
if action == "show":
    print(command)
    if not sys.stdin.isatty() or input("Press Enter to connect, or type anything to cancel: "):
        sys.exit(0)
elif action != "execute":
    sys.exit("Unknown SSH action.")
for i in range(1, len(words)):
    if words[i - 1] == "-i" and words[i].startswith(("~/", "$HOME/")):
        words[i] = str(Path.home() / words[i].split("/", 1)[1])
require(not args or (args[0] and not args[0].startswith("-")), "Expected a remote command after --.")
held.close()
os.execvp(words[0], words + args)
PY
    python3 -I -c "$program" "$SSH_CONFIG_FILE" "$SHORTCUT_DIR" "$@"
}

# Function to manage SSH commands
manage_ssh() {
    local action=$1
    local shortcut_name=$2
    local ssh_command

    case "$action" in
        add)
            if grep -q "^$shortcut_name:" "$SSH_CONFIG_FILE"; then
                echo "An SSH command already exists for $shortcut_name. Please remove it first."
                return
            fi
            ssh_command="${*:3}"  # Capture the entire SSH command as a single string
            echo "$shortcut_name:$ssh_command" >> "$SSH_CONFIG_FILE"
            echo "SSH command added for $shortcut_name."
            ;;
        remove)
            sed -i '' "/^$shortcut_name:/d" "$SSH_CONFIG_FILE"
            echo "SSH command removed for $shortcut_name."
            ;;
        execute)
            switch_ssh_route execute "$shortcut_name"
            ;;
    esac
}

# Function to export configuration
export_config() {
    local filename="$1"
    [[ -n "$filename" ]] || { echo "Supply an export filename." >&2; return 2; }
    umask 077
    # Directly use the provided filename without altering the path
    # Check if the filename ends with .tar.gz, if not, append it.
    if [[ "$filename" != *.tar.gz ]]; then
        filename="${filename}.tar.gz"
        echo "Filename was updated to include the .tar.gz extension: $filename"
    fi

    # Ensure the directory for the export path exists or create it
    local export_dir temp
    export_dir=$(dirname "$filename") || return 1
    mkdir -p "$export_dir" || return 1
    [[ ! -d "$filename" && ! -L "$filename" ]] || return 1

    # Adjust the tar command to correctly reference the paths of the files to be included
    # Assuming .switch_config, .switch_ssh_config, and the directory .switch_shortcuts are located directly in the user's home directory
    local config_path="${CONFIG_FILE#"$HOME"/}"
    local ssh_config_path="${SSH_CONFIG_FILE#"$HOME"/}"
    local shortcuts_dir="${SHORTCUT_DIR#"$HOME"/}"

    # Finish writing a private archive before replacing an earlier export.
    temp=$(mktemp "$export_dir/.switch-export.XXXXXX") || return 1
    if ! COPYFILE_DISABLE=1 tar -czf "$temp" -C "$HOME" "$config_path" "$ssh_config_path" "$shortcuts_dir" ||
       ! mv "$temp" "$filename"; then
        rm -f "$temp"
        return 1
    fi
    echo "Configuration and shortcuts exported to $filename"
}

# Function to import configuration including shortcuts
import_config() {
    local import_path="$1"
    # Stage only Switch files. A damaged archive must leave working routes
    # in place. Shortcut scripts are executable, so import trusted files only.
    python3 -I - "$import_path" <<'PY'
import os, shutil, sys, tarfile, tempfile
from pathlib import Path

os.umask(0o077)
home = Path.home()
folder = ".switch_shortcuts"
configs = (".switch_config", ".switch_ssh_config")
def require(ok):
    if not ok:
        raise ValueError("Unexpected Switch archive contents")

def stage(dest):
    shortcuts = dest / folder
    shortcuts.mkdir(mode=0o700)
    current = None
    seen = set()
    metadata = set()
    with tarfile.open(sys.argv[1], "r:gz") as archive:
        for item in archive:
            name = item.name
            require(name not in seen)
            seen.add(name)
            # macOS tar used to include AppleDouble metadata alongside each
            # Switch file. Ignore the metadata without extracting it.
            path = Path(name)
            if path.name.startswith("._"):
                require(item.isreg() and name == str(path) and len(path.name) > 2)
                with archive.extractfile(item) as meta:
                    require(meta.read(4) == b"\x00\x05\x16\x07")
                metadata.add(str(path.with_name(path.name[2:])))
                continue
            if name == folder and item.isdir():
                continue
            parts = name.split("/")
            script = len(parts) == 2 and parts[0] == folder and parts[1] not in ("", ".", "..")
            require(name in configs or script)
            if name == folder + "/current":
                require(item.issym())
                link = Path(item.linkname)
                require(link.name not in ("", ".", "..", "current") and
                        (item.linkname == link.name or (link.is_absolute() and link.parent.name == folder)))
                current = link.name
                continue
            require(item.isreg() and item.size >= 0)
            with archive.extractfile(item) as src, (dest / name).open("xb") as out:
                shutil.copyfileobj(src, out)
                require(out.tell() == item.size)
                os.fchmod(out.fileno(), 0o700 if script else 0o600)
    require(set(configs) <= seen and metadata <= seen - {n for n in seen if Path(n).name.startswith("._")})
    with (dest / ".switch_config").open(encoding="utf-8") as accounts:
        for line in accounts:
            if line.strip():
                name, separator, _ = line.partition(":")
                require(separator and name != "current" and name == Path(name).name and
                        name not in ("", ".", "..") and (shortcuts / name).is_file())
    if current:
        require((shortcuts / current).is_file())
        (shortcuts / "current").symlink_to(current)

def install(dest):
    names = (*configs, folder)
    for name in names:
        path = home / name
        if os.path.lexists(path):
            require(not path.is_symlink() and (path.is_dir() if name == folder else path.is_file()))
    backup = Path(tempfile.mkdtemp(prefix=".switch_backup_", dir=home))
    moved, installed = [], []
    try:
        for name in names:
            if (home / name).exists():
                (home / name).rename(backup / name)
                moved.append(name)
            (dest / name).rename(home / name)
            installed.append(name)
    except BaseException:
        print("Import failed. Previous files backed up in", backup, file=sys.stderr)
        for name in reversed(installed):
            (home / name).rename(dest / name)
        for name in reversed(moved):
            (backup / name).rename(home / name)
        raise
    print("Switch configuration imported. Previous files backed up in", backup)

try:
    with tempfile.TemporaryDirectory(prefix=".switch-stage-", dir=home) as tmp:
        stage(Path(tmp))
        install(Path(tmp))
except (OSError, ValueError, EOFError, tarfile.TarError) as error:
    sys.exit("Cannot import Switch archive: " + str(error))
PY
}

print_switch_profile_row() {
    printf '%-16s | %-18s | %-22s | %-24s | %-20s\n' "$@"
}

display_info() {
    local current_shortcut
    current_shortcut=$(get_current_shortcut)
    local max_desc_length=24  # Maximum length of the description
    local max_ssh_length=20   # Maximum length of the SSH command

    # Print the header
    print_switch_profile_row "Shortcut" "Gmail User" "Project ID" "Description" "SSH Command"
    printf '%0.s-' {1..132}
    echo

    [[ -f "$CONFIG_FILE" ]] || return 0
    while IFS=':' read -r name account project description; do
        local ssh_command=""
        if grep -q "^$name:" "$SSH_CONFIG_FILE"; then
            ssh_command=$(grep "^$name:" "$SSH_CONFIG_FILE" | cut -d ':' -f 2)
        fi

        # Truncate the description if it's longer than the maximum length
        if [ "${#description}" -gt "$max_desc_length" ]; then
            description="${description:0:$max_desc_length-3}..."
        fi

        # Truncate the SSH command if it's longer than the maximum length
        if [ "${#ssh_command}" -gt "$max_ssh_length" ]; then
            ssh_command="${ssh_command:0:$max_ssh_length-3}..."
        fi

        # Remove @gmail.com from the email address
        account=${account%@gmail.com}
        
        local indicator="  "  # Two spaces by default
        if [[ "$name" == "$current_shortcut" ]]; then
            indicator="* "  # Asterisk with a space
        fi
        
        # Print the formatted line
        print_switch_profile_row "$indicator$name" "$account" "$project" "$description" "$ssh_command"
    done < "$CONFIG_FILE"
}

# Function to execute a shortcut without automatically initiating SSH
execute_shortcut() {
    local shortcut_name=$1

    # Check for empty shortcut name
    if [[ -z "$shortcut_name" ]]; then
        echo "Please provide the name of the shortcut to execute."
        return
    fi

    # A failed account or project selection must stop the profile-first login.
    if [[ "$shortcut_name" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ &&
          -f "$SHORTCUT_DIR/$shortcut_name" && -x "$SHORTCUT_DIR/$shortcut_name" &&
          ! -L "$SHORTCUT_DIR/$shortcut_name" ]]; then
        /bin/bash -e "$SHORTCUT_DIR/$shortcut_name" || {
            echo "Profile selection failed. Check gcloud and run switch auth. Use switch ssh NAME for SSH only." >&2
            return 1
        }

        # Create/Update the symbolic link for the current shortcut
        ln -sfn "$SHORTCUT_DIR/$shortcut_name" "$SHORTCUT_DIR/current" || return 1

        # Extract and print the description
        local description
        description=$(grep "^$shortcut_name:" "$CONFIG_FILE" | cut -d ':' -f 4-)
        if [[ -n "$description" ]]; then
            echo "Your setup is: $description"
        fi
    else
        echo "Choose an existing executable shortcut with switch info." >&2
        return 1
    fi
}

# Function to get the current shortcut
get_current_shortcut() {
    local current_shortcut_path
    current_shortcut_path=$(readlink "$SHORTCUT_DIR/current") || return 0
    if [[ -n "$current_shortcut_path" && -f "$SHORTCUT_DIR/current" ]]; then
        basename "$current_shortcut_path"
    else
        echo ""
    fi
}

# Main logic
case "$1" in
    fleet)
        shift
        fleet_tool="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/switch-fleet"
        if [[ ! -x "$fleet_tool" ]]; then
            echo "Install the optional switch-fleet executable beside switch to use this command." >&2
            exit 2
        fi
        exec "$fleet_tool" "$@"
        ;;
    auth)
        shift
        auth_profiles "$@"
        ;;
    add)
        current_shortcut=$(get_current_shortcut)
        if [[ -z "$current_shortcut" ]]; then
            echo "No active shortcut selected."
        else
            manage_ssh add "$current_shortcut" "${*:2}"
        fi
        ;;
    remove)
        current_shortcut=$(get_current_shortcut)
        if [[ -z "$current_shortcut" ]]; then
            echo "No active shortcut selected."
        else
            manage_ssh remove "$current_shortcut"
        fi
        ;;
    ssh)
        shift
        case "${1:-}" in
            set-alias)
                [ "$#" -eq 3 ] || { echo "Usage: switch ssh set-alias SHORTCUT HOST" >&2; exit 2; }
                switch_ssh_route set-alias "$2" "$3"
                ;;
            cmd)
                [ "$#" -le 2 ] || exit 2
                switch_ssh_route show "${2:-$(get_current_shortcut)}"
                ;;
            *)
                if [[ "$#" -gt 0 && "$1" != -- ]]; then
                    shortcut=$1
                    shift
                else
                    shortcut=$(get_current_shortcut)
                fi
                if [ "$#" -gt 0 ]; then
                    [[ "$1" == -- && "$#" -gt 1 ]] || { echo "Use -- before a remote command." >&2; exit 2; }
                    shift
                fi
                switch_ssh_route execute "$shortcut" "$@"
                ;;
        esac
        ;;
    export)
        export_config "$2"
        ;;
    import)
        import_config "$2"
        ;;
    create)
        create_shortcut "$2"
        ;;
    update)
        update_shortcut "$2"
        ;;
    info)
        display_info
        ;;
    help|-h|--help)
        display_help
        ;;
    keygen)
        current_shortcut=$(get_current_shortcut)
        if [[ -z "$current_shortcut" ]]; then
            echo "No active shortcut selected."
            exit 1
        fi
        
        # Extract the SSH command for the current shortcut
        ssh_command=$(grep "^$current_shortcut:" "$SSH_CONFIG_FILE" | cut -d ':' -f 2)
        
        if [[ -z "$ssh_command" ]]; then
            echo "No SSH command found for the current shortcut."
            exit 1
        fi
        
        # Extract the IP address from the SSH command
        ip_address=$(echo "$ssh_command" | grep -o '@[^ ]*' | cut -d '@' -f 2)
        
        if [[ -z "$ip_address" ]]; then
            echo "No IP address found in the SSH command."
            exit 1
        fi
        
        # Run ssh-keygen -R [IPADDRESS]
        echo "Removing old host key for $ip_address..."
        ssh-keygen -R "$ip_address"
        echo "Old host key for $ip_address removed successfully."
        ;;
    *)
        # Existing logic for executing shortcuts
        if [[ "$2" == "ssh" ]]; then
            shortcut_name="$1"
            if [[ -z "$shortcut_name" || ! -f "$SHORTCUT_DIR/$shortcut_name" ]]; then
                echo "Shortcut '$shortcut_name' does not exist."
                exit 1
            fi
            execute_shortcut "$shortcut_name" || exit 1
            manage_ssh execute "$shortcut_name"
        else
            execute_shortcut "$1"
            if [[ "$1" == "ssh" ]]; then
                current_shortcut=$(get_current_shortcut)
                if [[ -n "$current_shortcut" ]]; then
                    manage_ssh execute "$current_shortcut"
                else
                    echo "No active shortcut selected for SSH."
                fi
            fi
        fi
        ;;
esac
