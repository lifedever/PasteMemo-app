"""Stage verified assets in a local site checkout. Never commit or publish."""
import hashlib
import json
import os
import tempfile
from pathlib import Path
import re
import shutil
import sys

BASE = "https://www.lifedever.com/PasteMemo/"
ARCHES = ("arm64", "x86_64")


def order(version):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9a-zA-Z.]+)?", version):
        raise ValueError("Invalid release version")
    core, _, pre = version.partition("-")
    return (tuple(map(int, core.split("."))), not pre,
            tuple((0, int(x)) if x.isdigit() else (1, x) for x in pre.split(".")))


def describe(path):
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(block)
    return {"size": path.stat().st_size, "sha256": digest.hexdigest()}


def stage(site, assets, meta):
    role = meta.get("distribution", "legacy")
    version = meta["version"]
    beta = "-" in version
    rank = order(version)
    if (role == "successor") != (rank[0][0] >= 2):
        raise ValueError("The first personal-team release is 2.0.0")
    old, new = site / "latest.json", site / "latest-v2.json"
    if role == "legacy":
        if new.exists():
            raise ValueError("Legacy feed is reserved for the migration bridge")
        folder = "beta/downloads" if beta else "downloads"
    elif role == "bridge" and not beta:
        folder = "downloads/bridge/" + version
    elif role == "successor" and new.exists():
        folder = ("beta/downloads/" if beta else "downloads/releases/") + version
    else:
        raise ValueError("Expected a stable bridge before successor releases")

    feed = new if role == "successor" else old
    prior = json.loads(feed.read_text())
    stable = order(prior["version"])
    if role == "successor" and not beta and stable[0][0] == 1 and version != "2.0.0":
        raise ValueError("The first personal-team stable release must be 2.0.0")
    if rank < stable:
        raise ValueError("Outdated feed version")
    if beta and "beta" in prior and rank < order(prior["beta"]["version"]):
        raise ValueError("Outdated beta version")
    if role == "bridge" and rank == order(prior["version"]) and not new.exists():
        raise ValueError("Bridge must upgrade the installed stable release")
    if role == "bridge" and "beta" in prior and rank <= order(prior["beta"]["version"]):
        raise ValueError("Bridge must supersede installed beta builds")
    record = {key: meta[key] for key in ("version", "notes_zh", "notes_en")}
    record.update(downloads={}, checksums={})
    copies = []
    for arch in ARCHES:
        name = f"PasteMemo-{version}-{arch}.dmg"
        src, dest = assets / name, site / folder / name
        info = describe(src)
        if not info["size"] or info != meta["checksums"][arch]:
            raise ValueError("Unexpected DMG size or digest: " + name)
        if dest.exists():
            if describe(dest) != info:
                raise ValueError("Already published with different bytes: " + name)
        else:
            copies.append((src, dest, info))
        url = BASE + folder + "/" + name
        record["downloads"][arch] = url
        record["checksums"][arch] = dict(info, url=url)

    if beta:
        record = dict(prior, beta=record)
    elif role != "bridge" and "beta" in prior and order(prior["beta"]["version"]) > rank:
        record["beta"] = prior["beta"]
    payload = json.dumps(record, ensure_ascii=False, indent=2) + "\n"
    outputs = [(feed, payload)]
    if role == "bridge":
        current = json.loads(new.read_text()) if new.exists() else None
        if not current or order(current["version"]) < rank:
            outputs.insert(0, (new, payload))
        # Static links must still work when the legacy JSON is unreachable.
        page = site / "migration/index.html"
        start, end = "<!-- bridge-start -->", "<!-- bridge-end -->"
        html = page.read_text()
        if html.count(start) != 1 or html.count(end) != 1 or html.index(start) >= html.index(end):
            raise ValueError("Missing migration download section")
        links = ["<ul>"]
        for arch, label in [("arm64", "Apple Silicon"), ("x86_64", "Intel")]:
            url = record["downloads"][arch]
            links.append(f'<li><a href="{url}">PasteMemo {version} · {label} (DMG)</a></li>')
        links.append("</ul>")
        content = "\n    ".join([html.split(start)[0] + start, *links, end + html.split(end)[1]])
        outputs.insert(0, (page, content))
    for src, dest, info in copies:
        dest.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=dest.parent) as folder:
            staged = Path(folder) / dest.name
            shutil.copyfile(src, staged)
            if describe(staged) != info:
                raise ValueError("Copy verification failed: " + dest.name)
            os.link(staged, dest)
    for path, content in outputs:
        temp = path.with_suffix(path.suffix + ".tmp")
        temp.write_text(content)
        temp.replace(path)


if __name__ == "__main__":
    site, assets, metadata = map(Path, sys.argv[1:])
    stage(site, assets, json.loads(metadata.read_text()))
