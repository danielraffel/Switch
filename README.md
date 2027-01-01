# Switch: Google Cloud Configuration Management Tool

Switch is a macOS bash script that simplifies the management of multiple Google Cloud configurations by enabling the creation of user-friendly shortcuts. It facilitates easy switching between various Google Cloud accounts and projects through straightforward command shortcuts. While the gcloud CLI offers similar functionality, this script streamlines the process, making it more memorable and helping you confirm the configuration switch, particularly useful for individuals handling multiple Google accounts for various services, such as managing numerous GCP services hosted across unique google accounts.

## Supported Platform
- macOS

## Pre-requisites
1. Before creating a profile auth the google account you want to switch to in the [Google CLI](https://cloud.google.com/sdk/gcloud#download_and_install_the)
```
gcloud auth login
```
Note: This will open a web browser window where you can sign in with your Google account.
Once you've signed in, you'll be redirected back to the terminal and your new account will be authorized for use with gcloud

2. Get your [Project ID](https://support.google.com/googleapi/answer/7014113?hl=en) for the Google account you want to switch to in the [Google Cloud Console](http://console.cloud.google.com)
 
## Features
- Create, update, and remove shortcuts for Google Cloud configurations associated with your Google accounts.
- Display information about all configured shortcuts, including an asterisk (*) next to the currently active shortcut.
- Execute shortcuts to quickly switch between Google Cloud configurations associated with your Google accounts.
- Manage SSH commands for each shortcut, allowing easy SSH access to VMs associated with each shortcut.
- Display the full SSH command for a shortcut.
- Easily reset the host key for a shortcut's SSH command.
- Export and import Switch configurations, making the setup portable across different machines.

## Installation
1. Clone the repo on your local machine
```
git clone https://github.com/danielraffel/switch.git
``` 
2. Change directories
```
cd switch
```
3. Rename and move the script to use switch as a global command
```
sudo cp switch.sh /usr/local/bin/switch
```
4. Ensure the script is executable
```
sudo chmod +x /usr/local/bin/switch
```
5. Update the PATH in ~/.bashrc and/or ~/.zshrc profile
```
echo 'export PATH="/usr/local/bin:$PATH"' | cat - ~/.bashrc > temp and mv temp ~/.bashrc
echo 'export PATH="/usr/local/bin:$PATH"' | cat - ~/.zshrc > temp and mv temp ~/.zshrc
```
6. Reload the configurations
```
source ~/.bashrc
source ~/.zshrc
```

## Why Use Switch?
### Before Switch
Switching between multiple Google Cloud accounts and projects typically required a series of `gcloud` commands:
```
gcloud config set account $account
gcloud config set project $project
gcloud config get-value account
gcloud config get-value project
```
This process was not only time-consuming but also prone to errors, especially when recalling specific account and project details.

### After Switch
[One Time Process] Create a memorable shortcut for your Google Cloud configuration:
```
switch create myShortcut
```
Execute the shortcut:
```
switch myShortcut
```
This not only handles all the necessary commands but also provides a description of the projects running on that account, which can be updated anytime. It turns a multi-step gCloud process into a simple one-command action, ensuring you are always in the right account with the right configuration. **Given that I frequently don't touch some infra for months at a time this is very handy when I need to access resources at the command line.**

## How To Use Switch
### Check or renew Google sign-ins

Run `switch auth` to check each saved Google account once. Switch uses
the Google Cloud CLI to check whether each account can still get an access
token. Token output is discarded. A listed account can still need a fresh
sign-in. A network error produces an unverified result and no automatic
browser launch.

For each stale or signed-out account, Switch shows the shortcut and email.
Press `p` to pick a Safari profile or switch windows yourself. When the right
window is in front, go back to Terminal and press Return or type `y`.
Switch checks the email again after Google finishes. Each account gets its
own prompt. Press `s` to skip or `q` to stop. Rerunning skips working logins.

| Command | What it does |
| --- | --- |
| `switch auth --check` | Report only. No browser opens. |
| `switch auth work studio` | Check just these saved shortcuts. |
| `switch auth --safari --check` | Preview matching Safari profiles without opening a window or starting a login. |
| `switch auth --safari` | Choose a Safari profile before each login. |
| `switch auth --safari-window work` | Pick a local Safari window for a saved account, even if it is already signed in here. No Google request. |
| `switch auth --safari --manual work` | Choose a window and paste the Google link into it yourself. |
| `switch auth --manual` | Show the Google CLI link so you can open it in the correct browser profile yourself. Complete the flow in the same terminal. |
| `switch auth --force work` | Request a fresh login even when the named account is still valid. |

Google keeps the credentials on this computer. Switch passes `--no-activate`
so your active account, project and current shortcut stay selected.
Protect browser links and authorization codes. A successful check verifies
the Google login. Verify project permissions and SSH access separately.
Exit codes are 0 for all ready, 1 for incomplete and 2 for invalid input or
missing tools. These commands require Python 3. Google sign-in and status
checks also require the Google Cloud CLI.

#### Choosing a Safari profile

Open Safari first. The picker reads Safari’s **File → New Window** menu.
It looks for a whole email address, then the part before the @, then a
shortcut name. A unique match is a suggestion. Check it before pressing
Return to open a window. Press `l` for the full list, enter a number, or
press `m` to choose a window yourself. An ambiguous match gets no default.
Switch checks that the new window shows the chosen profile and waits for
your go-ahead before starting Google sign-in.

This optional feature uses Swift from the Apple Command Line Tools, English
menu labels, and macOS Accessibility access for the terminal running Switch.
If that access is unavailable, you can still pick a window yourself. The
picker never asks for permission or saves profile names. The default browser
and website rules still decide where external links open. If they send
Google to a different window, use `--safari --manual` to control exactly
where you open the link. Finish any code prompt in the same terminal.

For a login on a second computer, run `switch auth --safari-window work`
on the Mac in front of you. Check the suggested email before choosing
a window. Then run `switch auth --manual work` on the second computer
over SSH. Check that both emails match. Open the link in your chosen
window and enter any code only in that SSH session. The second computer
stores its own Google login. The window picker stays local.

### Create a new shortcut
This will allow you to create a custom shortcut associated with a Google Cloud account/project you want to switch to at the command line.
```
switch create myShortcut
```

### Execute a shortcut
This will allow you to switch to the account/project associated with your custom shortcut.
```
switch myShortcut
```

### Display information about all shortcuts
This will display all the custom shortcuts you've created along with their respective email addresses, property ID, descriptions associated with them and any ssh command you might have added. An asterisk (*) is shown next to the currently active shortcut.
```
switch info
```

### Update the description of an existing shortcut
This will allow you to update the description (of what's running on GCP) associated with this shortcut. It helps quickly grok what's running on that account.
```
switch update myShortcut
```

### Display Help
This will allow you to learn about all the commands switch supports.
```
switch help
```

### Manage SSH Commands
Add an SSH command to the current active shortcut so you can use it later to SSH in quickly.
```
switch add ssh user@example.com
```
Execute the SSH command associated with the current active shortcut so you can SSH in quickly.
```
switch ssh
```
Alternatively, when switching shortcuts execute the SSH command associated with the shortcut by appending ssh.
```
switch myShortcut ssh
```

### Keep keys and connection options in OpenSSH

With Python 3 installed, map an existing shortcut to a Host entry in
`~/.ssh/config`. The alias stays the same when you rotate the key or change
the proxy. Setting an alias saves a private backup next to the shortcut file.
It leaves your active cloud account and existing host keys alone.
SSH works with absolute or relative `current` shortcut links. Keep the
shortcut file private and owned by your user. Switch refuses symlinks and
group or world writable SSH shortcut files.

```sh
switch ssh set-alias myShortcut my-ssh-host
switch ssh myShortcut -- true
switch ssh myShortcut
```

With this mapping, `switch myShortcut ssh` selects the Google account
and project first. Both `switch ssh myShortcut` and `ssh my-ssh-host`
connect without changing the active Google profile. All three use the same
OpenSSH Host entry and key preference.

The first login check returns the remote exit status. To test a specific key,
also verify which fingerprint the server accepted. SSH may try more than one
configured identity. Use a trusted SSH configuration and keep strict host key
checking enabled.

Existing `ssh -i ~/.ssh/key user@host` entries still work. The SSH route now
passes arguments directly to OpenSSH. Replace shell pipelines, substitutions
and wrapper commands with Host entries before upgrading. Commands after
`--` run through the remote shell. Pass only trusted commands.

### Display SSH Command
Show the full SSH command associated with the current or specified shortcut.
```
switch ssh cmd
switch ssh cmd [shortcut]
```

### Remove Old Host Key
The legacy `keygen` command removes a remembered **server** key for a direct
address. To rotate a login key, keep the server pin, add the replacement login
key on the server, test it, then update the Host entry. Investigate a server
key mismatch through a trusted channel before changing any pin.
```
switch keygen
```

### Export/Import Configuration
Export the current configuration to a private archive. It includes account
names and executable shortcut scripts. Keep the archive private. OpenSSH
settings, host pins and login keys need separate backups.
```
switch export /path/to/name_your_config_filename
```
Import only your own trusted exports. Python 3 stages the Switch files before
moving the existing setup to a private backup directory. Check the active
shortcut with `switch info` and test your login after restoring. The current
shortcut link is relative so it also works under another home directory.
```
switch import /path/to/your_config_filename
```

### Remove a shortcut
This will allow you to delete a custom shortcut you've created.
```
switch remove myShortcut
```

## How to Manually Remove Everything Switch Installed
To completely remove switch from your system:
1. Delete the script you copied `/usr/local/bin/switch`
2. Delete the repo you cloned `/path/to/switch`
3. Remove the PATH `export PATH="/usr/local/bin:$PATH"` from `.bashrc` and/or `.zshrc`
4. Remove the file with your configurations `~/.switch_config`
6. Remove the file with your SSH shortcuts `~/.switch_ssh_config`
7. Remove the directory with your shortcuts `~/.switch_shortcuts`
8. In the event you exported your switch configs (and later re-imported them) you will have a timestamped backup directory `~/.switch_backup_*date*`
