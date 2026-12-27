#!/usr/bin/env python3
"""Prüft Paket- und Manifestvertrag mit synthetischen ZIP- und PE-Dateien."""

import base64
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile


MANIFEST_PATH = Path(__file__).resolve().parents[1] / "windows/update-manifest.py"
SPEC = importlib.util.spec_from_file_location("windows_update_manifest", MANIFEST_PATH)
manifest = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(manifest)

VERSION = "1.2.3"


def pe_stub(name, machine=0x8664):
    # Der Paketprüfer liest nur den MZ-/PE-Header, die Datei ist nicht ausführbar.
    data = bytearray(160)
    data[:2] = b"MZ"
    struct.pack_into("<I", data, 60, 64)
    data[64:68] = b"PE\0\0"
    struct.pack_into("<H", data, 68, machine)
    if name.lower().endswith(".dll"):
        struct.pack_into("<H", data, 86, 0x2000)
    struct.pack_into("<H", data, 88, 0x020B)
    struct.pack_into("<H", data, 156, 2 if name in ("savage-mod-player.exe", "savage-launcher.exe") else 3)
    return bytes(data) + b"SavageModPlayer-Update-Production"


class WindowsPackageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.archive = self.root / f"savage-mod-player-{VERSION}-windows-x64.zip"
        self.output = self.root / "stable.json"
        self.files = {
            name: pe_stub(name) if name.lower().endswith((".dll", ".exe")) else b" fixture\n"
            for name in manifest.REQUIRED_FILES
        }
        multimedia = "plugins/multimedia/windowsmediaplugin.dll"
        self.files[multimedia] = pe_stub(multimedia)
        self.files["VERSION"] = (VERSION + "\n").encode("ascii")

    def make_archive(self, *, extra=()):
        with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as package:
            for name, content in self.files.items():
                package.writestr(name, content)
            for name, content in extra:
                package.writestr(name, content)

    def cli(self, *args, succeeds=True):
        result = subprocess.run(
            [sys.executable, str(MANIFEST_PATH), str(self.archive), str(self.output),
             "--version", VERSION, *map(str, args)],
            capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(succeeds, result.returncode == 0, result.stderr)
        return result

    def test_manifest_binds_exact_package_and_platform(self):
        self.make_archive()
        notes = self.root / "notes-de.txt"
        notes.write_text("Fehler behoben.\n", encoding="utf-8")
        self.cli("--notes-de", notes)
        data = json.loads(self.output.read_text(encoding="utf-8"))
        self.assertEqual((data["schema"], data["product"], data["platform"], data["arch"], data["package"]),
                         (1, "savage-mod-player", "windows", "x64", "zip"))
        self.assertEqual(data["version"], VERSION)
        self.assertEqual(data["notes_de"], "Fehler behoben.\n")
        self.assertEqual(data["size"], self.archive.stat().st_size)
        self.assertEqual(data["sha256"], hashlib.sha256(self.archive.read_bytes()).hexdigest())
        self.assertTrue(data["url"].endswith(f"/v{VERSION}/{self.archive.name}"))

    def test_shared_package_paths(self):
        cases = Path(__file__).with_name("windows_package_paths.tsv").read_text(encoding="utf-8").splitlines()
        self.assertTrue(cases)
        for line in cases:
            rule, name = line.split("\t")
            with self.subTest(path=name):
                self.assertIn(rule, ("both", "helper", "reject"))
                member = zipfile.ZipInfo(name)
                member.orig_filename = name
                if rule == "both":
                    self.assertEqual(manifest.validate_entry(member), name.split("/"))
                else:
                    with self.assertRaises(ValueError):
                        manifest.validate_entry(member)

    def test_rejects_windows_path_and_type_violations(self):
        symlink = zipfile.ZipInfo("shortcut")
        symlink.create_system = 3
        symlink.external_attr = (stat.S_IFLNK | 0o777) << 16
        reparse_point = zipfile.ZipInfo("junction/")
        reparse_point.create_system = 0
        reparse_point.external_attr = 0x410
        cases = [
            ("../escape", b"x"),
            ("/absolute", b"x"),
            ("C:/drive", b"x"),
            ("drivers\\native.dll", b"x"),
            ("VERSION:stream", b"x"),
            ("files/CON.txt", b"x"),
            ("files/COM0.txt", b"x"),
            (".savage-stage", b"x"),
            (("sub/" * 24) + "file", b"x"),
            ("drivers/trailing. ", b"x"),
            ("version", b"x"),
            ("qml/qtquick/extra", b"x"),
            ("qt.conf/nested", b"x"),
            ("qml", b"x"),
            (symlink, b"VERSION"),
            (reparse_point, b""),
        ]
        for entry in cases:
            with self.subTest(entry=entry[0]):
                self.make_archive(extra=[entry])
                with self.assertRaises(ValueError):
                    manifest.inspect_package(self.archive, VERSION)
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            self.make_archive(extra=[("VERSION", b"x")])
        with self.assertRaisesRegex(ValueError, "Doppeltes"):
            manifest.inspect_package(self.archive, VERSION)

    def test_rejects_wrong_architecture_version_and_missing_license(self):
        name = "savage-cli.exe"
        self.files[name] = pe_stub(name, 0xAA64)
        self.make_archive()
        with self.assertRaisesRegex(ValueError, "Prozessorarchitektur"):
            manifest.inspect_package(self.archive, VERSION)
        self.files[name] = pe_stub(name)
        self.files["VERSION"] = b"1.2.4\n"
        self.make_archive()
        with self.assertRaisesRegex(ValueError, "VERSION"):
            manifest.inspect_package(self.archive, VERSION)
        self.files["VERSION"] = b"1.2.3\n"
        del self.files["licenses/MSVC-REDIST.txt"]
        self.make_archive()
        with self.assertRaisesRegex(ValueError, "MSVC-REDIST"):
            manifest.inspect_package(self.archive, VERSION)

    def test_limits_notes_in_utf8_bytes_and_rejects_controls(self):
        notes = self.root / "notes.txt"
        notes.write_text("a" + ("ä" * 8192), encoding="utf-8")
        self.assertEqual(len(manifest.read_notes(notes).encode("utf-8")), 8191)
        notes.write_text("release\x00", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "Steuerzeichen"):
            manifest.read_notes(notes)

    def test_rejects_bad_crc_and_inconsistent_index_count(self):
        self.make_archive()
        original = self.archive.read_bytes()
        index = original.rfind(b"PK\x05\x06")
        archive = bytearray(original)
        struct.pack_into("<HH", archive, index + 8, 1, 1)
        self.archive.write_bytes(archive)
        with self.assertRaises(ValueError):
            manifest.inspect_package(self.archive, VERSION)
        archive = bytearray(original)
        first_central_entry = archive.index(b"PK\x01\x02")
        crc = struct.unpack_from("<I", archive, first_central_entry + 16)[0]
        struct.pack_into("<I", archive, first_central_entry + 16, crc ^ 1)
        self.archive.write_bytes(archive)
        with self.assertRaisesRegex(zipfile.BadZipFile, "CRC"):
            manifest.inspect_package(self.archive, VERSION)

    def test_checks_setup_executables_and_subsystems(self):
        for name in ("savage-launcher.exe", "savage-update.exe", "savage-cli.exe"):
            (self.root / name).write_bytes(pe_stub(name))
        runtime = self.root / "runtime"
        runtime.mkdir()
        for name in manifest.LAUNCHER_DLLS:
            (runtime / name).write_bytes(pe_stub(name))
        manifest.inspect_launchers(self.root, runtime)
        for name in ("savage-launcher.exe", "savage-update.exe", "savage-cli.exe"):
            with self.subTest(test_build=name):
                (self.root / name).write_bytes(pe_stub(name).replace(b"-Production", b"-Testing"))
                with self.assertRaisesRegex(ValueError, "Produktionsbau"):
                    manifest.inspect_launchers(self.root, runtime)
                (self.root / name).write_bytes(pe_stub(name))
        (self.root / "savage-launcher.exe").write_bytes(pe_stub("savage-cli.exe"))
        with self.assertRaisesRegex(ValueError, "Subsystem"):
            manifest.inspect_launchers(self.root, runtime)

    def test_requires_native_launcher_libraries_and_offscreen_plugin(self):
        for name in ("savage-launcher.exe", "savage-update.exe", "savage-cli.exe"):
            (self.root / name).write_bytes(pe_stub(name))
        runtime = self.root / "runtime"
        runtime.mkdir()
        for name in manifest.LAUNCHER_DLLS:
            (runtime / name).write_bytes(pe_stub(name))
        crypto = runtime / "libcrypto-3-x64.dll"
        crypto.unlink()
        with self.assertRaisesRegex(ValueError, crypto.name):
            manifest.inspect_launchers(self.root, runtime)
        crypto.write_bytes(pe_stub(crypto.name, 0xAA64))
        with self.assertRaisesRegex(ValueError, "Prozessorarchitektur"):
            manifest.inspect_launchers(self.root, runtime)

        del self.files["plugins/platforms/qoffscreen.dll"]
        self.make_archive()
        with self.assertRaisesRegex(ValueError, "qoffscreen"):
            manifest.inspect_package(self.archive, VERSION)

    @unittest.skipUnless(shutil.which("openssl"), "OpenSSL für lokalen Signaturtest fehlt")
    def test_exact_signature_and_package_verification(self):
        self.make_archive()
        self.cli()
        key = self.root / "test-private.pem"
        pubkey = self.root / "test-public.txt"
        signature = self.output.with_suffix(".json.sig")

        def openssl(*arguments):
            return subprocess.check_output(["openssl", *map(str, arguments)], stderr=subprocess.PIPE, timeout=10)

        openssl("genpkey", "-algorithm", "Ed25519", "-out", key)
        public_der = openssl("pkey", "-in", key, "-pubout", "-outform", "DER")
        pubkey.write_bytes(base64.b64encode(public_der[-32:]) + b"\n")
        sig = openssl("pkeyutl", "-sign", "-inkey", key, "-rawin", "-in", self.output)
        signature.write_bytes(base64.b64encode(sig) + b"\n")
        verify = ("--verify", "--public-key", pubkey)
        self.cli(*verify)

        raw = self.output.read_bytes()
        self.output.write_bytes(raw + b" ")
        self.assertIn("Ed25519-Signatur", self.cli(*verify, succeeds=False).stderr)
        self.output.write_bytes(raw)
        self.make_archive(extra=[("added.txt", b"altered payload")])
        self.assertIn("passt nicht", self.cli(*verify, succeeds=False).stderr)


if __name__ == "__main__":
    unittest.main()
