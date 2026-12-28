"""Isolierte End-to-End-Prüfung mit lokal signierten Paketen und Test-EXEs."""

from concurrent.futures import ThreadPoolExecutor
import ctypes
import errno
from ctypes import wintypes
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import warnings
import zipfile


LAUNCHER, CLI, UPDATER, FIXTURE, SIGNER = (Path(arg).resolve() for arg in sys.argv[1:])
URL = "https://github.com/DanielMuellerIR/savage_modplayer/releases/download/test/package.zip"
EXES = ("savage-mod-player.exe", "savage-cli.exe", "savage-desktop-engine.exe")


class Updates(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="savage-update-")
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name)
        self.root = self.workspace / "Programs" / "SavageModPlayer"
        self.root.mkdir(parents=True)
        self.local = self.workspace / "fixtures"
        self.local.mkdir()
        # App-lokale Bibliotheken aus dem MSVC-Build mitführen, falls dynamisch gelinkt.
        for directory in {LAUNCHER.parent, UPDATER.parent, CLI.parent, SIGNER.parent}:
            for dependency in directory.glob("*.dll"):
                shutil.copy2(dependency, self.root)
        for binary in (LAUNCHER, UPDATER, CLI):
            shutil.copy2(binary, self.root / binary.name)
        self.launcher = self.root / LAUNCHER.name
        self.cli = self.root / CLI.name
        self.updater = self.root / UPDATER.name
        self.create_bundle("1.0.0")
        (self.root / "active.json").write_text(json.dumps(
            dict(active="1.0.0", previous="", pending=False, rejected="")), encoding="utf-8")
        self.assertState("1.0.0")

    def current(self):
        return json.loads((self.root / "active.json").read_bytes())

    def assertState(self, active, previous="", pending=False, rejected=""):
        self.assertEqual(self.current(), dict(active=active, previous=previous, pending=pending, rejected=rejected))

    def bundle(self, version):
        return self.root / "versions" / version

    def create_bundle(self, version):
        bundle = self.bundle(version)
        bundle.mkdir(parents=True)
        (bundle / "VERSION").write_text(version + "\n", encoding="ascii")
        for exe in EXES:
            shutil.copy2(FIXTURE, bundle / exe)

    def publish(self, version, extras=(), **override):
        package = self.local / "package.zip"
        with zipfile.ZipFile(package, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("VERSION", version + "\n")
            for exe in EXES:
                archive.write(FIXTURE, exe)
            with warnings.catch_warnings():
                warnings.filterwarnings("ignore", message="Duplicate name:", category=UserWarning)
                for name, content in extras:
                    archive.writestr(name, content)
        raw = package.read_bytes()
        manifest = dict(schema=1, product="savage-mod-player", platform="windows", arch="x64",
                        package="zip", version=version, url=URL, size=len(raw),
                        sha256=hashlib.sha256(raw).hexdigest(), notes="Release notes", notes_de="Änderungen")
        manifest.update(override)
        self.sign(manifest)

    def sign(self, manifest):
        path = self.local / "stable.json"
        path.write_text(json.dumps(manifest, ensure_ascii=False) + "\n", encoding="utf-8")
        signature = subprocess.check_output([SIGNER, path], timeout=15)
        (self.local / "stable.json.sig").write_bytes(signature)

    def command(self, action, version=None):
        return [self.updater, "--action", action,
                "--bundle", self.bundle(version or self.current()["active"]), "--fixtures", self.local]

    def check(self, version=None):
        result = subprocess.run(self.command("check", version), capture_output=True, timeout=40)
        event = json.loads(result.stdout)
        self.assertEqual(result.returncode, 0 if event["event"] == "offer" else 1, result.stderr)
        return event

    def install(self, offer, version=None, cancel=False):
        with tempfile.TemporaryFile() as output:
            with subprocess.Popen(self.command("install", version), stdin=subprocess.PIPE,
                                  stdout=output, bufsize=0) as child:
                try:
                    child.stdin.write(json.dumps(offer).encode() + b"\n" + (b"cancel\n" if cancel else b""))
                except OSError as error:
                    if error.errno not in (errno.EPIPE, errno.EINVAL):
                        raise
                try:
                    code = child.wait(timeout=180 if os.environ.get("SAVAGE_TEST_WINDOWS_PACKAGE") else 55)
                finally:
                    if child.poll() is None:
                        child.kill()
                output.seek(0)
                events = [json.loads(line) for line in output]
            self.assertTrue(events)
            self.assertEqual(code, 0 if events[-1]["event"] == "installed" else 1)
            return events[-1]

    def launch(self):
        subprocess.run([self.launcher], check=True, timeout=40)
        # Die Test-GUI bleibt bei ihrer Startbestätigung noch kurz aktiv.
        time.sleep(1.1)

    def cli_version(self, version):
        inputs = ["path with spaces", '"quoted"', "Lautstärke", "trailing slash \\"]
        result = subprocess.run([self.cli, "--cli-probe", *inputs], capture_output=True, timeout=40)
        self.assertEqual(result.returncode, 17)
        self.assertEqual(result.stdout.decode().splitlines(), [version, *inputs])

    @unittest.skipUnless(os.environ.get("SAVAGE_TEST_WINDOWS_PACKAGE"), "Kein gebautes Windows-ZIP angegeben")
    def test_packaged_player_passes_real_preflight(self):
        package = Path(os.environ["SAVAGE_TEST_WINDOWS_PACKAGE"]).resolve(strict=True)
        with zipfile.ZipFile(package) as archive:
            version = archive.read("VERSION").decode("ascii").strip()
        target = self.local / "package.zip"
        shutil.copyfile(package, target)
        with target.open("rb") as source:
            checksum = hashlib.file_digest(source, "sha256").hexdigest()
        self.sign(dict(schema=1, product="savage-mod-player", platform="windows", arch="x64",
                       package="zip", version=version, url=URL, size=target.stat().st_size,
                       sha256=checksum, notes="Package test"))
        result = self.install(self.check()["offer"])
        self.assertEqual(result["event"], "installed", result)
        self.assertState(version, "1.0.0", True)
        self.cli_version("1.0.0")
        # Dieselben Rückmeldungen wie das Testprogramm muss auch die echte Qt-App liefern.
        player = self.bundle(version) / "savage-mod-player.exe"
        data = self.workspace / "player-data"
        environment = dict(os.environ, QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software",
                           SAVAGE_DESKTOP_DATA=str(data), SAVAGE_UPDATE_READY_EVENT="test-pending")
        (data / "desktop.lock").mkdir(parents=True)
        # 1.6.74 kennt nur 82 und würde 83/84 als fehlerhaften Kandidaten ablehnen.
        environment.pop("SAVAGE_UPDATE_STARTUP_PROTOCOL", None)
        for arguments in (["--engine"], []):
            result = subprocess.run([player, *arguments], env=environment, timeout=15)
            self.assertEqual(result.returncode, 82)
        environment["SAVAGE_UPDATE_STARTUP_PROTOCOL"] = "2"
        invalid = subprocess.run([player, "--engine"], env=environment, timeout=15)
        self.assertEqual(invalid.returncode, 83)
        busy = subprocess.run([player], env=environment, timeout=15)
        self.assertEqual(busy.returncode, 84)
        # Eine zwischen Installation und Neustart verlorene EXE muss den Rückfall auslösen.
        (self.bundle(version) / "savage-mod-player.exe").unlink()
        self.launch()
        self.assertState("1.0.0", rejected=version)

    def test_update_startup_and_rollback(self):
        self.publish("1.1.0", [("startup.forwarded", "")])
        offer = self.check()["offer"]
        self.cli_version("1.0.0")
        self.assertEqual(self.install(offer)["event"], "installed")
        self.assertState("1.1.0", "1.0.0", True)
        self.cli_version("1.0.0")
        self.launch()
        self.assertState("1.1.0", "1.0.0", True)
        (self.bundle("1.1.0") / "startup.forwarded").unlink()
        self.launch()
        self.assertState("1.1.0", "1.0.0")
        self.assertTrue((self.bundle("1.1.0") / "started.txt").exists())
        self.cli_version("1.1.0")

        self.publish("1.2.0", [("self-test.fail", "")])
        self.assertEqual(self.install(self.check()["offer"])["code"], "self_test")
        self.assertState("1.1.0", "1.0.0")
        self.publish("1.2.0", [("startup.fail", "")])
        self.assertEqual(self.install(self.check()["offer"])["event"], "installed")
        self.launch()
        self.assertState("1.1.0", rejected="1.2.0")
        self.assertEqual(self.check()["offer"], {})
        self.cli_version("1.1.0")

    def test_setup_fails_before_creating_state(self):
        (self.root / "active.json").unlink()
        failure = self.bundle("1.0.0") / "self-test.fail"
        failure.touch()
        command = [self.launcher, "--setup-check", "1.0.0"]
        self.assertNotEqual(subprocess.run(command, timeout=40).returncode, 0)
        self.assertFalse((self.root / "active.json").exists())
        failure.unlink()
        subprocess.run(command, check=True, timeout=40)
        self.assertFalse((self.root / "active.json").exists())

    def test_bad_arguments_and_locked_profile_do_not_reject_update(self):
        self.publish("1.1.0", [("startup.busy", "")])
        self.assertEqual(self.install(self.check()["offer"])["event"], "installed")
        subprocess.run([self.launcher, "--engine"], check=True, timeout=10)
        self.assertState("1.1.0", "1.0.0", True)
        self.launch()
        self.assertState("1.1.0", "1.0.0", True)
        (self.bundle("1.1.0") / "startup.busy").unlink()
        self.launch()
        self.assertState("1.1.0", "1.0.0")

    def test_only_owned_staging_is_removed(self):
        self.publish("1.1.0")
        owned = self.bundle(".stage-" + "a" * 32)
        other = self.bundle(".stage-" + "b" * 32)
        for directory in (owned, other):
            directory.mkdir()
            (directory / "partial").write_bytes(b"partial")
        (owned / ".savage-stage").write_text("a" * 64, encoding="ascii")
        # Der Dateiname hinter der Markierung in Sortierreihenfolge erzwingt
        # einen späten Löschfehler. Der zweite Lauf muss den Rest noch zuordnen.
        with (owned / "partial").open("rb") as locked:
            self.check()
            self.assertEqual(locked.read(), b"partial")
            self.assertTrue((owned / ".savage-stage").exists())
        self.check()
        self.assertFalse(owned.exists())
        self.assertTrue((other / "partial").exists())

    def test_diagnostics_leave_pending_update_untouched(self):
        self.publish("1.1.0", [("startup.fail", "")])
        self.assertEqual(self.install(self.check()["offer"])["event"], "installed")
        for option in ("--version", "--help", "-hv", "--screenshot=test.png", "--update-self-test", "--render-video"):
            subprocess.run([self.launcher, option], check=True, timeout=40)
            self.assertState("1.1.0", "1.0.0", True)
        time.sleep(1.1)
        self.assertTrue((self.bundle("1.0.0") / "started.txt").exists())

    def test_launcher_interruption_during_first_start_is_retryable(self):
        self.publish("1.1.0", [("startup.hang", "")])
        self.assertEqual(self.install(self.check()["offer"])["event"], "installed")
        with subprocess.Popen([self.launcher]) as launcher:
            try:
                deadline = time.monotonic() + 10
                while "attempt" not in self.current() and launcher.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertIn("attempt", self.current())
            finally:
                launcher.kill()
                launcher.wait(timeout=10)
        self.assertTrue(self.current()["pending"])
        (self.bundle("1.1.0") / "startup.hang").unlink()
        self.launch()
        self.assertState("1.1.0", "1.0.0")

    def test_signature_offers_and_eligibility(self):
        for field in ("product", "platform", "arch", "package"):
            self.publish("1.1.0", **{field: "different"})
            self.assertEqual(self.check()["code"], "manifest_product", field)
        self.publish("1.1.0", url="https://github.com@outside.invalid/bad")
        self.assertEqual(self.check()["code"], "source")
        self.publish("1.1.0", url="http://github.com/bad")
        self.assertEqual(self.check()["code"], "source")
        self.publish("1.1.0", url="https://github.com:444/bad")
        self.assertEqual(self.check()["code"], "source")
        for obsolete in ["0.9.9", "1.0.0"]:
            self.publish(obsolete)
            self.assertEqual(self.check()["offer"], {})
        self.publish("1.1.0")
        with (self.local / "stable.json").open("ab") as target:
            target.write(b" ")
        self.assertEqual(self.check()["code"], "signature")
        self.publish("1.1.0")
        offer = self.check()["offer"]
        self.publish("1.1.0", notes="changed")
        self.assertEqual(self.install(offer)["code"], "offer_changed")
        self.assertState("1.0.0")
        self.create_bundle("0.9.9")
        self.assertEqual(self.check("0.9.9")["code"], "not_active")

    def test_hash_size_and_cancellation(self):
        self.publish("1.1.0", sha256="0" * 64)
        self.assertEqual(self.install(self.check()["offer"])["code"], "package_digest")
        self.publish("1.1.0", size=1)
        self.assertEqual(self.install(self.check()["offer"])["code"], "network_size")
        self.publish("1.1.0", size=512 * 1024 * 1024 + 1)
        self.assertEqual(self.check()["code"], "manifest_package")
        self.publish("1.1.0")
        self.assertEqual(self.install(self.check()["offer"], cancel=True)["code"], "cancelled")
        self.assertState("1.0.0")

    def test_unsafe_archives(self):
        link = zipfile.ZipInfo("dangerous-link")
        link.create_system = 3
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        backslash = zipfile.ZipInfo("invalid-path")
        # ZipInfo normalisiert beim Erzeugen, libarchive bei reinem DOS-Trenner.
        backslash.filename = r"dir/sub\escaped.txt"
        aliases = [[("../escaped.txt", "")], [(backslash, "")], [("NUL.txt", "")],
                   [("dir/path.", "")], [(link, "../../outside")],
                   [("foo", ""), ("FOO", "")], [("VERSION", "1.1.0")]]
        for extra in aliases:
            with self.subTest(extra=extra):
                self.publish("1.1.0", extra)
                self.assertTrue(self.install(self.check()["offer"])["code"].startswith("archive"))
                self.assertFalse(self.bundle("1.1.0").exists())
                self.assertState("1.0.0")

    def test_parallel_installers_activate_only_once(self):
        self.publish("1.1.0")
        offer = self.check()["offer"]
        with ThreadPoolExecutor(max_workers=2) as workers:
            results = list(workers.map(lambda _: self.install(offer, version="1.0.0"), range(2)))
        self.assertEqual(sum(event["event"] == "installed" for event in results), 1)
        self.assertEqual(sum(event.get("code") in ("not_active", "not_newer") for event in results), 1)
        self.assertState("1.1.0", "1.0.0", True)

    def test_locked_state_preserves_and_recovers_candidate(self):
        self.publish("1.1.0")
        offer = self.check()["offer"]
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        open_file = kernel.CreateFileW
        open_file.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                              wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
        open_file.restype = wintypes.HANDLE
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        handle = open_file(str(self.root / "active.json"), 0x80000000, 1, None, 3, 0x80, None)
        self.assertNotEqual(handle, ctypes.c_void_p(-1).value)
        try:
            self.assertEqual(self.install(offer)["code"], "write_state")
            self.assertState("1.0.0")
        finally:
            kernel.CloseHandle(handle)
        self.assertEqual(self.install(offer)["event"], "installed")
        self.assertState("1.1.0", "1.0.0", True)
        handle = open_file(str(self.root / "active.json"), 0x80000000, 1, None, 3, 0x80, None)
        self.assertNotEqual(handle, ctypes.c_void_p(-1).value)
        try:
            self.launch()
            self.assertTrue((self.bundle("1.0.0") / "started.txt").exists())
            self.assertState("1.1.0", "1.0.0", True)
        finally:
            kernel.CloseHandle(handle)
        self.launch()
        self.assertState("1.1.0", "1.0.0")


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]])
