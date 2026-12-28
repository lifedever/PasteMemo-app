"""Exchange two unsigned app bundles without executing any uploaded code."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
from zipfile import ZipFile, ZIP_DEFLATED

ARCHES = ("arm64", "x86_64")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def validate(root, version):
    for arch in ARCHES:
        contents = root / f"PasteMemo-{arch}.app/Contents"
        info = plistlib.loads((contents / "Info.plist").read_bytes())
        for key, value in {"CFBundleIdentifier": "com.lifedever.pastememo",
                           "CFBundleExecutable": "PasteMemo",
                           "CFBundleShortVersionString": version}.items():
            require(info.get(key) == value, f"{arch}: wrong {key}")
        for name in ("PasteMemo", "pastememo-mcp"):
            binary = contents / "MacOS" / name
            require(os.access(binary, os.X_OK), f"Missing executable: {binary}")
            actual = subprocess.check_output(["lipo", "-archs", binary], text=True).strip()
            require(actual == arch, f"{binary}: unexpected architecture {actual}")
        resources = contents / "Resources"
        for name in ("AppIcon.icns", "Metadata.appintents/extract.actionsdata",
                     "PasteMemo_PasteMemo.bundle/Info.plist",
                     "PermissionFlow_PermissionFlow.bundle/Info.plist"):
            require((resources / name).stat().st_size, f"Empty {name}")
        for lang in Path("Sources/Localization").glob("*.lproj"):
            for strings in ("AppIntents.strings", "AppShortcuts.strings"):
                require((resources / lang.name / strings).is_file(), f"Missing {lang.name}/{strings}")


def pack(root, version, revision):
    validate(root, version)
    path = root / "unsigned.zip"
    with ZipFile(path, "x", compression=ZIP_DEFLATED) as archive:
        archive.writestr("source.json", json.dumps(dict(version=version, revision=revision)))
        for arch in ARCHES:
            for item in sorted((root / f"PasteMemo-{arch}.app").rglob("*")):
                require(not item.is_symlink(), f"Unexpected link: {item}")
                if item.is_file():
                    archive.write(item, item.relative_to(root))
    print(digest(path), path)


def unpack(path, version, revision, expected, root):
    require(digest(path) == expected, "SHA-256 mismatch")
    root.mkdir()
    with ZipFile(path) as archive:
        require(json.loads(archive.read("source.json")) == dict(version=version, revision=revision),
                "Wrong source revision or version")
        for item in archive.infolist():
            if item.filename == "source.json":
                continue
            parts = item.filename.split("/")
            require(parts[0] in {f"PasteMemo-{a}.app" for a in ARCHES}
                    and parts[1:2] == ["Contents"] and not {"", ".", ".."}.intersection(parts)
                    and stat.S_ISREG(item.external_attr >> 16), f"Invalid entry: {item.filename}")
            target = root.joinpath(*parts)
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(item) as src, target.open("xb") as dst:
                shutil.copyfileobj(src, dst)
            target.chmod(0o755 if item.external_attr >> 16 & 0o111 else 0o644)
    validate(root, version)


if __name__ == "__main__":
    mode, location, version, revision, *args = sys.argv[1:]
    if mode == "pack":
        require(subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == revision
                and not subprocess.check_output(["git", "status", "--porcelain"]), "Source changed")
        pack(Path(location), version, revision)
    elif mode == "unpack":
        unpack(Path(location), version, revision, args[0], Path(args[1]))
    else:
        sys.exit("Expected pack or unpack")
