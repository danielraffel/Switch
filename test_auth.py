"""Exercise Switch with a fake gcloud and an isolated home. No Google access."""
import contextlib
import io
import json
import os
from pathlib import Path
import pty
import select
import subprocess
import tempfile
import time
import unittest
from unittest import mock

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

    def safari(self):
        # Isolate the embedded helper. No real Apple events, Safari or accounts.
        program = SWITCH.read_text().split("<<'PY'", 1)[1].split("\nPY\n", 1)[0]
        helpers = program[program.index("SAFARI_HELPER ="):program.index("def main():")]
        import re
        scope = dict(os=os, sys=mock.Mock(platform="darwin"), subprocess=subprocess,
                     Path=Path, json=json, re=re)
        exec(compile(helpers, "picker", "exec"), scope)
        return scope

    def test_suggestions_are_whole_fields_and_ambiguity_stops(self):
        suggest = self.safari()["suggest"]
        email = "test.user@example.invalid"
        names = ["test.user | Demo", "test.user2", "Other (Test.User@Example.Invalid)"]
        self.assertEqual(suggest(names, email, ["work"]), names[2])
        self.assertEqual(suggest(names[:2], email, ["work"]), names[0])
        self.assertIsNone(suggest(names[1:2], email, ["work"]))
        self.assertIsNone(suggest([names[0], "TEST.USER | work"], email, ["work"]))
        self.assertEqual(suggest(["work", "personal"], email, ["work"]), "work")
        self.assertIsNone(suggest(["work", "personal"], email, ["work", "personal"]))

    def test_picker_confirm_number_manual_skip_stop(self):
        for answers, expected in [([""], "user | A"), (["l", "0", "2"], "B"),
                                  (["m"], "m"), (["q"], "q"), (["s"], "s")]:
            helper = self.safari()
            menu = mock.Mock(return_value=["user | A", "B"])
            helper["safari_menu"] = menu
            with mock.patch("builtins.input", side_effect=answers), contextlib.redirect_stdout(io.StringIO()):
                result = helper["pick_window"]("user@example.invalid", ["site"])
            if expected in ("m", "q", "s"):
                self.assertEqual(result, expected)
                menu.assert_called_once_with()
            else:
                self.assertEqual(result, "opened")
                self.assertEqual(menu.call_args_list, [mock.call(), mock.call(expected)])

    def test_no_implicit_choice_or_untrusted_terminal_text(self):
        helper = self.safari()
        for output in ([], ["same", "same"], ["bad\x1b[2J"], ["x\ny"], [None]):
            with mock.patch("subprocess.run", return_value=mock.Mock(returncode=0, stdout=json.dumps(output))), \
                    self.assertRaises(ValueError):
                helper["safari_menu"]()
        with mock.patch.dict(os.environ, SWITCH_CHOSEN_WINDOW="inherited"), \
                mock.patch("subprocess.run", return_value=mock.Mock(returncode=0, stdout=b'["user"]')) as run:
            self.assertEqual(helper["safari_menu"](), ["user"])
            self.assertNotIn("SWITCH_CHOSEN_WINDOW", run.call_args.kwargs["env"])
        for status in (11, 12, 13, 14, 15):
            with mock.patch("subprocess.run", return_value=mock.Mock(returncode=status)), \
                    self.assertRaises(ValueError):
                helper["safari_menu"]("selected")

    def picker_fixture(self):
        fixture = self.home / "fixture.sh"
        stub = """
def safari_menu(selected=None):
    if selected is None:
        return ["stale | Portal", "Other"]
    with open(Path.home() / "calls", "a") as f:
        print("picked", selected, file=f)
"""
        source = SWITCH.read_text()
        start = source.index("def safari_menu(selected=None):")
        end = source.index("def suggest(", start)
        fixture.write_text(source[:start] + stub + "\n" + source[end:])
        self.assertNotIn('["/usr/bin/swift",', fixture.read_text())
        return fixture

    def test_window_only_accepts_one_saved_profile_without_google_access(self):
        before = self.config.read_bytes()
        with mock.patch.dict(globals(), SWITCH=self.picker_fixture()):
            for args in ([], ["a", "b"], ["--check", "a"], ["--force", "a"],
                         ["--manual", "b"], ["--safari", "b"], ["unknown"]):
                self.assertEqual(self.run_cli("--safari-window", *args).returncode, 2)
            self.assertEqual(self.run_cli("--safari-window", "a", data=b"1\n").returncode, 2)
            self.interactive(["--safari-window", "a"],
                             [(b"ready@", b"2", 0, b"number or l list")], 0, b"Opened Safari profile")
            self.interactive(["--safari-window", "b"],
                             [(b"stale@", b"q", 0, b"Return to open suggestion")], 1, b"No window selected")
            self.interactive(["--safari-window", "b"],
                             [(b"stale@", b"", 0, b"Return to open suggestion")], 0, b"Opened Safari profile")
        self.assertEqual((self.home / "calls").read_text().splitlines(), ["picked Other", "picked stale | Portal"])
        self.assertEqual(self.config.read_bytes(), before)

    def test_remote_manual_login_never_opens_a_remote_safari_window(self):
        self.env["SSH_CONNECTION"] = "remote session"
        with mock.patch.dict(globals(), SWITCH=self.picker_fixture()):
            self.assertEqual(self.run_cli("--safari-window", "b").returncode, 2)
            self.interactive(["--manual", "b"],
                             [(b"stale@", b"p", 0), (b"local Safari", b"y", 0)], 0)
        self.assertNotIn("picked", (self.home / "calls").read_text())
        self.assertIn("--no-launch-browser", self.logins()[0])

    def test_selection_and_gcloud_have_separate_confirmations(self):
        with mock.patch.dict(globals(), SWITCH=self.picker_fixture()):
            self.assertEqual(self.run_cli("--safari", "--check", "b").returncode, 1)
            self.assertNotIn("picked", (self.home / "calls").read_text())
            self.interactive(["--safari", "--manual", "b"],
                             [(b"stale@", b"", 0, b"Return to open suggestion"),
                              (b"Opened Safari profile", b"", 0)], 0)
            self.assertIn("picked stale | Portal", (self.home / "calls").read_text())
            self.assertIn("--no-launch-browser", self.logins()[0])
            self.interactive(["c"], [(b"new@", b"p", 1),
                                     (b"Other", b"2", 1, b"number or l list"),
                                     (b"Opened Safari profile", b"q", 1)], 1)
            self.assertEqual(len(self.logins()), 1)

    def run_cli(self, *args, data=b""):
        return subprocess.run(["bash", SWITCH, "auth", *args], env=self.env,
                              input=data, capture_output=True, timeout=12)

    def logins(self):
        return [line for line in (self.home / "calls").read_text().splitlines()
                if line.startswith("auth login ")]

    def test_interrupted_create_does_not_write_an_account_or_shortcut(self):
        before = self.config.read_bytes()
        for answers in (b"", b"ready@example.invalid\ny\n", b"ready@example.invalid\ny\none\ny\nDesc\n"):
            result = subprocess.run(["/bin/bash", SWITCH, "create", "project"], env=self.env,
                                    input=answers, capture_output=True, timeout=5)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.config.read_bytes(), before)
            self.assertFalse((self.home / ".switch_shortcuts/project").exists())

    def test_completed_create_and_interrupted_description_update(self):
        result = subprocess.run(["/bin/bash", SWITCH, "create", "project"], env=self.env,
                                input=b"person+work@example.invalid\ny\none-demo\ny\nWork: Cloud\ny\n",
                                capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0)
        command = self.home / ".switch_shortcuts/project"
        self.assertEqual(command.read_text().splitlines()[1:3], [
            "gcloud config set account person+work@example.invalid",
            "gcloud config set project one-demo"])
        self.assertEqual(self.config.read_text().splitlines()[-1],
                         "project:person+work@example.invalid:one-demo:Work: Cloud")
        before = self.config.read_bytes()
        for answers in (b"", b"y\n", b"n\n", b"n\nReplace\n"):
            result = subprocess.run(["/bin/bash", SWITCH, "update", "project"], env=self.env,
                                    input=answers, capture_output=True, timeout=5)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.config.read_bytes(), before)

    def interactive(self, args, steps, status, finish=b"Summary"):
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
            for address, response, count, *mark in steps:
                shown = wait_for(mark[0] if mark else b"when ready")
                self.assertIn(address, shown)
                if not mark:
                    self.assertIn(b"Safari", shown)
                self.assertEqual(len(self.logins()), count)
                os.write(master, response + b"\n")
            wait_for(finish)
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
