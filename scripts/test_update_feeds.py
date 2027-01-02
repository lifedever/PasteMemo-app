"""Offline release exercise. No Git, HTTP, signing, or user data."""
import json
from pathlib import Path
import tempfile
import unittest

from update_feeds import ARCHES, describe, stage


class FeedMigration(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.site = Path(temp.name)
        self.assets = self.site / "input"
        self.assets.mkdir()
        self.legacy = self.site / "latest.json"
        self.current = self.site / "latest-v2.json"
        self.help = self.site / "migration/index.html"
        self.help.parent.mkdir()
        self.help.write_text("instructions<!-- bridge-start -->empty<!-- bridge-end -->")
        self.legacy.write_text('{"version":"1.21.2","beta":{"version":"1.21.3-beta.2"}}')

    def publish(self, role, version, payload=b"test"):
        meta = dict(version=version, distribution=role, notes_zh="", notes_en="", checksums={})
        for arch in ARCHES:
            path = self.assets / f"PasteMemo-{version}-{arch}.dmg"
            path.write_bytes(payload + arch.encode())
            meta["checksums"][arch] = describe(path)
        stage(self.site, self.assets, meta)

    def test_maintenance_does_not_start_migration(self):
        self.publish("legacy", "1.21.3")
        self.publish("legacy", "1.21.4-beta.1")
        self.assertFalse(self.current.exists())
        with self.assertRaises(ValueError):
            self.publish("bridge", "2.0.0")
        with self.assertRaises(ValueError):
            self.publish("legacy", "2.0.0")
        with self.assertRaises(ValueError):
            self.publish("bridge", "1.21.3")
        self.publish("bridge", "1.21.4")
        with self.assertRaises(ValueError):
            self.publish("successor", "1.21.5")

    def test_first_personal_stable_is_exactly_2_0_0(self):
        self.publish("bridge", "1.21.4")
        self.publish("successor", "2.0.0-beta.1")
        before = self.current.read_bytes()
        with self.assertRaises(ValueError):
            self.publish("successor", "2.0.1")
        self.assertEqual(before, self.current.read_bytes())
        self.assertFalse((self.site / "downloads/releases").exists())
        self.publish("successor", "2.0.0")
        self.publish("successor", "2.0.1")
        self.assertEqual(json.loads(self.current.read_text())["version"], "2.0.1")

    def test_manual_download_survives_missing_feed(self):
        self.publish("bridge", "1.21.4")
        self.publish("successor", "2.0.0")
        self.publish("bridge", "1.21.5")
        self.publish("bridge", "1.21.5")
        downloads = json.loads(self.legacy.read_text())["downloads"]
        self.assertEqual(json.loads(self.current.read_text())["version"], "2.0.0")
        self.legacy.unlink()
        html = self.help.read_text()
        self.assertTrue(html.startswith("instructions"))
        self.assertNotIn("1.21.4", html)
        for url in downloads.values():
            self.assertEqual(html.count('href="' + url + '"'), 1)
            self.assertTrue((self.site / url.split("/PasteMemo/")[1]).is_file())

    def test_incomplete_help_template_leaves_feeds_untouched(self):
        self.help.write_text("no download section")
        before = self.legacy.read_bytes()
        with self.assertRaises(ValueError):
            self.publish("bridge", "1.21.4")
        self.assertEqual(before, self.legacy.read_bytes())
        self.assertFalse(self.current.exists())

    def test_bridge_stays_available(self):
        self.publish("bridge", "1.21.4")
        frozen = self.legacy.read_bytes()
        self.assertEqual(frozen, self.current.read_bytes())
        self.assertNotIn("beta", json.loads(frozen))
        self.publish("successor", "2.0.0")
        self.publish("successor", "2.0.1-beta.1")
        self.assertEqual(json.loads(self.current.read_text())["beta"]["version"], "2.0.1-beta.1")
        self.publish("successor", "2.0.1")
        self.publish("successor", "2.0.1")
        self.publish("bridge", "1.21.4")
        self.assertEqual(self.legacy.read_bytes(), frozen)
        self.assertEqual(json.loads(self.current.read_text())["version"], "2.0.1")
        self.assertNotIn("beta", json.loads(self.current.read_text()))
        for item in json.loads(frozen)["checksums"].values():
            path = self.site / item["url"].split("/PasteMemo/")[1]
            self.assertEqual(describe(path)["sha256"], item["sha256"])
        self.assertEqual(len(list(self.site.glob("downloads/releases/*/*.dmg"))), 4)
        self.assertFalse(list(self.site.rglob("PasteMemo-app-*.dmg")))

    def test_reject_changed_retry_or_wrong_channel(self):
        self.publish("legacy", "1.21.3")
        with self.assertRaises(ValueError):
            self.publish("successor", "2.0.0")
        self.publish("bridge", "1.21.4")
        frozen = self.legacy.read_bytes()
        with self.assertRaises(ValueError):
            self.publish("bridge", "1.21.4", b"changed")
        with self.assertRaises(ValueError):
            self.publish("legacy", "1.21.5")
        self.assertEqual(self.legacy.read_bytes(), frozen)
        self.assertEqual(self.current.read_bytes(), frozen)


if __name__ == "__main__":
    unittest.main()
