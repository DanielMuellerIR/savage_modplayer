"""Befehlsreihenfolge und Scan-Ablösung am echten Desktop-Engineprozess."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

from mpris_contract_tests import silent_mod


class DesktopLoadRaceTests(unittest.TestCase):
    def test_preference_burst_is_ordered_and_persisted_at_eof(self):
        from desktop_engine_tests import BINARY
        self.assertTrue(BINARY.is_file(), str(BINARY))
        with tempfile.TemporaryDirectory(prefix="savage-command-order-") as temp:
            root = Path(temp)
            widths = list(range(300, 420))
            commands = "".join(
                json.dumps({"command": "option", "text": "sidebarWidth", "setting": width}) + "\n"
                for width in widths
            )
            result = subprocess.run(
                [str(BINARY)], input=commands, capture_output=True, text=True,
                env=dict(os.environ, SAVAGE_DESKTOP_DATA=str(root)), timeout=15, check=True,
            )
            events = [json.loads(line) for line in result.stdout.splitlines()]
            self.assertEqual([event["sidebarWidth"] for event in events if event["event"] == "preferences"], widths)
            self.assertEqual(json.loads((root / "preferences.json").read_text())["sidebarWidth"], widths[-1])
            restarted = subprocess.run(
                [str(BINARY)], input="", capture_output=True, text=True,
                env=dict(os.environ, SAVAGE_DESKTOP_DATA=str(root)), timeout=15, check=True,
            )
            ready = next(event for event in map(json.loads, restarted.stdout.splitlines()) if event["event"] == "ready")
            self.assertEqual(ready["preferences"]["sidebarWidth"], widths[-1])

    def test_eof_cancels_a_blocked_scan(self):
        from desktop_engine_tests import Engine
        with tempfile.TemporaryDirectory(prefix="savage-scan-eof-") as temp:
            root = Path(temp)
            source = root / "source.mod"
            source.write_bytes(silent_mod())
            engine = Engine(root, environment={"SAVAGE_DESKTOP_TEST_SCAN_GATE": str(root)})
            try:
                self.assertTrue(engine.ready.get("testScanGate"), "Debug-Build mit Scanbarriere erforderlich")
                engine.send("open", paths=[str(source)])
                engine.wait("testScanWaiting")
                engine.send("option", text="sidebarWidth", setting=480)
                stdout, stderr = engine.process.communicate(timeout=5)
                self.assertEqual(engine.process.returncode, 0, stderr.decode(errors="replace"))
                events = [json.loads(line) for line in (engine.buffer + stdout).splitlines()]
                self.assertNotIn("module", [event["event"] for event in events])
                self.assertEqual(json.loads((engine.data / "preferences.json").read_text())["sidebarWidth"], 480)
            finally:
                engine.close()

    def test_new_open_cancels_old_scan_and_discards_its_files(self):
        from desktop_engine_tests import Engine
        with tempfile.TemporaryDirectory(prefix="savage-scan-switch-") as temporary:
            root = Path(temporary)
            gate = root / "gate"
            gate.mkdir()
            older = gate / "source.mod"
            newer = root / "new.mod"
            for source in (older, newer):
                source.write_bytes(silent_mod())
            engine = Engine(root, environment={"SAVAGE_DESKTOP_TEST_SCAN_GATE": str(gate)})
            try:
                engine.send("open", paths=[str(older)], autoPlay=False)
                waiting = engine.wait("testScanWaiting")
                abandoned = Path(waiting["folder"])
                self.assertTrue(any(abandoned.iterdir()))
                engine.send("open", paths=[str(newer)], autoPlay=False)
                engine.wait("testScanReturned", timeout=5)
                engine.wait("module")
                library = engine.wait("library", lambda v: bool(v["currentID"]))
                self.assertEqual([track["name"] for track in library["tracks"]], ["new.mod"])
                deadline = time.monotonic() + 2
                while abandoned.exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertFalse(abandoned.exists())
            finally:
                engine.close()

    def test_stop_and_pause_supersede_inflight_track_loads(self):
        from desktop_engine_tests import Engine
        for navigation, cancellation in (("load", "stop"), ("next", "pause")):
            with self.subTest(navigation=navigation, cancellation=cancellation), tempfile.TemporaryDirectory(
                prefix="savage-track-cancel-"
            ) as temporary:
                root = Path(temporary)
                initial = root / "initial.mod"
                delayed = root / "load.mod"
                for source in (initial, delayed):
                    source.write_bytes(silent_mod())
                engine = Engine(root, environment={"SAVAGE_DESKTOP_TEST_LOAD_GATE": str(root)})
                try:
                    self.assertTrue(engine.ready.get("testLoadGate"), "Debug-Build mit Ladebarriere erforderlich")
                    engine.send("open", paths=[str(initial), str(delayed)], autoPlay=False)
                    active = engine.wait("module")["sourceID"]
                    library = engine.wait("library", lambda v: v["currentID"] == active)
                    delayed_id = next(track["id"] for track in library["tracks"] if track["name"] == delayed.name)
                    if navigation == "load":
                        engine.send("load", text=delayed_id)
                    else:
                        engine.send("next")
                    engine.wait("testLoadWaiting")
                    engine.send(cancellation)
                    engine.send("option", text="sidebarWidth", setting=480)
                    engine.wait("preferences", lambda v: v.get("sidebarWidth") == 480, timeout=5)
                    engine.wait("testLoadReturned", timeout=5)
                    engine.send("playlistSave", text="after-cancellation")
                    library = engine.wait("library", lambda v: any(p["name"] == "after-cancellation" for p in v["playlists"]))
                    self.assertEqual(library["currentID"], active)
                    self.assertFalse(any(event["event"] == "module" for event in engine.events))
                finally:
                    engine.close()

    @unittest.skipUnless(sys.platform.startswith("linux"), "Echte Audioausgabe wird im Linux-Job geprüft")
    def test_result_selection_supersedes_delayed_open(self):
        from desktop_engine_tests import BINARY, Engine
        if not BINARY.is_file():
            self.skipTest("savage-desktop-engine fehlt")
        with tempfile.TemporaryDirectory(prefix="savage-load-race-") as temp:
            root = Path(temp)
            gate = root / "gate"
            gate.mkdir()
            delayed = gate / "source.mod"
            delayed.write_bytes(silent_mod())
            tracks = [root / f"track-{i}.mod" for i in range(3)]
            for track in tracks:
                track.write_bytes(silent_mod())
            engine = Engine(root, environment={"SAVAGE_DESKTOP_TEST_SCAN_GATE": str(gate)})
            try:
                self.assertTrue(engine.ready.get("testScanGate"), "Debug-Build mit Scanbarriere erforderlich")
                engine.send("option", text="loop", setting="track")
                engine.wait("preferences", lambda v: v.get("loop") == "track")
                engine.send("open", paths=[str(t) for t in tracks], autoPlay=False)
                engine.wait("module")
                library = engine.wait("library", lambda v: len(v["tracks"]) == 3 and bool(v["currentID"]))
                original_ids = [t["id"] for t in library["tracks"]]
                selected = original_ids[1:]
                engine.send("open", paths=[str(delayed)])
                engine.wait("testScanWaiting")
                engine.send("selection", ids=selected)
                engine.wait("module", lambda v: v["sourceID"] == selected[0])
                engine.wait("state", lambda v: v["playing"] and not v["paused"])
                engine.wait("testScanReturned", timeout=5)
                # Die gespeicherte Liste quittiert einen Auftrag nach Rückkehr des alten open.
                engine.send("playlistSave", text="after-scan")
                library = engine.wait("library", lambda v: any(p["name"] == "after-scan" for p in v["playlists"]))
                self.assertEqual([t["id"] for t in library["tracks"]], original_ids)
                self.assertEqual(library["selection"], selected)
                self.assertEqual(library["currentID"], selected[0])
                engine.send("next")
                engine.wait("module", lambda v: v["sourceID"] == selected[1])
                engine.send("previous")
                engine.wait("module", lambda v: v["sourceID"] == selected[0])
            finally:
                (gate / "release").touch()
                engine.close()


if __name__ == "__main__":
    unittest.main()
