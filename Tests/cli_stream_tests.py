"""CLI-Vertrag für Unicode-Pfade, Sprache und binäre PCM-Umleitungen.

Aufruf mit dem absoluten Pfad zu savage-cli oder savage-cli.exe. Die Datei
braucht weder ein Audiogerät noch bestehende Moduldateien.
"""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from cli_contract_tests import _locale_env, _minimal_mod


class CLIStreamTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name) / "Tracker Ä 日本語"
        self.folder.mkdir()
        self.module = self.folder / "Grüße #10%.mod"
        self.module.write_bytes(_minimal_mod())

    def run_cli(self, *args, locale="de_DE.UTF-8"):
        completed = subprocess.run(
            [str(self.binary), *map(str, args)],
            cwd=self.folder, capture_output=True, timeout=15, env=_locale_env(locale),
        )
        self.assertEqual(completed.returncode, 0, completed.stderr.decode("utf-8", "replace"))
        return completed

    def test_oversized_input_is_rejected_before_parsing(self):
        with self.module.open("r+b") as output:
            output.truncate(64 * 1024 * 1024 + 1)
        for option in ("--info", "--play"):
            result = subprocess.run([self.binary, self.module, option], capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 1)
            self.assertIn(b"64 MiB", result.stderr)

    def test_analysis_and_listing_keep_unicode_paths_and_text(self):
        analysis = self.run_cli(self.module.name, "--info")
        self.assertIn("Kanäle:".encode(), analysis.stdout)
        analysis_en = self.run_cli(self.module, "--info", locale="en_US.UTF-8")
        self.assertIn(b"Channels:", analysis_en.stdout)

        listed = self.run_cli("--list", self.folder, "--quiet")
        paths = listed.stdout.decode("utf-8").splitlines()
        self.assertEqual(len(paths), 1)
        self.assertEqual(Path(paths[0]).resolve(), self.module.resolve())

    def test_pcm_pipe_matches_the_wav_payload_byte_for_byte(self):
        out_file = self.folder / "Überprüfung 日本語.wav"
        args = (self.module, "--seconds", "0.5", "--rate", "96000", "--quiet")
        rendered = self.run_cli(*args, "--out", out_file.name)
        self.assertEqual(rendered.stdout.decode("utf-8").splitlines(), [out_file.name])

        wav = out_file.read_bytes()
        self.assertEqual(wav[:4], b"RIFF")
        self.assertEqual(wav[36:40], b"data")
        payload = wav[44:]
        self.assertTrue(0x0A in payload, "Das PCM muss ein für den Textmodus relevantes Byte enthalten.")
        streamed = self.run_cli(*args, "--stdout")
        self.assertEqual(len(streamed.stdout), len(payload))
        self.assertTrue(streamed.stdout == payload, "PCM-Stream und WAV-Nutzdaten unterscheiden sich.")
        self.assertEqual(streamed.stderr, b"")

    def test_early_pipe_close_is_a_successful_exit(self):
        args = [str(self.binary), str(self.module), "--seconds", "30", "--stdout", "--quiet"]
        with subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process, ThreadPoolExecutor() as reader:
            try:
                first_bytes = reader.submit(process.stdout.read, 128).result(timeout=15)
                self.assertEqual(len(first_bytes), 128)
                process.stdout.close()
                code = process.wait(timeout=15)
                self.assertEqual(code, 0, process.stderr.read().decode("utf-8", "replace"))
            finally:
                if process.poll() is None:
                    process.kill()


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Aufruf: python3 Tests/cli_stream_tests.py PFAD_ZU_SAVAGE_CLI")
    CLIStreamTests.binary = Path(sys.argv.pop(1)).resolve(strict=True)
    unittest.main()
