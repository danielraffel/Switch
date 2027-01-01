# Rotate SSH keys with Switch Fleet

Start with one SSH shortcut you already use. Switch Fleet makes a fresh
connection and shows the account, machine and key the server actually
accepted. A successful login with a different key fails the check.

A **group** is a set of shortcuts that should share one new login key on
this computer. Give each service its own group unless you intentionally
want the same key to reach several hosts. Repeat setup on each computer
with a different machine name. Each computer generates its own keys.
Sharing an inventory or copying an SSH directory between machines defeats
that separation.

## Install

Use a trusted checkout on macOS with Python 3.9 or newer and OpenSSH.
The launcher requires `/usr/bin/env -S`. Put the companion on your PATH.

```sh
mkdir -p "$HOME/.local/bin"
install -m 755 switch-fleet "$HOME/.local/bin/switch-fleet"
switch-fleet --help
```

It runs on its own. If `switch --help` lists `switch fleet`, put both
executables in the same directory. You can then use `switch fleet plan
--all` and the other commands below with a space in place of the hyphen.

You need a trusted, working SSH alias in a regular `~/.ssh/config` and a
verified server key in known hosts. Keep `~/.ssh` private (0700). The
starting key must be a regular, owner-only file under your home, usable
without a passphrase or agent. Your local SSH config, included files,
proxy commands and installed tools must already be trusted. Use a separate
process for hardware keys, certificates, agent-only identities, managed
configurations and SSH servers that cannot run `id -un` and `hostname`.
GitHub has its own check below.

**New login files have mode 0600 and no passphrase.** Anyone who can read
your files can use them. Use disk encryption and protect your local account.
Choose a different workflow if your policy requires an encrypted key file.

## Choose one backup location

| Location | Setup on each computer | Recovery |
| --- | --- | --- |
| Apple Keychain | `switch-fleet init laptop --keychain` | A generic password named **Switch SSH recovery** in the unlocked default keychain. The account label identifies this generation. Plan separately for loss of the device. |
| 1Password | `switch-fleet init laptop --vault "$VAULT_ID"` | One Secure Note per generation with a concealed, copyable OpenSSH field, filename, public key and fingerprint. Use a dedicated vault. |

For 1Password, install the official `op` CLI. Set `VAULT_ID` to the vault's
26-character ID for setup. Provide two distinct service accounts scoped
only to this vault. The reader needs read access. The writer needs read
and create access. Store their tokens outside the checkout in separate 0600
files inside a 0700 directory. Give the program the **paths** to those files.

```sh
export SWITCH_FLEET_OP_READ_FILE="$HOME/.config/switch-secrets/reader"
export SWITCH_FLEET_OP_WRITE_FILE="$HOME/.config/switch-secrets/writer"
```

Each account must list just the specified vault. Item operations always
use that ID. Switch Fleet never falls back to a desktop session. The
provider stores the full private key, so anyone with read access can use it.
Keep write tokens out of the recovery vault if readers should stay read-only.
An existing login you register with `add` needs its own backup. The tool
backs up the replacement keys it creates.

## Try one login

Assume `ssh work-web` reaches the intended account. Keep that session open
and check that you have an independent recovery route before making changes.

```sh
switch-fleet add web work-web
switch-fleet plan --group web
switch-fleet verify --group web
```

Check the displayed hostname or GitHub account, server fingerprint, accepted
login fingerprint and key file. The result also identifies the negotiated
key exchange. A hybrid exchange protects the connection even when login
signatures use a conventional algorithm. The tool selects the ML-DSA-44
and Ed25519 hybrid when the client lists it and every target advertises
it. Otherwise it proposes conventional ECDSA P-521. It refuses to downgrade
a registered hybrid login. A real connection must still prove the candidate.

| Command | Effect |
| --- | --- |
| `switch-fleet status` | Read the local record and show unfinished work. No connection. |
| `switch-fleet plan --all` | Check current and retained logins. Show proposed key types and enrollment modes. |
| `switch-fleet rotate --group web` | Same preview, scoped to one group. No key creation, backup or enrollment. |
| `switch-fleet rotate --group web --apply` | Start a real rotation. Stop for manual public key registration when needed. |
| `switch-fleet resume` | Show the pending generation and any public file to register. |
| `switch-fleet resume --apply` | Continue that generation after addressing the hold. |
| `switch-fleet verify --all` | Check the actual shortcut on a fresh connection, then test each retained login separately. |
| `switch-fleet backup-check --all` | Restore each managed generation privately and compare the bytes and derived public key. |

The checks suppress agent forwarding, connection sharing and host-key
updates. They require a known server key. Existing long-lived SSH sessions
can continue to use an earlier login. Confirm new connections before
closing them.

## Register the public key

**Manual registration is the default.** A live rotation gives you the
path to a `.pub` file after verifying the backup. Add only that public
key beside the current one using the service's normal account settings.
Compare its fingerprint, then run `switch-fleet resume --apply`.

For GitHub, use an existing alias configured for user `git` at
`github.com` or `ssh.github.com`. Supply your GitHub username. The
check requires the expected greeting. It does not establish access to
any particular private repository.

```sh
switch-fleet add code github.com --github YOUR_USERNAME
switch-fleet plan --group code
```

When you apply, register the public file as an **Authentication Key** in
[GitHub SSH settings](https://github.com/settings/ssh/new). Keep your
previous entry. Git commit signing is separate.

**Optional automatic enrollment** is limited to ordinary non-root POSIX
accounts you administer. Choose the mode when adding the group.

```sh
switch-fleet add lab lab-server --authorized-keys
```

The destination needs Python 3, a private `.ssh` directory and a regular,
user-owned `authorized_keys` file containing the current unrestricted key
exactly once. The server key must be in your user known-hosts file. The
tool verifies the specific writing connection before sending the append
request. It checks the remote account and existing grant, appends the
public key and verifies the preserved file. It refuses restricted entries
and symlinks. Use manual registration for cloud-managed keys and appliances.

## Expand the scope

```sh
switch-fleet plan --group web --group lab
switch-fleet verify --all --json
```

Repeat `--group` or use `--all` for every registered group **on this
computer**. Unregistered aliases, raw addresses, signing keys, server
keys and Google credentials are outside this scope. On other computers,
run the same commands locally. No coordinator needs to collect private
keys. If your Switch client supports `switch ssh set-alias`, use
`switch ssh set-alias work work-web` once. The shortcut then follows
changes to that SSH alias without embedding a key path in Switch.

For scripts, add `--json`. Results include events, the accepted fingerprint,
the negotiated exchange, and `removal_authorized: false`. Keep these reports
private. Exit 0 means the requested check or action succeeded. Exit 1
means something needs attention, including an unfinished rotation.
Invalid arguments exit 2.

## If a step stops

1. Keep the working session open. Read `switch-fleet status`. The private
   inventory, managed keys and versioned snapshots live under
   `~/.ssh/switch-fleet/`. Keep that directory and the SSH config out of Git.
2. If a provider response was lost, check for the original item. The
   tool reuses the same key and checks the original title. It will not
   automatically repeat an uncertain 1Password creation. A missing item
   after a submitted write needs manual reconciliation before resuming.
3. Resolve the reported issue. Run `switch-fleet resume --apply` only
   when the saved generation is correct. A changed configuration stops
   the write. Compare it with the saved snapshot before proceeding.
4. The tool tests the proposed config on all registered aliases before
   preferring new keys. If a live verification fails, it restores the
   previous bytes when the config still matches its own write. Earlier
   keys, newly added grants and backups remain available.

The tool has no removal command. Check other consumers and recovery access
before any separate retirement decision. If a key may be compromised,
arrange independent recovery and prompt provider-side containment.
Adding a replacement leaves the old key usable.

## Tests

Run `python3 -IB test_fleet.py` for isolated tests with a fake 1Password
CLI and temporary keys. To exercise the real system SSH client, install
AsyncSSH in a disposable test environment and run
`python3 -IB test_fleet_ssh.py` there. The test server listens only on
loopback. It accepts no arbitrary commands. The tests never need a real
account, a cloud project or a running system SSH server. On macOS,
`TEST_TEMPORARY_KEYCHAIN=1 python3 -IB test_fleet.py` also checks a
disposable keychain created just for the test.
