"""Small synthetic tests of the evidence reader. No app exports or memory measurements."""
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

from CLISmoke import sample_png

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import verify_release as release  # noqa: E402


class ReleaseVerifierTests(unittest.TestCase):
    def test_memory_limits_and_skips(self):
        with tempfile.TemporaryDirectory() as temp:
            log = Path(temp) / "test.log"
            marker = "Test eightKExportStaysWithinBudget() passed after 1s."
            def record(peak):
                return f"export 8192 resident_peak_bytes=1 footprint_peak_bytes={peak} wall=1s\n"
            log.write_text(record(release.BUDGET) + marker)
            self.assertEqual(release.memory(log)["footprint_peak_bytes"], release.BUDGET)
            for invalid in [record(release.BUDGET + 1) + marker, record(1), marker, record(1) * 2 + marker]:
                log.write_text(invalid)
                with self.assertRaises(ValueError):
                    release.memory(log)

    def test_fixture_comparison(self):
        cli = release.ROOT / "build/core/material-lab"
        with tempfile.TemporaryDirectory() as temp:
            mac, ios = Path(temp) / "mac", Path(temp) / "ios"
            mac.mkdir()
            ios.mkdir()
            source = ios / "source.png"
            sample_png(source)
            # Stand-ins exercise the reader on 16x16 maps from the cached CLI.
            for preset in release.PRESETS:
                path = mac / (preset + ".pbrmaterial")
                release.run(cli, "--input", source, "--preset", preset, "--output", path)
                ios_path = ios / path.name
                shutil.copytree(path, ios_path)
                for bundle, metadata in [(path, {"origin": "Imported file"}),
                                         (ios_path, {"capture_mode": "file", "working_image": {"crop": "perspective_corrected_quad"}})]:
                    manifest = bundle / "manifest.json"
                    record = json.loads(manifest.read_bytes())
                    record["source"].update(metadata)
                    manifest.write_text(json.dumps(record))
            self.assertEqual(len(release.parity(cli, ios, mac, size=16)["map_sha256"]), 3)
            with self.assertRaises(ValueError):
                release.parity(cli, ios, mac)
            manifest = path / "manifest.json"
            data = json.loads(manifest.read_bytes())
            data["source"]["sha256"] = "0" * 64
            manifest.write_text(json.dumps(data))
            with self.assertRaisesRegex(ValueError, "same source"):
                release.parity(cli, ios, mac, size=16)


if __name__ == "__main__":
    unittest.main()
