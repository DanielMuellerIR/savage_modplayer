"""Update-Signaturen und Release-Auswahl ohne Netzwerk oder Schlüsselbund prüfen."""
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class FeedSignatureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = tempfile.TemporaryDirectory(prefix="savage-sparkle-")
        cls.folder = Path(cls.work.name)
        cls.verifier = cls.folder / "verify-feed"
        subprocess.run(["swiftc", str(ROOT / "scripts/verify-sparkle-feed.swift"),
                        "-o", str(cls.verifier)], check=True, capture_output=True)
        # Schlüssel bleiben im Speicher; nur öffentlicher Teil und Signaturen
        # werden als Testdaten geschrieben. Kein Zugriff auf Produktionskeys.
        fixture = cls.folder / "fixture.swift"
        fixture.write_text(r'''
import CryptoKit
import Foundation
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let key = Curve25519.Signing.PrivateKey()
let archive = Data("Synthetic update archive".utf8)
let archiveSignature = try key.signature(for: archive).base64EncodedString()
let xml = Data("""
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><title>Version 1.6.32</title><enclosure length="\(archive.count)" sparkle:edSignature="\(archiveSignature)" /></item></channel></rss>
""".utf8)
let block = "<!-- sparkle-signatures:\nedSignature: \(try key.signature(for: xml).base64EncodedString())\nlength: \(xml.count)\n-->\n"
try (xml + Data(block.utf8)).write(to: root.appendingPathComponent("appcast.xml"))
try archive.write(to: root.appendingPathComponent("update.dmg"))
let plist = ["SUPublicEDKey": key.publicKey.rawRepresentation.base64EncodedString()]
try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    .write(to: root.appendingPathComponent("Info.plist"))
''')
        subprocess.run(["swift", str(fixture), str(cls.folder)], check=True,
                       capture_output=True)
        cls.feed = (cls.folder / "appcast.xml").read_bytes()
        cls.archive = (cls.folder / "update.dmg").read_bytes()
        cls.plist = (cls.folder / "Info.plist").read_bytes()

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def check(self, feed=None, archive=None, plist=None):
        (self.folder / "appcast.xml").write_bytes(self.feed if feed is None else feed)
        (self.folder / "update.dmg").write_bytes(self.archive if archive is None else archive)
        (self.folder / "Info.plist").write_bytes(self.plist if plist is None else plist)
        return subprocess.run([str(self.verifier), str(self.folder / "appcast.xml"),
                               str(self.folder / "Info.plist"), str(self.folder / "update.dmg")],
                              capture_output=True, timeout=10)

    def test_signed_feed_and_archive(self):
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_changed_release_notes_are_rejected(self):
        self.assertNotEqual(self.check(feed=self.feed.replace(b"Version", b"Changed")).returncode, 0)

    def test_archive_with_same_length_but_different_content_is_rejected(self):
        self.assertNotEqual(self.check(archive=b"X" + self.archive[1:]).returncode, 0)

    def test_truncated_archive_is_rejected(self):
        self.assertNotEqual(self.check(archive=self.archive[:-1]).returncode, 0)

    def test_wrong_bundle_key_is_rejected(self):
        wrong = plistlib.dumps({"SUPublicEDKey": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="})
        self.assertNotEqual(self.check(plist=wrong).returncode, 0)

    def test_unsigned_feed_is_rejected(self):
        self.assertNotEqual(self.check(feed=self.feed.split(b"<!-- sparkle-signatures:")[0]).returncode, 0)

    def test_wrong_signed_length_is_rejected(self):
        changed = re.sub(rb"length: [0-9]+", b"length: 1", self.feed)
        self.assertNotEqual(self.check(feed=changed).returncode, 0)

    def test_trailing_unsigned_content_is_rejected(self):
        self.assertNotEqual(self.check(feed=self.feed + b"<item>unsigned</item>").returncode, 0)


class ReleaseSelectionTests(unittest.TestCase):
    def run_selection(self, *, draft=False, prerelease=False, tag="v1.6.32", linux=True, windows=True, sources=True):
        workflow = (ROOT / ".github/workflows/publish-appcast.yml").read_text()
        step = workflow.split("- name: Select current stable releases by platform\n", 1)[1].split("\n      - name:", 1)[0]
        body = step.split("        run: |\n", 1)[1]
        script = "\n".join(line[10:] for line in body.splitlines())
        releases = [
            [{"tag_name": "v1.6.33", "draft": False, "prerelease": False,
              "assets": [{"name": "Savage.dmg", "state": "uploaded"}]},
             {"tag_name": "v1.6.34", "draft": False, "prerelease": True,
              "assets": [{"name": "Savage.dmg", "state": "uploaded"}]}],
            [{"tag_name": "v1.6.32", "draft": False, "prerelease": False,
              "assets": [{"name": "savage-mod-player-1.6.32-linux-x86_64.tar.gz", "state": "uploaded"}] if linux else []}],
        ]
        if windows:
            releases[1].append({"tag_name": "v1.6.31", "draft": False, "prerelease": False,
                                "assets": [{"name": "savage-mod-player-1.6.31-windows-x64" + suffix + checksum,
                                            "state": "uploaded"} for suffix in (".zip", "-setup.exe", "-sources.zip")
                                           if sources or suffix != "-sources.zip" for checksum in ("", ".sha256")]})
        with tempfile.TemporaryDirectory(prefix="savage-release-selection-") as temporary:
            folder = Path(temporary)
            gh = folder / "gh"
            gh.write_text('#!/bin/bash\ncase "$1" in\n'
                          'release) printf "%s\\n" "$STATE" ;;\n'
                          'api) [[ $3 == --paginate && $4 == --slurp ]] && printf "%s\\n" "$RELEASE_PAGES" ;;\n'
                          '*) exit 2 ;;\nesac\n')
            gh.chmod(0o755)
            (folder / "scripts").symlink_to(ROOT / "scripts")
            github_env = folder / "github.env"
            env = os.environ.copy()
            env.update(PATH=str(folder) + os.pathsep + env["PATH"], RELEASE_TAG=tag,
                       GITHUB_REPOSITORY="example/savage", GITHUB_ENV=str(github_env),
                       RELEASE_PAGES=json.dumps(releases),
                       STATE=f"{str(draft).lower()}\t{str(prerelease).lower()}")
            result = subprocess.run(["bash", "-c", script], cwd=folder, env=env, capture_output=True, timeout=10)
            return result, github_env.read_text().splitlines() if github_env.exists() else []

    def test_latest_stable_is_chosen_independently_per_platform(self):
        result, environment = self.run_selection()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(environment, ["MACOS_TAG=v1.6.33", "LINUX_TAG=v1.6.32", "WINDOWS_TAG=v1.6.31"])

    def test_draft_is_rejected(self):
        result, environment = self.run_selection(draft=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(environment, [])

    def test_prerelease_is_rejected(self):
        result, environment = self.run_selection(prerelease=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(environment, [])

    def test_missing_platform_is_rejected(self):
        result, environment = self.run_selection(linux=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(environment, [])

    def test_missing_windows_release_does_not_replace_pages(self):
        result, environment = self.run_selection(windows=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(environment, [])

    def test_incomplete_windows_release_does_not_replace_pages(self):
        result, environment = self.run_selection(sources=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(environment, [])

    def test_invalid_tag_is_rejected(self):
        result, environment = self.run_selection(tag="main")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(environment, [])


if __name__ == "__main__":
    unittest.main()
