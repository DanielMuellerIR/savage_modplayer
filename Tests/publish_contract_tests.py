"""Prüft Veröffentlichungsziele ohne Netzwerk, Push oder Accountzugriff."""
from pathlib import Path
import hashlib
import json
import os
import runpy
import shutil
import subprocess
import sys
import tempfile
import tarfile
import io
import unittest

ROOT = Path(__file__).resolve().parents[1]
COMMIT = "1" * 40


class PublishContractTests(unittest.TestCase):
    def test_release_paragraph_matches_only_the_exact_version(self):
        paragraph = runpy.run_path(str(ROOT / "scripts/release-paragraph.py"))["paragraph"]
        history = "Savage Mod Player 1.6.750 neu\n\nSavage Mod Player 1.6.75\nzweite Zeile\n\nAlt"
        self.assertEqual(paragraph(history, "1.6.75"), "Savage Mod Player 1.6.75\nzweite Zeile\n")
        self.assertEqual(paragraph(history, "1.6.7"), "")
        self.assertEqual(paragraph("", "1.6.75"), "")

    def test_existing_assets_are_never_replaced(self):
        missing = runpy.run_path(str(ROOT / "scripts/missing-release-assets.py"))["missing_assets"]
        with tempfile.TemporaryDirectory() as folder:
            package = Path(folder) / "player-windows-x64.zip"
            setup = Path(folder) / "player-windows-x64-setup.exe"
            package.write_bytes(b"published")
            asset = dict(name=package.name, state="uploaded",
                         digest="sha256:" + hashlib.sha256(package.read_bytes()).hexdigest())
            self.assertEqual(missing([asset], [package, setup]), [setup])
            package.write_bytes(b"rebuilt")
            with self.assertRaises(ValueError):
                missing([asset], [setup, package])
            del asset["digest"]
            with self.assertRaises(ValueError):
                missing([asset], [package])

    def run_publish(self, appimage=False, checksum=True, windows=False, repeat=False, **variables):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "build").mkdir()
            (root / "build/Savage Mod Player.dmg").touch()
            if windows:
                (root / "build/savage-mod-player-1.2.3-windows-x64-setup.exe").write_bytes(b"partial")
            if appimage:
                asset = root / "build/Savage-Mod-Player-1.2.3-x86_64.AppImage"
                asset.write_bytes(b"synthetic AppImage")
                if checksum:
                    asset.with_suffix(asset.suffix + ".sha256").write_text(
                        hashlib.sha256(asset.read_bytes()).hexdigest() + "  " + asset.name + "\n")
            for folder in ['scripts','linux','config']:
                (root/folder).mkdir()
            for file in ['scripts/missing-release-assets.py','scripts/linux-update-manifest.py','linux/update.py','linux/install.py','config/sparkle-public-key.txt']:
                shutil.copyfile(ROOT/file,root/file)
            archive=root/'build/savage-mod-player-1.2.3-linux-x86_64.tar.gz'
            with tarfile.open(archive,'w:gz') as tar:
                files=['savage-mod-player','savage-desktop-engine','VERSION','update-public-key.txt',
                       'update.py','install.py','AppIcon.png','savage-mod-player.desktop','savage-collection.xml','LICENSE','Swift-LICENSE.txt']
                for name in files:
                    data=b'fixture'
                    if name in ('savage-mod-player','savage-desktop-engine'): data=b'\x7fELF\x02\x01'+bytes(12)+b'\x3e\x00'
                    if name=='VERSION': data=b'1.2.3\n'
                    if name=='update-public-key.txt': data=(ROOT/'config/sparkle-public-key.txt').read_bytes()
                    member=tarfile.TarInfo('savage-mod-player-linux/'+name);member.size=len(data);tar.addfile(member,io.BytesIO(data))
            archive.with_suffix('.gz.sha256').write_text(hashlib.sha256(archive.read_bytes()).hexdigest()+'  '+archive.name+'\n')
            (root / "VERSION").write_text("1.2.3\n")
            (root / "build.py").write_text("")
            (root / "RELEASE_NOTES.md").write_text("Test release")
            (root / "savage-mod-player.html").touch()
            script = root / "publish.sh"
            script.write_text((ROOT / "publish_github.sh").read_text())
            binary = root / "bin"
            binary.mkdir()
            tool = "#!" + sys.executable + "\n" + '''
import hashlib, json, os, pathlib, sys
args=sys.argv[1:]
root=pathlib.Path(os.environ['FIXTURE'])
with (root/'calls.jsonl').open('a') as log:
 log.write(json.dumps([pathlib.Path(sys.argv[0]).name,*args])+'\\n')
if pathlib.Path(sys.argv[0]).name=='gh':
 files = root/'uploaded.json'
 if args[:2]==['release','upload'] and os.environ.get('FAIL_DISPATCH_ONCE'):
  paths = [pathlib.Path(name) for name in args[5:]]
  assets = [dict(name=path.name.replace(' ', '.'), state='uploaded',
                 digest='sha256:'+hashlib.sha256(path.read_bytes()).hexdigest()) for path in paths]
  files.write_text(json.dumps({'assets': assets}))
 if args[0]=='api':
  print(files.read_text() if files.exists() else os.environ['RELEASE_JSON'])
 if args[:2]==['workflow','run'] and os.environ.get('FAIL_DISPATCH_ONCE'):
  failed=root/'dispatch-failed'
  if not failed.exists():
   failed.touch()
   sys.exit(34)
 sys.exit(1 if args[:2]==['release','view'] and 'RELEASE_JSON' not in os.environ else 0)
if args[0]=='remote': print(os.environ.get('EFFECTIVE_URL','https://github.com/DanielMuellerIR/savage_modplayer.git'))
elif args[0]=='rev-parse': print(os.environ.get('LOCAL_TAG', '1'*40) if 'tags/' in args[1] else '1'*40)
elif args[0]=='symbolic-ref': print('refs/heads/main')
elif args[0]=='show-ref': sys.exit(0)
elif args[0]=='ls-remote': print(os.environ.get('REMOTE_TAG','1'*40)+'\\trefs/tags/v1.2.3^{}')
'''
            for name in ["git", "gh"]:
                file = binary / name
                file.write_text(tool)
                file.chmod(0o755)
            environment = os.environ.copy()
            environment.update(PATH=str(binary) + os.pathsep + environment["PATH"],
                               FIXTURE=str(root), GH_REPO="unrelated/project")
            environment.update(variables)
            def publish():
                return subprocess.run(["bash", str(script), "--release"], cwd=root,
                                      env=environment, capture_output=True, text=True, timeout=10)

            result = publish()
            if repeat:
                result = (result, publish())
            calls = [json.loads(line) for line in (root / "calls.jsonl").read_text().splitlines()]
            return result, calls

    def test_dispatch_is_retried_after_assets_have_already_been_uploaded(self):
        (first, retry), calls = self.run_publish(
            repeat=True, RELEASE_JSON=json.dumps({"assets": []}), FAIL_DISPATCH_ONCE="1")
        self.assertEqual(first.returncode, 34, first.stderr)
        self.assertEqual(retry.returncode, 0, retry.stderr)
        self.assertEqual(sum(args[:3] == ["gh", "release", "upload"] for args in calls), 1)
        self.assertEqual(sum(args[:4] == ["gh", "workflow", "run", "publish-appcast.yml"]
                             for args in calls), 2)

    def test_appending_assets_rebuilds_feeds_and_preserves_existing_dmg(self):
        image = dict(name="Savage.Mod.Player.dmg", state="uploaded",
                     digest="sha256:" + hashlib.sha256(b"").hexdigest())
        result, calls = self.run_publish(RELEASE_JSON=json.dumps({"assets": [image]}))
        self.assertEqual(result.returncode, 0, result.stderr)
        uploads = [args for args in calls if args[:3] == ["gh", "release", "upload"]]
        self.assertEqual(len(uploads), 1)
        self.assertNotIn("--clobber", uploads[0])
        self.assertNotIn("build/Savage Mod Player.dmg", uploads[0])
        self.assertIn("savage-mod-player.html", uploads[0])
        self.assertTrue(any(args[:4] == ["gh", "workflow", "run", "publish-appcast.yml"]
                            and "tag=v1.2.3" in args for args in calls))
        image["digest"] = "sha256:" + "0" * 64
        result, calls = self.run_publish(RELEASE_JSON=json.dumps({"assets": [image]}))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any(args[:3] == ["gh", "release", "upload"] for args in calls))

    def test_platform_feeds_select_complete_stable_versions_independently(self):
        select = runpy.run_path(str(ROOT / "scripts/select-update-releases.py"))["select_releases"]

        def release(version, assets):
            return dict(tag_name=f"v{version}", draft=False, prerelease=False,
                        assets=[{"name": name, "state": state} for name, state in assets])

        stable = release("1.9.4", [("Player.dmg", "uploaded"),
                                    ("savage-mod-player-1.9.4-linux-x86_64.tar.gz", "uploaded")])
        macos = release("1.10.0", [("Player.dmg", "uploaded")])
        incomplete = release("1.11.0", [("savage-mod-player-1.11.0-linux-x86_64.tar.gz", "new")])
        prerelease = release("2.0.0", [("New.dmg", "uploaded")])
        prerelease["prerelease"] = True
        windows = release("1.9.9", [("savage-mod-player-1.9.9-windows-x64" + suffix + checksum, "uploaded")
                                    for suffix in (".zip", "-setup.exe", "-sources.zip")
                                    for checksum in ("", ".sha256")])
        partial = release("1.11.0", [("savage-mod-player-1.11.0-windows-x64.zip", "uploaded"),
                                     ("savage-mod-player-1.11.0-windows-x64-setup.exe", "new")])
        self.assertEqual(select([[prerelease, incomplete, macos, partial], [stable, windows]]),
                         {"macos": "v1.10.0", "linux": "v1.9.4", "windows": "v1.9.9"})
        with self.assertRaises(ValueError):
            select([[stable, partial]])
        with self.assertRaises(ValueError):
            select([[macos]])

    def test_real_git_resolves_configured_destination_and_rejects_rewrite(self):
        git = shutil.which("git")
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            subprocess.run([git, "init", "-q", str(root)], check=True)
            for key, value in [("user.name", "Test"), ("user.email", "test@example.com"),
                               ("remote.github.url", "https://github.com/DanielMuellerIR/savage_modplayer.git")]:
                subprocess.run([git, "-C", str(root), "config", key, value], check=True)
            for name, content in {"VERSION": "1.2.3\n", "build.py": "", "savage-mod-player.html": ""}.items():
                (root / name).write_text(content)
            subprocess.run([git, "-C", str(root), "add", "VERSION", "build.py", "savage-mod-player.html"], check=True)
            subprocess.run([git, "-C", str(root), "commit", "-qm", "Fixture"], check=True)
            command = ["bash", str(ROOT / "publish_github.sh"), "--dry-run"]
            result = subprocess.run(command, cwd=root, capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("DRY-RUN: git push --no-follow-tags", result.stdout)
            subprocess.run([git, "-C", str(root), "config", "url.ssh://example.invalid/.pushInsteadOf",
                            "https://github.com/"], check=True)
            result = subprocess.run(command, cwd=root, capture_output=True, text=True, timeout=10)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("DRY-RUN: git push", result.stdout)

    def test_push_and_release_use_explicit_destination_and_refs(self):
        result, calls = self.run_publish()
        self.assertEqual(result.returncode, 0, result.stderr)
        pushes = [call for call in calls if call[:2] == ["git", "push"]]
        self.assertEqual(len(pushes), 2)
        for push in pushes:
            self.assertIn("--no-follow-tags", push)
            self.assertIn("https://github.com/DanielMuellerIR/savage_modplayer.git", push)
            self.assertNotIn("origin", push)
        self.assertIn("refs/heads/main:refs/heads/main", pushes[0])
        self.assertIn("refs/tags/v1.2.3:refs/tags/v1.2.3", pushes[1])
        gh = [call for call in calls if call[0] == "gh"]
        for call in gh:
            self.assertEqual(call[call.index("-R") + 1], "DanielMuellerIR/savage_modplayer")
        self.assertIn("--verify-tag", next(call for call in gh if call[1:3] == ["release", "create"]))

    def test_appimage_at_builder_default_is_uploaded_with_checksum(self):
        result, calls = self.run_publish(appimage=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        release = next(call for call in calls if call[:3] == ["gh", "release", "create"])
        asset = "build/Savage-Mod-Player-1.2.3-x86_64.AppImage"
        self.assertIn(asset, release)
        self.assertIn(asset + ".sha256", release)

    def test_partial_windows_package_aborts_before_push(self):
        result, calls = self.run_publish(windows=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Windows-Datei", result.stderr)
        self.assertFalse(any(call[:2] == ["git", "push"] for call in calls))

    def test_appimage_without_checksum_aborts_before_push(self):
        result, calls = self.run_publish(appimage=True, checksum=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any(call[:2] == ["git", "push"] for call in calls))

    def test_mismatched_local_or_remote_tag_aborts_before_push(self):
        for key in ["LOCAL_TAG", "REMOTE_TAG"]:
            with self.subTest(key=key):
                result, calls = self.run_publish(**{key: "2" * 40})
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(any(call[:2] == ["git", "push"] for call in calls))
                self.assertFalse(any(call[0] == "gh" for call in calls))

    def test_git_url_rewrite_cannot_redirect_push(self):
        result, calls = self.run_publish(EFFECTIVE_URL="ssh://other.invalid/project")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any(call[:2] == ["git", "push"] for call in calls))


if __name__ == "__main__":
    unittest.main()
