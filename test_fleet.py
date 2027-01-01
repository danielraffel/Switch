"""Offline tests. No live credentials, Google configuration or personal keychain."""
import base64
import contextlib
import ctypes
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import runpy
import secrets
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
VAULT = "a" * 26
FAKE = {"READ": "ops_" + "read_test_only", "WRITE": "ops_" + "write_test_only"}
HOST = "SHA256:" + base64.b64encode(hashlib.sha256(b"host").digest()).decode().rstrip("=")


def provider(args):
    # Invoked only by the temporary test CLI. No call to a real vault.
    home = Path.home()
    assert (home / "fixture-only").is_file()
    role, = [r for r, value in FAKE.items() if os.environ["OP_SERVICE_ACCOUNT_TOKEN"] == value]
    assert not set(os.environ) & {"OP_SESSION", "OP_CONNECT_TOKEN", "OP_ACCOUNT"}
    assert os.environ["OP_BIOMETRIC_UNLOCK_ENABLED"] == "false"
    assert args[-1] == "--format=json"
    if args[:2] == ["vault", "list"]:
        return [{"id": VAULT}] + ([{"id": "b" * 26}] if (home / "wide").exists() else [])
    assert args[-3:-1] == ["--vault", VAULT]
    vault = home / "items"
    items = json.loads(vault.read_text()) if vault.exists() else []
    if args[:-3] == ["item", "list"]:
        return items
    if args[:-3] == ["item", "create", "-"]:
        assert role == "WRITE"
        entry = json.load(sys.stdin)
        assert entry["category"] == "SECURE_NOTE"
        assert entry["fields"][-1]["type"] == "CONCEALED"
        assert entry["fields"][-1]["value"].startswith("-----BEGIN OPENSSH")
        entry.update(vault={"id": VAULT}, id=f"{len(items):026d}")
        vault.write_text(json.dumps(items + [entry]))
        if (home / "interrupted").exists():
            sys.exit(1)
        return entry
    if args[:2] == ["item", "get"]:
        assert role == "READ" and args[3:-3] == ["--reveal"]
        return next(x for x in items if x["id"] == args[2])
    raise AssertionError("Unexpected provider action")


class Fixture(unittest.TestCase):
    def setUp(self):
        self.addCleanup(os.umask, os.umask(0o077))
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        (self.home / "fixture-only").touch()
        path = self.home / "bin"
        path.mkdir()
        op = path / "op"
        op.write_text("#!/bin/sh\nexec " + shlex.join(
            [sys.executable, "-I", str(Path(__file__).resolve()), "--fake-op"]) + ' "$@"\n')
        op.chmod(0o700)
        env = {"HOME": str(self.home), "PATH": str(path), "OP_SESSION": "not-a-session"}
        for role, value in FAKE.items():
            file = self.home / role
            file.write_text(value + "\n")
            env["SWITCH_FLEET_OP_" + role + "_FILE"] = str(file)
        patcher = mock.patch.dict(os.environ, env, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.f = runpy.run_path(str(HERE / "switch-fleet"))["main"].__globals__
        self.assertEqual(self.f["HOME"], self.home)
        self.f["SSH"] = "/usr/bin/false"
        self.dot = self.f["DOT"]
        self.dot.mkdir()
        self.orig = self.dot / "previous"
        subprocess.run([self.f["KEYGEN"], "-q", "-t", "ed25519", "-C", "test", "-N", "", "-f", str(self.orig)],
                       check=True, capture_output=True)
        self.user = "example"
        self.public = self.f["derive"](self.orig)
        self.original = self.f["fingerprint"](self.public)
        self.config = self.f["CONFIG"]
        self.config.write_text(f"Host sample\n  User example\n  IdentityFile {self.orig}\n")
        self.state = self.f["STATE"]

    def cli(self, *args, code=0):
        stream = io.StringIO()
        with contextlib.redirect_stdout(stream):
            result = self.f["main"](["--json", *args])
        text = stream.getvalue()
        for value in [*FAKE.values(), "BEGIN OPENSSH PRIVATE", "not-a-session"]:
            self.assertNotIn(value, text)
        self.assertEqual(result, code, text)
        data = json.loads(text)
        self.assertIs(data["removal_authorized"], False)
        self.assertEqual(data["result"], "ok" if code == 0 else "hold")
        return data["events"]

    def init(self):
        self.cli("init", "laptop", "--vault", VAULT)

    def load(self):
        return json.loads(self.state.read_bytes())

    def entry(self):
        generation = "20300101T010203Z-123456789012"
        tag, path, title = self.f["target"]("laptop", "work", generation)
        pub, fp = self.f["generate"](path, self.f["P521"], tag)
        return dict(kind=self.f["P521"], generation=generation, title=title, file=str(path), public=pub, fp=fp)

    def log(self, fingerprint=None, method="publickey"):
        return (f"debug1: Server host key: ssh-ed25519 {HOST}\n"
                "debug1: kex: algorithm: mlkem768x25519-sha256\n"
                "debug1: kex_input_ext_info: server-sig-algs=<ecdsa-sha2-nistp521,ssh-ed25519>\n"
                f"debug1: Server accepts key: id ED25519 {fingerprint or self.original} explicit\n"
                f'Authenticated to example.invalid using "{method}".\n')


class SafetyTests(Fixture):
    def test_init_is_local_and_exclusive(self):
        self.init()
        raw = self.state.read_bytes()
        self.cli("init", "desktop", "--vault", VAULT, code=1)
        self.cli("status")
        self.assertEqual(self.state.read_bytes(), raw)
        self.assertFalse((self.home / "items").exists())
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o600)

    def test_rejects_missing_scope_and_partial_apply_flag(self):
        for argv in [("rotate", "--apply"), ("rotate", "--all", "--app"), ("rotate", "--all", "--group", "x"),
                     ("plan", "--all", "--apply"), ("retire", "--all")]:
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                self.f["arguments"](list(argv))

    def test_refuses_concurrent_session_and_stale_write(self):
        fd = os.open(self.dot, os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.cli("init", "laptop", "--vault", VAULT, code=1)
        finally:
            os.close(fd)
        self.assertFalse(self.state.exists())
        before = self.config.read_bytes()
        with self.assertRaises(self.f["Hold"]):
            self.f["update"](self.config, b"changed", b"stale")
        self.assertEqual(self.config.read_bytes(), before)

    def test_refuses_symlink_loose_mode_and_another_manager(self):
        real = self.dot / "another"
        self.config.rename(real)
        self.config.symlink_to(real)
        self.cli("init", "laptop", "--vault", VAULT, code=1)
        self.config.unlink()
        real.rename(self.config)
        self.dot.chmod(0o755)
        self.cli("init", "laptop", "--vault", VAULT, code=1)
        self.dot.chmod(0o700)
        self.config.write_bytes(b"# >>> managed by another tool >>>\n")
        self.cli("init", "laptop", "--vault", VAULT, code=1)
        self.assertFalse(self.state.exists())

    def test_refuses_invalid_journal_and_duplicate_json(self):
        self.init()
        data = self.load()
        data["pending"] = dict(before="../../other", entries={"work": {}}, generation="wrong")
        self.state.write_text(json.dumps(data))
        self.cli("resume", "--apply", code=1)
        self.state.write_text('{"machine": "a", "machine": "b"}')
        self.cli("status", code=1)

    def test_login_proof_fails_if_a_different_key_works(self):
        proof = self.f["prove"]
        self.assertEqual(proof(self.log(), self.original)["fp"], self.original)
        for value in [self.log(HOST), self.log(method="password"), self.log() * 2, self.log()[:-20]]:
            with self.assertRaises(self.f["Hold"]):
                proof(value, self.original)

    def test_github_greeting_must_match(self):
        self.f["settings"] = lambda *_: {"hostname": ["github.com"], "user": ["git"], "port": ["22"]}
        greeting = "Hi example! You've successfully authenticated, but GitHub does not provide shell access.\n"
        self.f["session"] = lambda *_: (1, b"", greeting.encode(), self.log())
        fact = self.f["login"]("code", github="example")
        self.assertEqual(fact["account"], "example")
        with self.assertRaises(self.f["Hold"]):
            self.f["login"]("code", github="different")
        self.f["session"] = lambda *_: (1, b"", b"", self.log() + greeting)
        with self.assertRaises(self.f["Hold"]):
            self.f["login"]("code", github="example")

    def test_hybrid_requires_client_and_every_server(self):
        hybrid, p521 = self.f["HYBRID"], self.f["P521"]
        self.f["run"] = lambda *a, **kw: (hybrid + "\n" + p521).encode()
        group = {"hosts": {"work": {"github": None}}}
        h = dict(kind=hybrid, algorithms=[p521, hybrid])
        c = dict(kind=p521, algorithms=[p521])
        choose = self.f["algorithm"]
        self.assertEqual(choose(group, [h]), hybrid)
        self.assertEqual(choose(group, [dict(h, kind=p521), c]), p521)
        with self.assertRaises(self.f["Hold"]):
            choose(group, [h, c])
        self.f["run"] = lambda *a, **kw: p521.encode()
        with self.assertRaises(self.f["Hold"]):
            choose(group, [h])

    def test_vault_restores_and_detects_corruption(self):
        self.init()
        entry = self.entry()
        with contextlib.closing(self.f["Vault"](VAULT)) as vault:
            self.f["backup"](entry, vault, True)
            self.f["backup"](entry, vault)
            path = self.home / "items"
            items = json.loads(path.read_bytes())
            self.assertEqual(len(items), 1)
            for fault in ("duplicate", "different", "cleartext", "corrupt"):
                bad = json.loads(json.dumps(items))
                if fault == "duplicate":
                    bad.append(bad[0])
                elif fault == "different":
                    bad[0]["id"] = "z" * 26
                elif fault == "cleartext":
                    bad[0]["fields"][-1]["type"] = "STRING"
                else:
                    bad[0]["fields"][-1]["value"] = "incomplete"
                path.write_text(json.dumps(bad))
                with self.assertRaises(self.f["Hold"]):
                    self.f["backup"](entry, vault, True)

    def test_no_desktop_or_unscoped_vault_fallback(self):
        self.init()
        entry = self.entry()
        wide = self.home / "wide"
        wide.touch()
        def refuse():
            with contextlib.closing(self.f["Vault"](VAULT)) as vault, self.assertRaises(self.f["Hold"]):
                self.f["backup"](entry, vault, True)
            self.assertFalse((self.home / "items").exists())
        refuse()
        wide.unlink()
        (self.home / "WRITE").write_text(FAKE["READ"])
        refuse()
        (self.home / "WRITE").write_text(FAKE["WRITE"])
        (self.home / "READ").chmod(0o644)
        refuse()
        del os.environ["SWITCH_FLEET_OP_READ_FILE"]
        refuse()

    def test_append_only_plain_key_and_idempotent(self):
        self.init()
        new = self.entry()
        remote = self.dot / "authorized_keys"
        payload = dict(public=new["public"], new_fp=new["fp"], prior=self.public,
                       prior_fp=self.original, account=self.user, marker="fixture", host="example.invalid")
        source = ("import pwd, socket, types\n"
                  "pwd.getpwuid=lambda _: types.SimpleNamespace(pw_dir=" + repr(str(self.home)) +
                  ", pw_name='example')\nsocket.gethostname=lambda: 'example.invalid'\n")
        source += "\n".join(k + "=" + repr(v) for k, v in payload.items()) + "\n" + self.f["APPEND"]
        def attempt(expected):
            result = subprocess.run([sys.executable, "-I", "-"], input=source.encode(), capture_output=True)
            self.assertEqual(result.returncode, expected)
        for prefix in ["restrict ", 'command="date" ', "# ", ""]:
            before = ("# prior comment\n" + prefix + self.public).encode()
            remote.write_bytes(before)
            attempt(2 if prefix else 0)
            if prefix:
                self.assertEqual(remote.read_bytes(), before)
        attempt(0)
        self.assertEqual(remote.read_bytes(), before + b"\n" + new["public"].encode() + b"\n")
        other = self.dot / "real"
        remote.rename(other)
        remote.symlink_to(other)
        result = subprocess.run([sys.executable, "-I", "-"], input=source.encode(), capture_output=True)
        self.assertNotEqual(result.returncode, 0)


@unittest.skipUnless(sys.platform == "darwin" and os.getenv("TEST_TEMPORARY_KEYCHAIN") == "1",
                     "Set TEST_TEMPORARY_KEYCHAIN=1 on macOS to exercise a disposable keychain")
class KeychainTests(Fixture):
    def test_real_temporary_keychain(self):
        # The handle is mandatory in this test. Never write to a login keychain.
        lib = ctypes.CDLL("/System/Library/Frameworks/Security.framework/Security")
        cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        path = self.home / "fixture.keychain"
        self.assertFalse(path.exists())
        handle = ctypes.c_void_p()
        password = secrets.token_urlsafe(32).encode()
        self.assertEqual(lib.SecKeychainSetUserInteractionAllowed(False), 0)
        code = lib.SecKeychainCreate(os.fsencode(path), len(password), password, False, None, ctypes.byref(handle))
        self.assertEqual(code, 0)
        self.assertTrue(handle.value)
        try:
            self.cli("init", "laptop", "--keychain")
            available = subprocess.check_output(["/usr/bin/ssh", "-Q", "key"]).decode().splitlines()
            with contextlib.closing(self.f["Keychain"](handle)) as backend:
                backend.preflight()
                for kind in (self.f["P521"], self.f["HYBRID"]):
                    if kind not in available:
                        continue
                    filename = self.f["KEYS"] / kind
                    pub, fp = self.f["generate"](filename, kind, kind)
                    entry = dict(file=str(filename), public=pub, fp=fp, title="Test " + kind)
                    self.f["backup"](entry, backend, True)
                    self.f["backup"](entry, backend)
        finally:
            status = lib.SecKeychainDelete(handle)
            cf.CFRelease(handle)
            self.assertEqual(status, 0)


if __name__ == "__main__":
    if sys.argv[1:] and sys.argv[1] == "--fake-op":
        print(json.dumps(provider(sys.argv[2:])))
    else:
        unittest.main()
