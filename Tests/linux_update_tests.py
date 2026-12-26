"""Authentische Signaturen, unsichere Archive und fehlgeschlagene Versionswechsel."""
import base64
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'linux'))
import update
import install as installer


class UpdateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='savage-update-test-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.prefix = self.root / 'prefix'
        self.bundle = self.prefix / 'lib/savage-mod-player/1.0.0-fixture'
        self.bundle.mkdir(parents=True)
        self.current = self.bundle.parent / 'current'
        self.current.symlink_to(self.bundle.name)
        (self.bundle / 'VERSION').write_text('1.0.0\n')
        self.private = self.root / 'fixture.pem'
        subprocess.run(['openssl','genpkey','-algorithm','ED25519','-out',str(self.private)],check=True,capture_output=True)
        der = subprocess.check_output(['openssl','pkey','-in',str(self.private),'-pubout','-outform','DER'])
        self.public = base64.b64encode(der[-32:]) + b'\n'
        (self.bundle / 'update-public-key.txt').write_bytes(self.public)
        self.updater = update.Updater(self.bundle)
        self.patch = patch.object(update.platform, 'machine', return_value='x86_64')
        self.patch.start(); self.addCleanup(self.patch.stop)
        self.data = dict(schema=1,product='savage-mod-player',arch='x86_64',version='1.0.1',size=100,
            sha256='0'*64,notes='Synthetic release',
            url=f'https://github.com/{update.REPOSITORY}/releases/download/v1.0.1/savage-mod-player-1.0.1-linux-x86_64.tar.gz')

    def signed(self, value):
        raw = json.dumps(value).encode()
        (self.root / 'manifest').write_bytes(raw)
        signature = subprocess.check_output(['openssl','pkeyutl','-sign','-inkey',str(self.private),'-rawin','-in',str(self.root / 'manifest')])
        return raw, base64.b64encode(signature)

    def test_signature_tampering_wrong_product_and_invalid_metadata(self):
        raw, sig = self.signed(self.data)
        self.assertEqual(self.updater.verify_manifest(raw,sig),self.data)
        tar_manifest = dict(self.data, package="tar.gz")
        self.assertEqual(self.updater.verify_manifest(*self.signed(tar_manifest)), tar_manifest)
        for message,signature in [(raw+b' ',sig),(raw,b'invalid'),(raw,base64.b64encode(bytes(64)))]:
            with self.assertRaises(update.UpdateError): self.updater.verify_manifest(message,signature)
        for key,value in [('product','other'),('arch','aarch64'),('url','http://example.com'),('size',True),
                          ('size',2**40),('sha256','bad'),('version','1.2.3-rc'),('notes',[]),('schema',True),
                          ('package','zip'),('package',None)]:
            with self.subTest(key=key),self.assertRaises(update.UpdateError):
                self.updater.verify_manifest(*self.signed(dict(self.data,**{key:value})))
        with patch.object(self.updater,'fetch_manifest',return_value=self.data):
            self.assertEqual(self.updater.check(),self.data)
            (self.bundle/'VERSION').write_text('1.0.1\n')
            self.assertIsNone(self.updater.check())
            (self.bundle/'VERSION').write_text('2.0.0\n')
            self.assertIsNone(self.updater.check())

    def test_malformed_content_length_has_a_specific_error(self):
        for language, expected in [("de", "Ungültige Größenangabe"), ("en", "invalid Content-Length")]:
            with patch.dict(os.environ, {"SAVAGE_DESKTOP_LANGUAGE": language}):
                for value in ("unknown", "+7", "0_7", " 7", "７", ""):
                    with self.subTest(language=language, value=value):
                        response = io.BytesIO(b"fixture")
                        response.headers = {"Content-Length": value}
                        with patch.object(self.updater.opener, "open", return_value=response):
                            with self.assertRaisesRegex(update.UpdateError, expected):
                                self.updater.download(self.data["url"], self.root / "download", limit=20)
                        (self.root / "download").unlink()

    def test_digit_content_length_accepts_leading_zeros_and_bounds_large_values(self):
        for language, expected in [("de", "Update-Download ist zu groß"), ("en", "exceeds the size limit")]:
            with patch.dict(os.environ, {"SAVAGE_DESKTOP_LANGUAGE": language}):
                for value, message in [("0007", None), ("9" * 5000, expected)]:
                    with self.subTest(language=language, value=value[:12]):
                        destination = self.root / "download"
                        response = io.BytesIO(b"fixture")
                        response.headers = {"Content-Length": value}
                        with patch.object(self.updater.opener, "open", return_value=response):
                            if message is None:
                                self.assertEqual(self.updater.download(self.data["url"], destination, limit=20), 7)
                                self.assertEqual(destination.read_bytes(), b"fixture")
                            else:
                                with self.assertRaisesRegex(update.UpdateError, message):
                                    self.updater.download(self.data["url"], destination, limit=20)
                        destination.unlink()

    def archive(self, entries):
        file=self.root/'fixture.tar.gz'
        with tarfile.open(file,'w:gz') as tar:
            for name,data,kind in entries:
                member=tarfile.TarInfo(name);member.type=kind;member.size=len(data);member.mode=0o755;member.linkname='/outside'
                tar.addfile(member,io.BytesIO(data))
        return file

    def test_paths_links_devices_duplicates_and_sources_are_rejected(self):
        for name,kind in [('../outside',tarfile.REGTYPE),('/absolute',tarfile.REGTYPE),
                          ('savage-mod-player-linux/../../outside',tarfile.REGTYPE),
                          ('savage-mod-player-linux/link',tarfile.SYMTYPE),('savage-mod-player-linux/hard',tarfile.LNKTYPE),
                          ('savage-mod-player-linux/fifo',tarfile.FIFOTYPE),('savage-mod-player-linux/device',tarfile.CHRTYPE)]:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as target, self.assertRaises(update.UpdateError):
                self.updater.extract(self.archive([(name,b'',kind)]),Path(target))
        with tempfile.TemporaryDirectory() as target,self.assertRaises(update.UpdateError):
            self.updater.extract(self.archive([('savage-mod-player-linux/a',b'x',tarfile.REGTYPE)]*2),Path(target))
        for url in ['http://github.com/file','https://example.com/file','https://untrusted@github.com/file',
                    'https://github.com:444/file','file:///tmp/file']:
            with self.subTest(url=url),self.assertRaises(update.UpdateError): update.require_https(url)

    def test_inactive_installation_lock_cancellation_and_changed_offer(self):
        with patch.object(self.updater,'check',return_value=dict(self.data,sha256='1'*64)),self.assertRaises(update.UpdateError):
            self.updater.install(self.data)
        self.current.unlink()
        with self.assertRaises(update.UpdateError): self.updater.install(self.data)
        self.current.symlink_to(self.bundle.name)
        with installer.installation_lock(self.bundle.parent),self.assertRaises(update.UpdateError):
            self.updater.install(self.data)
        with patch.object(self.updater,'check',return_value=self.data),patch.object(self.updater,'download',side_effect=OSError('fixture')):
            with self.assertRaises(OSError): self.updater.install(self.data)
        with self.assertRaises(update.UpdateError): update.Updater(self.bundle,cancel=lambda:True).check_cancelled()
        self.assertEqual(self.current.resolve(),self.bundle)

    def package(self):
        source=self.root/'source';source.mkdir(exist_ok=True)
        for name in installer.FILES:
            (source/name).write_bytes(b'fixture')
        elf=b'\x7fELF\x02\x01'+bytes(12)+b'\x3e\x00'
        for name in ['savage-mod-player','savage-desktop-engine']: (source/name).write_bytes(elf)
        (source/'VERSION').write_text('1.0.1\n')
        (source/'update-public-key.txt').write_bytes(self.public)
        (source/'savage-mod-player.desktop').write_bytes((ROOT/'linux/savage-mod-player.desktop').read_bytes())
        (source/'install.py').write_bytes((ROOT/'linux/install.py').read_bytes())
        return source

    def test_authenticated_install_keeps_previous_and_rejects_changed_digest(self):
        source=self.package()
        (self.bundle/'install.py').write_bytes((ROOT/'linux/install.py').read_bytes())
        # Der neue Installer darf nicht aufgerufen werden: Die installierte
        # Version prüft und aktiviert das Paket.
        (source/'install.py').write_text('raise RuntimeError("new installer must not run")')
        (source/'future').mkdir()
        (source/'future/resource.txt').write_text('signed future resource')
        archive=self.root/'package.tar.gz'
        with tarfile.open(archive,'w:gz') as tar: tar.add(source,arcname='savage-mod-player-linux')
        data=dict(self.data,size=archive.stat().st_size,sha256=hashlib.sha256(archive.read_bytes()).hexdigest())
        def download(url,destination,limit):
            shutil.copyfile(archive,destination);return archive.stat().st_size
        with patch.object(self.updater,'check',return_value=data),patch.object(self.updater,'download',side_effect=download):
            with patch.dict(data,sha256='0'*64),self.assertRaises(update.UpdateError): self.updater.install(data)
            self.assertEqual(self.current.resolve(),self.bundle)
            original=importlib.util.module_from_spec
            def module(spec):
                result=original(spec)
                execute=spec.loader.exec_module
                def load(value):
                    execute(value);value.smoke=lambda source,cancelled:cancelled()
                spec.loader.exec_module=load
                return result
            with patch.object(update.importlib.util,'module_from_spec',side_effect=module):
                self.assertEqual(self.updater.install(data),'1.0.1')
        self.assertEqual((self.current/'VERSION').read_text(),'1.0.1\n')
        self.assertTrue(self.bundle.is_dir())
        self.assertEqual((self.current/'future/resource.txt').read_text(),'signed future resource')
        self.assertTrue((self.prefix/'bin/savage-mod-player').stat().st_mode & 0o111)

    def test_first_install_and_upgrade_failures_restore_files_and_modes(self):
        source=self.package()
        def fail(command,**values): raise subprocess.CalledProcessError(1,command)
        self.current.unlink()
        with patch.object(installer,'smoke'),patch.object(installer.shutil,'which',return_value='/fixture/tool'):
            with patch.object(installer.subprocess,'run',side_effect=fail),self.assertRaises(subprocess.CalledProcessError):
                installer.install(source,self.prefix)
            self.assertFalse((self.prefix/'bin/savage-mod-player').exists())
            self.assertFalse(self.current.is_symlink())
            with patch.object(installer.subprocess,'run',return_value=subprocess.CompletedProcess([],0)):
                installer.install(source,self.prefix)
            previous=self.current.resolve()
            launcher=self.prefix/'bin/savage-mod-player';before=launcher.read_bytes();mode=launcher.stat().st_mode
            desktop=self.prefix/'share/applications/savage-mod-player.desktop';desktop.write_text('custom entry')
            (source/'VERSION').write_text('1.0.2\n')
            with patch.object(installer.subprocess,'run',side_effect=fail),self.assertRaises(subprocess.CalledProcessError):
                installer.install(source,self.prefix)
            self.assertEqual(self.current.resolve(),previous)
            self.assertEqual(launcher.read_bytes(),before);self.assertEqual(launcher.stat().st_mode,mode)
            self.assertEqual(desktop.read_text(),'custom entry')

    def test_failure_after_pointer_swap_restores_previous_or_absent_installation(self):
        source=self.package()
        original=installer.os.replace
        launcher=self.prefix/'bin/savage-mod-player'
        def fail_launcher(source,destination):
            if Path(destination)==launcher: raise OSError('fixture after current switch')
            return original(source,destination)
        for previous in [self.bundle,None]:
            if self.current.is_symlink(): self.current.unlink()
            if previous: self.current.symlink_to(previous.name)
            with patch.object(installer,'smoke'),patch.object(installer.shutil,'which',return_value=None),patch.object(installer.os,'replace',side_effect=fail_launcher):
                with self.assertRaises(OSError): installer.install(source,self.prefix)
            self.assertFalse(launcher.exists())
            if previous: self.assertEqual(self.current.resolve(),previous)
            else: self.assertFalse(self.current.is_symlink())

    def test_error_localization_covers_updater_and_installer_messages(self):
        for module in (update, installer):
            self.assertEqual(module.detect_language({"SAVAGE_DESKTOP_LANGUAGE": "de", "LANG": "en_US.UTF-8"}), "de")
            self.assertEqual(module.detect_language({"SAVAGE_DESKTOP_LANGUAGE": "en", "LANG": "de_DE.UTF-8"}), "en")
            self.assertEqual(module.detect_language({"LANG": "de_DE.UTF-8"}), "de")
            self.assertEqual(module.detect_language({"LC_ALL": "en_US.UTF-8", "LANG": "de_DE.UTF-8"}), "en")
            self.assertEqual(module.detect_language({"LANG": "en_US.UTF-8", "LANGUAGE": "fr:de:en"}), "de")
            self.assertEqual(module.detect_language({"LANG": "de_DE.UTF-8", "LANGUAGE": "fr:C:de"}), "en")
            self.assertEqual(module.detect_language({"LANG": "de_DE.UTF-8", "LANGUAGE": "fr:es"}), "de")
            self.assertEqual(module.detect_language({"LC_ALL": "C", "LANGUAGE": "de:en"}), "en")
            self.assertEqual(module.detect_language({"LC_ALL": "POSIX", "LANGUAGE": "de:en"}), "en")
            self.assertEqual(module.detect_language({"LANG": "C.UTF-8", "LANGUAGE": "de:en"}), "en")
        for lang, expected_ver, expected_url, expected_pkg in [
            ("de", "Ungültige Update-Version.", "Unzulässige Updatequelle.", "Unvollständiges Paket: savage-mod-player"),
            ("en", "Invalid update version.", "The update source is not allowed.", "Incomplete package: savage-mod-player"),
        ]:
            with patch.dict(os.environ, {"SAVAGE_DESKTOP_LANGUAGE": lang}):
                with self.assertRaises(update.UpdateError) as ver_err:
                    update.version("bad")
                self.assertEqual(str(ver_err.exception), expected_ver)
                with self.assertRaises(update.UpdateError) as url_err:
                    update.require_https("http://example.com")
                self.assertEqual(str(url_err.exception), expected_url)
                empty_check = self.root / f"empty-check-{lang}"
                empty_check.mkdir()
                with self.assertRaises(ValueError) as pkg_err:
                    installer.package_files(empty_check)
                self.assertEqual(str(pkg_err.exception), expected_pkg)
        # Verify updater.install propagates localized errors from install.py
        incomplete = self.root / "incomplete-pkg"
        incomplete.mkdir()
        (incomplete / "VERSION").write_text("1.0.1\n")
        (incomplete / "update-public-key.txt").write_bytes(self.public)
        (self.bundle / "install.py").write_bytes((ROOT / "linux/install.py").read_bytes())
        archive = self.root / "incomplete.tar.gz"
        with tarfile.open(archive, "w:gz") as tar:
            tar.add(incomplete, arcname="savage-mod-player-linux")
        data = dict(self.data, size=archive.stat().st_size, sha256=hashlib.sha256(archive.read_bytes()).hexdigest())
        def copy_archive(url, destination, limit):
            shutil.copyfile(archive, destination)
            return archive.stat().st_size
        for lang, expected_detail in [
            ("de", "Unvollständiges Paket: savage-mod-player"),
            ("en", "Incomplete package: savage-mod-player"),
        ]:
            with patch.dict(os.environ, {"SAVAGE_DESKTOP_LANGUAGE": lang}), \
                 patch.object(self.updater, "check", return_value=data), \
                 patch.object(self.updater, "download", side_effect=copy_archive):
                with self.assertRaises(ValueError) as install_err:
                    self.updater.install(data)
                self.assertEqual(str(install_err.exception), expected_detail)
        empty = self.root / "empty-source"
        empty.mkdir()
        for lang, expected_prefix, expected_detail in [
            ("en_US.UTF-8", "Installation failed:", "Incomplete package: savage-mod-player"),
            ("de_DE.UTF-8", "Installation fehlgeschlagen:", "Unvollständiges Paket: savage-mod-player"),
        ]:
            env = {k: v for k, v in os.environ.items() if k not in ("SAVAGE_DESKTOP_LANGUAGE", "LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG")}
            env["LANG"] = lang
            result = subprocess.run(
                [sys.executable, str(ROOT / "linux/install.py"), str(empty), "--prefix", str(self.prefix)],
                capture_output=True, text=True, env=env, timeout=10,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(expected_prefix, result.stderr)
            self.assertIn(expected_detail, result.stderr)
        # Verify localized --help in install.py and unknown option in shell installers
        for lang, expected_help, expected_unknown in [
            ("de_DE.UTF-8", "Installationspräfix", "Unbekannte Option: --invalid-flag"),
            ("en_US.UTF-8", "Installation prefix", "Unknown option: --invalid-flag"),
        ]:
            env = {k: v for k, v in os.environ.items() if k not in ("SAVAGE_DESKTOP_LANGUAGE", "LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG")}
            env["LANG"] = lang
            help_res = subprocess.run([sys.executable, str(ROOT / "linux/install.py"), "--help"], capture_output=True, text=True, env=env, timeout=10)
            self.assertEqual(help_res.returncode, 0)
            self.assertIn(expected_help, help_res.stdout)
            for script in ("linux/install.sh", "linux/install-gui.sh"):
                bad_res = subprocess.run(["bash", str(ROOT / script), "--invalid-flag"], capture_output=True, text=True, env=env, timeout=10)
                self.assertEqual(bad_res.returncode, 2)
                self.assertIn(expected_unknown, bad_res.stderr)
        # Verify GNU LANGUAGE precedence, whitespace trimming, multi-line handling, and real glob-safety
        gnu_env = {k: v for k, v in os.environ.items() if k not in ("SAVAGE_DESKTOP_LANGUAGE", "LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG")}
        gnu_env["LANG"] = "en_US.UTF-8"
        gnu_env["LANGUAGE"] = "fr\n: de : en "
        for script in ("linux/install.sh", "linux/install-gui.sh"):
            gnu_res = subprocess.run(["bash", str(ROOT / script), "--invalid-flag"], capture_output=True, text=True, env=gnu_env, timeout=10)
            self.assertEqual(gnu_res.returncode, 2)
            self.assertIn("Unbekannte Option: --invalid-flag", gnu_res.stderr)
        glob_dir = self.root / "glob-trap"
        glob_dir.mkdir()
        (glob_dir / "en").write_text("")
        glob_env = dict(gnu_env, LANGUAGE="*:de")
        glob_res = subprocess.run(
            ["bash", "-c", f'source "{ROOT / "linux/locale-lib.sh"}" && is_german'],
            cwd=glob_dir, capture_output=True, text=True, env=glob_env, timeout=10,
        )
        self.assertEqual(glob_res.returncode, 0, "Glob * darf nicht zur Datei 'en' expandieren")
        c_env = dict(gnu_env, LC_ALL="C")
        for script in ("linux/install.sh", "linux/install-gui.sh"):
            c_res = subprocess.run(["bash", str(ROOT / script), "--invalid-flag"], capture_output=True, text=True, env=c_env, timeout=10)
            self.assertEqual(c_res.returncode, 2)
            self.assertIn("Unknown option: --invalid-flag", c_res.stderr)
        # Verify linux/install.sh --help works from subdirectories (linux/ and outside) in DE and EN
        for lang, expected_help in [
            ("de_DE.UTF-8", "Installiert savage-cli samt Desktop-Eintrag"),
            ("en_US.UTF-8", "Installs savage-cli and its Linux desktop entry"),
        ]:
            help_env = {k: v for k, v in os.environ.items() if k not in ("SAVAGE_DESKTOP_LANGUAGE", "LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG")}
            help_env["LANG"] = lang
            for cwd, script_arg in [(ROOT / "linux", "install.sh"), (self.root, str(ROOT / "linux/install.sh"))]:
                help_res = subprocess.run(["bash", script_arg, "--help"], cwd=cwd, capture_output=True, text=True, env=help_env, timeout=10)
                self.assertEqual(help_res.returncode, 0, help_res.stderr)
                self.assertIn(expected_help, help_res.stdout)
                self.assertNotIn("#!/bin/bash", help_res.stdout)
        # Verify update.py translates malformed or incomplete JSON offer errors in both languages
        for lang, expected_msg in [
            ("de", "Ungültiges Updateangebot."),
            ("en", "Invalid update offer."),
        ]:
            env = {k: v for k, v in os.environ.items() if k not in ("SAVAGE_DESKTOP_LANGUAGE", "LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG")}
            env["SAVAGE_DESKTOP_LANGUAGE"] = lang
            for bad_offer in ("{broken", "{}", json.dumps({"version": "1.6.99"}), json.dumps({"version": "xyz", "sha256": "xyz"})):
                res = subprocess.run(
                    [sys.executable, str(ROOT / "linux/update.py"), "--bundle", str(self.bundle), "--action", "install"],
                    input=bad_offer, capture_output=True, text=True, env=env, timeout=10,
                )
                self.assertEqual(res.returncode, 1)
                payload = json.loads(res.stdout.strip())
                self.assertEqual(payload, {"event": "error", "message": expected_msg})
        # Verify optional notes_de validation in verify_manifest and deduplication in check output
        with_de = dict(self.data, notes_de="Deutsche Hinweise")
        self.assertEqual(self.updater.verify_manifest(*self.signed(with_de))["notes_de"], "Deutsche Hinweise")
        with self.assertRaises(update.UpdateError):
            self.updater.verify_manifest(*self.signed(dict(self.data, notes_de=123)))
        for lang, expected_notes in [("de", "Deutsche Hinweise"), ("en", "Synthetic release")]:
            with patch.dict(os.environ, {"SAVAGE_DESKTOP_LANGUAGE": lang}), \
                 patch("signal.signal"), \
                 patch.object(update.Updater, "check", return_value=dict(with_de)), \
                 patch.object(sys, "argv", ["update.py", "--bundle", str(self.bundle), "--action", "check"]), \
                 patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(update.main(), 0)
                payload = json.loads(out.getvalue().strip())
                self.assertEqual(payload["event"], "offer")
                self.assertEqual(payload["offer"]["notes"], expected_notes)
                self.assertNotIn("notes_de", payload["offer"])
        # Verify scripts/linux-update-manifest.py handles --notes-de and --verify
        pkg_dir = self.root / "manifest-pkg" / "savage-mod-player-linux"
        pkg_dir.mkdir(parents=True)
        for name in installer.FILES:
            p = pkg_dir / name
            if name == "VERSION":
                p.write_text("1.6.99\n")
            elif name == "update-public-key.txt":
                p.write_bytes((ROOT / "config/sparkle-public-key.txt").read_bytes())
            elif name in ("savage-mod-player", "savage-desktop-engine"):
                p.write_bytes(b"\x7fELF\x02\x01" + b"\x00" * 12 + b"\x3e\x00" + b"\x00" * 16)
            else:
                p.write_text("x")
        pkg_tar = self.root / "savage-mod-player-1.6.99-linux-x86_64.tar.gz"
        with tarfile.open(pkg_tar, "w:gz") as tar:
            tar.add(pkg_dir, arcname="savage-mod-player-linux")
        notes_en = self.root / "notes.en.txt"
        notes_de = self.root / "notes.de.txt"
        notes_en.write_text("English release notes\n")
        notes_de.write_text("Deutsche Versionshinweise\n")
        manifest_out = self.root / "stable.json"
        gen_res = subprocess.run(
            [sys.executable, str(ROOT / "scripts/linux-update-manifest.py"),
             str(pkg_tar), str(manifest_out), "--notes", str(notes_en),
             "--notes-de", str(notes_de), "--version", "1.6.99"],
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(gen_res.returncode, 0, gen_res.stderr)
        manifest_doc = json.loads(manifest_out.read_text())
        self.assertEqual(manifest_doc["notes"], "English release notes\n")
        self.assertEqual(manifest_doc["notes_de"], "Deutsche Versionshinweise\n")
        # Sign raw bytes produced by script so signature matches exact bytes
        manifest_sig_res = subprocess.run(
            ["openssl", "pkeyutl", "-sign", "-inkey", str(self.private), "-rawin", "-in", str(manifest_out)],
            capture_output=True, check=True, timeout=10,
        )
        sig_out = manifest_out.with_suffix(".json.sig")
        sig_out.write_bytes(base64.b64encode(manifest_sig_res.stdout))
        verify_code = (
            "import pathlib, sys, importlib.util; "
            f"spec = importlib.util.spec_from_file_location('m', {str(ROOT / 'scripts/linux-update-manifest.py')!r}); "
            "m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m); "
            f"orig = m.verify_signature; m.verify_signature = lambda r, s, _k: orig(r, s, pathlib.Path({str(self.bundle / 'update-public-key.txt')!r})); "
            f"sys.argv = ['m', {str(pkg_tar)!r}, {str(manifest_out)!r}, '--notes', {str(notes_en)!r}, '--notes-de', {str(notes_de)!r}, '--version', '1.6.99', '--verify']; "
            "m.main()"
        )
        ver_res = subprocess.run([sys.executable, "-c", verify_code], capture_output=True, text=True, timeout=10)
        self.assertEqual(ver_res.returncode, 0, ver_res.stderr)


if __name__=='__main__': unittest.main(verbosity=2)
