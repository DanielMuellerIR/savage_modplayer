"""Prüft die beiden JavaScript-Programme im gebauten Single-File-Player."""
from html.parser import HTMLParser
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class InlineScripts(HTMLParser):
    def __init__(self, html):
        super().__init__()
        self.scripts = []
        self.active = False
        self.feed(html)

    def handle_starttag(self, tag, attrs):
        if tag == "script":
            self.active = True
            self.scripts.append("")

    def handle_data(self, data):
        if self.active:
            self.scripts[-1] += data

    def handle_endtag(self, tag):
        if tag == "script":
            self.active = False


class WebBundleTests(unittest.TestCase):
    def test_shipped_player_includes_the_original_license(self):
        license_comment = b"\n<!--\n" + (ROOT / "LICENSE").read_bytes() + b"-->\n"
        with (ROOT / "savage-mod-player.html").open("rb") as html:
            html.seek(-len(license_comment), 2)
            self.assertEqual(html.read(), license_comment)

    def test_shipped_inline_program_and_worklet_parse(self):
        html = (ROOT / "savage-mod-player.html").read_text(encoding="utf-8")
        script, = InlineScripts(html).scripts
        self.assertNotIn("__savageDebug", script)
        self.assertNotIn("testDropAutoplay", script)

        prefix = "const WORKLET_SOURCE="
        self.assertTrue(script.startswith(prefix))
        serialized = script[len(prefix):]
        worklet, length = json.JSONDecoder().raw_decode(serialized)
        self.assertNotIn("<", serialized[:length])
        self.assertIn(r"\u003c", serialized[:length])
        bundler_spec = importlib.util.spec_from_file_location("web_build", ROOT / "build.py")
        bundler = importlib.util.module_from_spec(bundler_spec)
        bundler_spec.loader.exec_module(bundler)
        original = (ROOT / "mod-player-worklet.js").read_text(encoding="utf-8")
        self.assertEqual(worklet, bundler.minify_js(original))
        self.assertIn("registerProcessor(", worklet)
        subprocess.run(["node", "--check"], input=script, text=True, check=True)
        subprocess.run(["node", "--input-type=module", "--check"], input=worklet, text=True, check=True)
        with tempfile.TemporaryDirectory(prefix="savage-bundle-") as directory:
            bundled_worklet = Path(directory) / "worklet.js"
            bundled_worklet.write_text(worklet, encoding="utf-8")
            subprocess.run(
                ["node", str(ROOT / "Tests/js/worklet-timing.mjs"), str(bundled_worklet)],
                stdout=subprocess.DEVNULL, check=True,
            )


if __name__ == "__main__":
    unittest.main()
