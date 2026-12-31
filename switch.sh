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
    ssh|info|help|import|export) ;;
    *)
        (umask 077; mkdir -p "$SHORTCUT_DIR" && touch "$CONFIG_FILE" "$SSH_CONFIG_FILE") || exit 1
        add_to_path ;;
esac

# Function to display help
display_help() {
    echo "Switch - Quickly Change Google Cloud Configurations"
    echo "Usage:"
    echo "  switch create [name] - Create a new shortcut"
    echo "  switch update [name] - Update an existing shortcut"
    echo "  switch remove [name] - Remove an existing shortcut"
    echo "  switch info - Display information about all shortcuts"
    echo "  switch [name] - Activate the specified shortcut"
    echo "  switch add [SSH command] - Add an SSH command to the current active shortcut"
    echo "  switch remove - Remove the SSH command from the current active shortcut"
    echo "  switch ssh [shortcut] [-- command ...] - Connect using the saved SSH route"
    echo "  switch ssh set-alias SHORTCUT HOST - Use a Host entry from your SSH config"
    echo "  switch ssh cmd - Show the SSH command for the current shortcut"
    echo "  switch ssh cmd [shortcut] - Show the SSH command for the specified shortcut"
    echo "  switch keygen - Remove the old host key for the current SSH command's IP address"
    echo "  switch help - Display this help message"
}

# Enhanced for flexible yes/no input
prompt_for_input() {
    local input_var=$1
    local prompt_message=$2

    while true; do
        echo "$prompt_message"
        read "$input_var"
        echo "You entered: ${!input_var}"
        read -p "Is this correct? (yes/no): " confirmation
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
    prompt_for_input account "Enter the gCloud account (eg gmail address): "
    prompt_for_input project "Enter the gCloud project ID: "
    
    # Request description of what will be running on the infra
    prompt_for_input description "Enter a description for this setup: "

    # Create the shortcut script
    local script_path="$SHORTCUT_DIR/$shortcut_name"
    echo "#!/bin/bash" > "$script_path"
    echo "gcloud config set account $account" >> "$script_path"
    echo "gcloud config set project $project" >> "$script_path"
    echo "gcloud config get-value account" >> "$script_path"
    echo "gcloud config get-value project" >> "$script_path"
    chmod +x "$script_path"

    # Save the configuration details
    echo "$shortcut_name:$account:$project:$description" >> "$CONFIG_FILE"

    echo "Shortcut '$shortcut_name' created successfully."
}

# Function to update an existing shortcut with the option to change the shortcut name
update_shortcut() {
    local shortcut_name=$1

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
    read update_name_confirm
    if [[ "$update_name_confirm" =~ ^[Yy] ]]; then
        while true; do
            echo "What name do you want to update the shortcut to:"
            read new_shortcut_name
            echo "You entered: $new_shortcut_name"
            echo "Is this correct? (yes/no)"
            read confirm_new_name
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
    prompt_for_input new_description "Enter a new description for this setup: "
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
    read confirmation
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
    python3 -I -c '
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
' "$SSH_CONFIG_FILE" "$SHORTCUT_DIR" "$@"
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
    local config_path="${CONFIG_FILE#$HOME/}"  # Removes $HOME/ prefix from CONFIG_FILE path
    local ssh_config_path="${SSH_CONFIG_FILE#$HOME/}"  # Removes $HOME/ prefix from SSH_CONFIG_FILE path
    local shortcuts_dir="${SHORTCUT_DIR#$HOME/}"  # Removes $HOME/ prefix from SHORTCUT_DIR path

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

# Function to display_info 
display_info() {
    local current_shortcut
    current_shortcut=$(get_current_shortcut)
    local max_desc_length=24  # Maximum length of the description
    local max_ssh_length=20   # Maximum length of the SSH command
    local format="%-16s | %-18s | %-22s | %-24s | %-20s\n"  # Adjusted widths for columns

    # Print the header
    printf "$format" "Shortcut" "Gmail User" "Project ID" "Description" "SSH Command"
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
        printf "$format" "$indicator$name" "$account" "$project" "$description" "$ssh_command"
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

    # Execute the shortcut script
    if [[ -x "$SHORTCUT_DIR/$shortcut_name" ]]; then
        "$SHORTCUT_DIR/$shortcut_name"

        # Create/Update the symbolic link for the current shortcut
        ln -sf "$SHORTCUT_DIR/$shortcut_name" "$SHORTCUT_DIR/current"

        # Extract and print the description
        local description=$(grep "^$shortcut_name:" "$CONFIG_FILE" | cut -d ':' -f 4)
        if [[ ! -z "$description" ]]; then
            echo "Your setup is: $description"
        fi
    else
        echo "Shortcut '$shortcut_name' does not exist or is not executable."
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
    help)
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
            execute_shortcut "$shortcut_name"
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
