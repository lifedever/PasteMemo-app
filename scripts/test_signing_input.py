import importlib.util
import json
from pathlib import Path
import plistlib
import stat
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile, ZipInfo

spec = importlib.util.spec_from_file_location("signing", Path(__file__).with_name("signing-input.py"))
signing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(signing)


class SigningInputTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.archive = self.root / "unsigned.zip"
        self.output = self.root / "verified"
        self.version = "1.21.2-beta.1"
        self.revision = "a" * 40
        with ZipFile(self.archive, "w") as z:
            z.writestr("source.json", json.dumps(dict(version=self.version, revision=self.revision)))

    def unpack(self):
        signing.unpack(self.archive, self.version, self.revision, signing.digest(self.archive), self.output)

    def test_wrong_digest(self):
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            signing.unpack(self.archive, self.version, self.revision, "0" * 64, self.output)
        self.assertFalse(self.output.exists())

    def test_other_revision(self):
        self.revision = "b" * 40
        with self.assertRaisesRegex(ValueError, "revision"):
            self.unpack()

    def test_other_version(self):
        self.version = "1.21.2"
        with self.assertRaisesRegex(ValueError, "version"):
            self.unpack()

    def test_parent_path(self):
        with ZipFile(self.archive, "a") as z:
            entry = ZipInfo("PasteMemo-arm64.app/Contents/../../../escape")
            entry.external_attr = (stat.S_IFREG | 0o644) << 16
            z.writestr(entry, b"")
        with self.assertRaisesRegex(ValueError, "Invalid entry"):
            self.unpack()
        self.assertFalse((self.root / "escape").exists())

    def test_symbolic_link(self):
        with ZipFile(self.archive, "a") as z:
            entry = ZipInfo("PasteMemo-arm64.app/Contents/link")
            entry.external_attr = (stat.S_IFLNK | 0o777) << 16
            z.writestr(entry, "/tmp")
        with self.assertRaisesRegex(ValueError, "Invalid entry"):
            self.unpack()

    def fixture(self):
        for arch in signing.ARCHES:
            contents = self.root / f"PasteMemo-{arch}.app/Contents"
            binaries = contents / "MacOS"
            binaries.mkdir(parents=True)
            (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
                CFBundleIdentifier="com.lifedever.pastememo", CFBundleExecutable="PasteMemo",
                CFBundleShortVersionString=self.version)))
            for name in ("PasteMemo", "pastememo-mcp"):
                (binaries / name).write_text(arch)
                (binaries / name).chmod(0o755)
            files = ["AppIcon.icns", "Metadata.appintents/extract.actionsdata",
                     "PasteMemo_PasteMemo.bundle/Info.plist", "PermissionFlow_PermissionFlow.bundle/Info.plist"]
            for lang in Path("Sources/Localization").glob("*.lproj"):
                files.extend([lang.name + "/AppIntents.strings", lang.name + "/AppShortcuts.strings"])
            for name in files:
                f = contents / "Resources" / name
                f.parent.mkdir(parents=True, exist_ok=True)
                f.write_bytes(b"mock")
        mock = patch.object(signing.subprocess, "check_output", side_effect=lambda cmd, **kw: cmd[-1].read_text())
        mock.start()
        self.addCleanup(mock.stop)

    def test_round_trip(self):
        self.fixture()
        self.archive.unlink()
        signing.pack(self.root, self.version, self.revision)
        self.unpack()

    def test_swapped_architecture(self):
        self.fixture()
        (self.root / "PasteMemo-x86_64.app/Contents/MacOS/pastememo-mcp").write_text("arm64")
        with self.assertRaisesRegex(ValueError, "architecture"):
            signing.validate(self.root, self.version)

    def test_wrong_bundle_version(self):
        self.fixture()
        with self.assertRaisesRegex(ValueError, "CFBundleShortVersionString"):
            signing.validate(self.root, "1.21.2")

    def test_missing_resources(self):
        self.fixture()
        (self.root / "PasteMemo-arm64.app/Contents/Resources/Metadata.appintents/extract.actionsdata").unlink()
        with self.assertRaises(FileNotFoundError):
            signing.validate(self.root, self.version)
