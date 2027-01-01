"""Optional integration tests with a loopback-only SSH server and temporary identities."""
import asyncio
import ast
import importlib.util
import ipaddress
import json
from pathlib import Path
import re
import shlex
import socket
import subprocess
import sys
import threading
import unittest

try:
    import asyncssh
except ImportError:
    asyncssh = None

spec = importlib.util.spec_from_file_location("fixture", Path(__file__).with_name("test_fleet.py"))
test = importlib.util.module_from_spec(spec)
spec.loader.exec_module(test)


@unittest.skipUnless(asyncssh, "Install AsyncSSH in a test environment to exercise OpenSSH sessions")
class LocalSSH(test.Fixture):
    def setUp(self):
        super().setUp()
        self.init()
        self.remote = self.home / "guest"
        self.remote.mkdir()
        (self.remote / ".ssh").mkdir()
        self.grants = self.remote / ".ssh" / "authorized_keys"
        self.grants.write_text(self.public + "\n")
        self.guest_host = "example.invalid"
        self.host_key = asyncssh.generate_private_key("ssh-ed25519")
        self.loop = asyncio.new_event_loop()
        self.thread = threading.Thread(target=self.loop.run_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.stop)
        self.server = asyncio.run_coroutine_threadsafe(self.serve(), self.loop).result(timeout=10)
        self.port = self.server.get_port()
        known = self.dot / "known_hosts"
        known.write_bytes(b"test-host " + self.host_key.export_public_key("openssh"))
        self.config.write_text(
            "Host sample other\n"
            "  HostName localhost\n"
            "  AddressFamily inet\n"
            f"  Port {self.port}\n"
            "  User example\n"
            "  HostKeyAlias test-host\n"
            "  HostKeyAlgorithms ssh-ed25519\n"
            f'  UserKnownHostsFile "{known}"\n'
            "  GlobalKnownHostsFile /dev/null\n"
            f'  IdentityFile "{self.orig}"\n'
        )
        self.before = self.config.read_bytes()
        # OpenSSH looks up the user's real home even when HOME is overridden.
        # Inject the fixture config on every connection unless one is staged.
        wrapper = self.home / "bin" / "ssh"
        wrapper.write_text("#!/bin/sh\nfor arg do\n"
                           '  if [ "$arg" = "-F" ] || [ "$arg" = "-Q" ]; then exec /usr/bin/ssh "$@"; fi\n'
                           "done\nexec /usr/bin/ssh -F " + shlex.quote(str(self.config)) + ' "$@"\n')
        wrapper.chmod(0o700)
        self.f["SSH"] = str(wrapper)

    def stop(self):
        if hasattr(self, "server"):
            self.loop.call_soon_threadsafe(self.server.close)
            asyncio.run_coroutine_threadsafe(self.server.wait_closed(), self.loop).result(timeout=5)
        self.loop.call_soon_threadsafe(self.loop.stop)
        self.thread.join(timeout=5)
        self.loop.close()

    async def serve(self):
        fixture = self
        class Server(asyncssh.SSHServer):
            def begin_auth(self, username):
                return True

            def public_key_auth_supported(self):
                return True

            def validate_public_key(self, username, key):
                parts = key.export_public_key("openssh").split()[:2]
                rows = [line.split()[:2] for line in fixture.grants.read_bytes().splitlines()]
                return username == "example" and parts in rows

        local = socket.gethostbyname("localhost")
        self.assertTrue(ipaddress.ip_address(local).is_loopback)
        return await asyncssh.create_server(Server, local, 0, server_host_keys=[self.host_key],
                                            process_factory=self.respond)

    async def respond(self, process):
        # Never run an SSH client command or incoming program. Match the two
        # expected requests and constrain all fixtures to this temporary home.
        marker = re.fullmatch(r"printf '%s\\n' ([a-f0-9]{32}) && id -un && hostname", process.command or "")
        if marker:
            process.stdout.write(marker.group(1) + "\nexample\n" + self.guest_host + "\n")
            process.exit(0)
            return
        writer = re.fullmatch(r"printf '%s\\n' ([a-f0-9]{32}) && python3 -I -", process.command or "")
        if writer:
            process.stdout.write(writer.group(1) + "\n")
            request = await process.stdin.read()
            head, separator, suffix = request.partition("\n" + self.f["APPEND"])
            if not separator or suffix:
                process.exit(2)
                return
            parsed = dict(line.split("=", 1) for line in head.splitlines())
            if set(parsed) != {"account", "host", "prior", "prior_fp", "public", "new_fp", "marker"}:
                process.exit(2)
                return
            fields = {key: ast.literal_eval(value) for key, value in parsed.items()}
            if not all(isinstance(x, str) for x in fields.values()):
                process.exit(2)
                return
            script = ("import pwd, socket, types\n"
                      "pwd.getpwuid=lambda _: types.SimpleNamespace(pw_dir=" + repr(str(self.remote))
                      + ", pw_name='example')\nsocket.gethostname=lambda: 'example.invalid'\n")
            script += "\n".join(key + "=" + repr(value) for key, value in fields.items()) + "\n" + self.f["APPEND"]
            command = await asyncio.create_subprocess_exec(
                sys.executable, "-I", "-", stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            out, _ = await asyncio.wait_for(command.communicate(script.encode()), 10)
            process.stdout.write(out.decode())
            process.exit(command.returncode)
            return
        process.exit(2)

    def current(self, name="work"):
        return self.load()["pending"]["entries"][name]

    def enroll(self, name="work"):
        with self.grants.open("a") as stream:
            stream.write(self.current(name)["public"] + "\n")

    def test_manual_registration_proves_the_key_and_retains_predecessors(self):
        self.cli("add", "work", "sample")
        before = self.state.read_bytes()
        self.cli("plan", "--all")
        self.cli("rotate", "--group", "work")
        self.assertEqual(self.state.read_bytes(), before)
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(list(self.f["KEYS"].iterdir()), [])
        self.assertFalse((self.home / "items").exists())
        for iteration in (1, 2):
            old = self.config.read_bytes()
            pending = self.cli("rotate", "--group", "work", "--apply", code=1)
            entry = self.current()
            self.assertTrue(entry["restored"])
            self.assertIn(entry["file"] + ".pub", [e.get("public_file") for e in pending])
            self.assertEqual(self.config.read_bytes(), old)
            self.cli("status", code=1)
            self.cli("resume", code=1)
            self.cli("add", "another", "other", code=1)
            self.cli("rotate", "--all", "--apply", code=1)
            self.enroll()
            result = self.cli("resume", "--apply")
            proof, = [e["proof"] for e in result if "proof" in e]
            self.assertEqual(proof["fp"], entry["fp"])
            self.assertEqual(len(proof["recovery"]), iteration)
            self.assertIn(self.original, proof["recovery"])
            self.assertIsNone(self.load()["pending"])
            self.assertTrue(self.config.read_bytes().endswith(self.before))
            self.cli("verify", "--all")
            self.assertEqual(len(self.cli("backup-check", "--all")) - 1, iteration)
        self.assertEqual(len(json.loads((self.home / "items").read_bytes())), 2)

    def test_lost_create_response_never_submits_twice(self):
        self.cli("add", "work", "sample")
        flag = self.home / "interrupted"
        flag.touch()
        self.cli("rotate", "--all", "--apply", code=1)
        self.assertTrue(self.current()["submitted"])
        self.assertFalse(self.current().get("restored"))
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(self.grants.read_text().splitlines(), [self.public])
        flag.unlink()
        vault = self.home / "items"
        stored = vault.read_bytes()
        vault.write_bytes(b"[]")
        self.cli("resume", "--apply", code=1)
        self.assertEqual(vault.read_bytes(), b"[]")
        vault.write_bytes(stored)
        self.cli("resume", "--apply", code=1)
        self.assertTrue(self.current()["restored"])
        self.enroll()
        self.cli("resume", "--apply")
        self.assertEqual(vault.read_bytes(), stored)

    def test_provider_preflight_stops_before_generation(self):
        self.cli("add", "work", "sample")
        saved = self.state.read_bytes()
        (self.home / "wide").touch()
        self.cli("rotate", "--all", "--apply", code=1)
        self.assertEqual(self.state.read_bytes(), saved)
        self.assertFalse(list(self.f["KEYS"].iterdir()))
        self.assertFalse(list(self.f["HISTORY"].iterdir()))
        self.assertEqual(self.config.read_bytes(), self.before)

    def test_automatic_enrollment_rollback_and_retry(self):
        self.cli("add", "work", "sample", "--authorized-keys")
        original = self.f["proof_set"]
        def interrupt(groups, names, report, config=None):
            if self.config.read_bytes() != self.before and config is None:
                raise self.f["Hold"]("Simulated live verification failure.")
            return original(groups, names, report, config)
        self.f["proof_set"] = interrupt
        result = self.cli("rotate", "--all", "--apply", code=1)
        self.assertIn("ROLLED BACK", [e["phase"] for e in result])
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(self.grants.read_text().splitlines(), [self.public, self.current()["public"]])
        self.f["proof_set"] = original
        self.cli("resume", "--apply")
        self.assertEqual(len(self.grants.read_text().splitlines()), 2)
        self.cli("verify", "--all")
        self.cli("backup-check", "--all")

    def test_enrollment_waits_for_the_actual_writing_connection(self):
        self.cli("add", "work", "sample", "--authorized-keys")
        original = self.f["send_after_auth"]
        def changed(args, diagnostics, token, key, peer, data):
            return original(args, diagnostics, token, dict(key, fp=test.HOST), peer, data)
        self.f["send_after_auth"] = changed
        self.cli("rotate", "--all", "--apply", code=1)
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(self.grants.read_text().splitlines(), [self.public])
        self.assertTrue(self.current()["restored"])
        self.f["send_after_auth"] = original
        self.cli("resume", "--apply")
        self.assertEqual(len(self.grants.read_text().splitlines()), 2)

    def test_post_write_interruption_reverifies_without_duplicate_registration(self):
        self.cli("add", "work", "sample", "--authorized-keys")
        previous_save = self.f["Book"].save
        def interrupt(book):
            if book.data["pending"] is None:
                raise self.f["Hold"]("Interrupted after final checks.")
            previous_save(book)
        self.f["Book"].save = interrupt
        self.cli("rotate", "--all", "--apply", code=1)
        proposed = self.config.read_bytes()
        earlier = self.current()["fp"]
        self.assertNotEqual(self.before, proposed)
        self.f["Book"].save = previous_save
        self.cli("resume", "--apply")
        self.assertEqual(self.config.read_bytes(), proposed)
        self.assertEqual(self.load()["groups"]["work"]["keys"][0]["fp"], earlier)
        self.assertEqual(len(self.grants.read_text().splitlines()), 2)

    def test_multi_group_stages_every_alias_and_holds_on_drift(self):
        self.cli("add", "work", "sample")
        self.cli("add", "extra", "other")
        self.cli("rotate", "--group", "work", "--group", "extra", "--apply", code=1)
        self.assertNotEqual(self.current()["fp"], self.current("extra")["fp"])
        self.enroll()
        self.cli("resume", "--apply", code=1)
        self.assertEqual(self.config.read_bytes(), self.before)
        self.enroll("extra")
        self.config.write_bytes(self.before + b"# external change\n")
        self.cli("resume", "--apply", code=1)
        self.assertEqual(self.config.read_bytes(), self.before + b"# external change\n")
        self.config.write_bytes(self.before)
        self.cli("resume", "--apply")
        self.assertEqual(len([e for e in self.cli("verify", "--all") if "proof" in e]), 2)
        self.guest_host = "different.invalid"
        self.assertEqual(len([e for e in self.cli("verify", "--all", code=1) if e["phase"] == "HOLD"]), 2)


if __name__ == "__main__":
    unittest.main()
