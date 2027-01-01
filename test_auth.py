"""Exercise Switch with a fake gcloud and an isolated home. No Google access."""
import os
from pathlib import Path
import pty
import select
import subprocess
import tempfile
import time
import unittest

SWITCH = Path(__file__).with_name("switch.sh")
FAKE = r'''#!/bin/bash
set -eu
echo "$*" >> "$HOME/calls"
case "$1 $2" in
  "auth list") cat "$HOME/accounts" ;;
  "auth print-access-token")
    email=${3#--account=}
    if [[ "$email" == offline* ]]; then echo "Connection timed out" >&2; exit 1; fi
    if [[ "$email" == stale* && ! -f "$HOME/refreshed" ]]; then
      echo "invalid_grant: reauthentication required" >&2
      exit 1
    fi
    echo "private-marker-do-not-print" ;;
  "auth login")
    if [[ "$3" == wrong* ]]; then echo other@example.invalid >> "$HOME/accounts"; exit 0; fi
    if [[ "$3" == fail* ]]; then exit 3; fi
    echo "$3" >> "$HOME/accounts"
    touch "$HOME/refreshed" ;;
  *) exit 77 ;;
esac
'''


class Auth(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.config = self.home / ".switch_config"
        self.config.write_text("a:ready@example.invalid:one:Ready\nb:stale@example.invalid:two:Old\n"
                               "c:new@example.invalid:three:New\nd:new@example.invalid:four:Shared\n")
        self.config.chmod(0o600)
        (self.home / "accounts").write_text("ready@example.invalid\nstale@example.invalid\n")
        (self.home / "calls").touch()
        cli = self.home / "gcloud"
        cli.write_text(FAKE)
        cli.chmod(0o700)
        self.env = {"HOME": tmp.name, "PATH": tmp.name + ":" + os.environ["PATH"]}

    def run_cli(self, *args, data=b""):
        return subprocess.run(["bash", SWITCH, "auth", *args], env=self.env,
                              input=data, capture_output=True, timeout=12)

    def logins(self):
        return [line for line in (self.home / "calls").read_text().splitlines()
                if line.startswith("auth login ")]

    def interactive(self, args, steps, status):
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        process = subprocess.Popen(["bash", SWITCH, "auth", *args], stdin=slave, stdout=slave,
                                   stderr=slave, env=self.env)
        os.close(slave)
        try:
            output = b""
            def wait_for(needle):
                nonlocal output
                end = time.monotonic() + 8
                while needle not in output and time.monotonic() < end:
                    if not select.select([master], [], [], 0.2)[0]:
                        continue
                    try:
                        output += os.read(master, 8192)
                    except OSError:
                        break
                self.assertIn(needle, output)
                seen, output = output.split(needle, 1)
                self.assertNotIn(b"private-marker", seen)
                return seen
            for address, response, count in steps:
                shown = wait_for(b"when ready")
                self.assertIn(address, shown)
                self.assertIn(b"Safari", shown)
                self.assertEqual(len(self.logins()), count)
                os.write(master, response + b"\n")
            wait_for(b"Summary")
            self.assertEqual(process.wait(timeout=7), status)
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()

    def test_pause_before_every_browser_and_deduplicate(self):
        before = self.config.read_bytes()
        self.interactive([], [(b"stale@example.invalid", b"", 0), (b"new@example.invalid", b"y", 1)], 0)
        self.assertEqual(len(self.logins()), 2)
        for cmd in self.logins():
            self.assertIn("--no-activate", cmd)
            self.assertNotIn("--no-launch-browser", cmd)
            self.assertNotIn("ready@", cmd)
        self.assertEqual(self.config.read_bytes(), before)
        for f in (".zshrc", ".bashrc", ".switch_shortcuts", ".switch_ssh_config"):
            self.assertFalse((self.home / f).exists())

    def test_check_and_noninteractive_never_launch(self):
        for args in (["--check"], []):
            result = self.run_cli(*args, data=b"y\ny\n")
            self.assertEqual(result.returncode, 1)
            self.assertNotIn(b"private-marker", result.stdout + result.stderr)
            self.assertIn(b"stale@example.invalid", result.stdout)
        self.assertFalse(self.logins())
        self.assertEqual(self.run_cli("--check", "a").returncode, 0)

    def test_skip_stop_and_force_manual(self):
        self.interactive([], [(b"stale@", b"s", 0), (b"new@", b"q", 0)], 1)
        self.assertFalse(self.logins())
        self.interactive(["--manual", "--force", "a"], [(b"ready@", b"Y", 0)], 0)
        self.assertIn("--no-launch-browser", self.logins()[0])
        self.assertIn("--force", self.logins()[0])

    def test_failed_or_wrong_login_cannot_pass(self):
        for alias in ("wrong", "fail"):
            self.config.write_text(f"one:{alias}@example.invalid:one:One\n")
            self.interactive(["one"], [(alias.encode()+b"@", b"y", len(self.logins()))], 1)

    def test_unavailable_service_is_not_a_stale_login(self):
        self.config.write_text("one:offline@example.invalid:one:One\n")
        (self.home / "accounts").write_text("offline@example.invalid\n")
        result = self.run_cli("--check")
        self.assertEqual(result.returncode, 1)
        self.assertIn(b"unverified", result.stdout.lower())
        self.assertFalse(self.logins())

    def test_reject_missing_ambiguous_or_untrusted_input(self):
        for args in (["missing"], ["--force"], ["--check", "--force", "a"]):
            self.assertEqual(self.run_cli(*args).returncode, 2)
        for data in ("a:--bad:one:One\n", "a:u@example.invalid:p:x\na:y@example.invalid:p:y\n"):
            self.config.write_text(data)
            self.assertEqual(self.run_cli("--check").returncode, 2)
        self.config.rename(self.home / "other")
        self.config.symlink_to(self.home / "other")
        self.assertEqual(self.run_cli("--check").returncode, 2)
        self.assertFalse(self.logins())


if __name__ == "__main__":
    unittest.main()
