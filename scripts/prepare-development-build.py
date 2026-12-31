#!/usr/bin/env python3
"""Prepare an isolated fixed-revision source snapshot with local-development identity.

Never edits the checkout, tags, builds, signs, installs or releases. The stamp
is provenance of the prepared archive, not a cryptographic artifact guarantee.
"""
import argparse
import hashlib
import io
import json
import os
import plistlib
import re
import shutil
import subprocess
import tarfile
import tempfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parent.parent
PLISTS = [Path(f"apps/axis_client/{p}/Runner/Info.plist") for p in ("macos", "ios")]
CHANNEL = "local-development"


def revision_value(revision):
    if not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError("expected exact full lowercase commit SHA")
    return revision


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args])


def source_archive(repo, revision):
    revision_value(revision)
    if git(repo, "rev-parse", "--verify", revision + "^{commit}").decode().strip() != revision:
        raise ValueError("not the exact requested commit")
    return git(repo, "archive", "--format=tar", revision)


def extract_members(raw, dest):
    # Do not let tar links, special files or path traversal escape the new root.
    seen = set()
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as archive:
        for member in archive:
            p = PurePosixPath(member.name)
            if not p.parts or p.is_absolute() or ".." in p.parts or "." in p.parts:
                raise ValueError("unsafe archive path")
            if p in seen:
                raise ValueError("duplicate archive path")
            seen.add(p)
            out = dest.joinpath(*p.parts)
            if member.isdir():
                out.mkdir(parents=True, exist_ok=True)
            elif member.isfile():
                out.parent.mkdir(parents=True, exist_ok=True)
                with out.open("xb") as f:
                    shutil.copyfileobj(archive.extractfile(member), f)
                out.chmod(0o755 if member.mode & 0o111 else 0o644)
            else:
                raise ValueError("non-regular archive member")


def version_record(dest):
    text = (dest / "apps/axis_client/pubspec.yaml").read_text()
    matches = re.findall(r"^version:\s*(\S+)\s*$", text, re.M)
    if len(matches) != 1:
        raise ValueError("missing or duplicate client version")
    m = re.fullmatch(r"0\.0\.([1-9][0-9]{0,8})\+([1-9][0-9]{0,8})", matches[0])
    if not m or m[1] != m[2]:
        raise ValueError("version/build sequence mismatch")
    version = "0.0." + m[1]
    if json.loads((dest / "services/host/package.json").read_text()).get("version") != version:
        raise ValueError("host version mismatch")
    return version, m[1]


def prepare(repo, revision):
    raw = source_archive(repo, revision)
    stage = Path(tempfile.mkdtemp(prefix="axis-development-candidate-"))
    try:
        src = stage / "source"
        src.mkdir()
        extract_members(raw, src)
        version, build = version_record(src)
        changed = []
        for relative in PLISTS:
            path = src / relative
            before = path.read_bytes()
            info = plistlib.loads(before)
            if (info.get("CFBundleShortVersionString") != "$(FLUTTER_BUILD_NAME)"
                    or info.get("CFBundleVersion") != "$(FLUTTER_BUILD_NUMBER)"
                    or any(k in info for k in ("AxisSourceRevision", "AxisBuildChannel"))):
                raise ValueError("unexpected source plist identity")
            info.update(AxisSourceRevision=revision, AxisBuildChannel=CHANNEL)
            after = plistlib.dumps(info, sort_keys=False)
            path.write_bytes(after)
            changed.append({"file": str(relative), "baseSHA256": hashlib.sha256(before).hexdigest(),
                            "preparedSHA256": hashlib.sha256(after).hexdigest()})
        receipt = {"format": "axis-development-source-v1", "revision": revision,
                   "archiveSHA256": hashlib.sha256(raw).hexdigest(),
                   "version": version, "build": build, "channel": CHANNEL, "preparedPlists": changed,
                   "scope": "prepared source only; no built or signed artifact"}
        (stage / "source-receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
        return stage, receipt
    except BaseException:
        # Only the private temporary directory created in this invocation.
        shutil.rmtree(stage)
        raise


def validate_receipt(receipt):
    keys = {"format", "revision", "archiveSHA256", "version", "build",
            "channel", "preparedPlists", "scope"}
    if not isinstance(receipt, dict) or set(receipt) != keys:
        raise ValueError("receipt fields mismatch")
    if (receipt["format"] != "axis-development-source-v1"
            or receipt["channel"] != CHANNEL
            or receipt["scope"] != "prepared source only; no built or signed artifact"):
        raise ValueError("receipt format/channel mismatch")
    if not isinstance(receipt["revision"], str):
        raise ValueError("receipt revision type")
    revision_value(receipt["revision"])
    def ishex64(v):
        return isinstance(v, str) and re.fullmatch(r"[0-9a-f]{64}", v) is not None
    build = receipt["build"]
    if (not isinstance(build, str) or not re.fullmatch(r"[1-9][0-9]{0,8}", build)
            or receipt["version"] != "0.0." + build or not ishex64(receipt["archiveSHA256"])):
        raise ValueError("receipt version/build/archive digest mismatch")
    rows = receipt["preparedPlists"]
    if not isinstance(rows, list) or len(rows) != len(PLISTS):
        raise ValueError("receipt plist inventory mismatch")
    for row, relative in zip(rows, PLISTS):
        if (not isinstance(row, dict) or set(row) != {"file", "baseSHA256", "preparedSHA256"}
                or row["file"] != str(relative) or not ishex64(row["baseSHA256"])
                or not ishex64(row["preparedSHA256"]) or row["baseSHA256"] == row["preparedSHA256"]):
            raise ValueError("receipt plist identity mismatch")
    return receipt


def check_bundle(path, receipt):
    """Read-only metadata comparison. It does not authenticate bundle bytes."""
    validate_receipt(receipt)
    info = plistlib.loads(path.read_bytes())
    expected = {"AxisSourceRevision": receipt["revision"],
                "AxisBuildChannel": CHANNEL,
                "CFBundleShortVersionString": receipt["version"],
                "CFBundleVersion": receipt["build"]}
    if not isinstance(info, dict) or any(info.get(k) != v for k, v in expected.items()):
        raise ValueError("bundle development metadata mismatch")
    return True


def load_receipt(path):
    def unique(pairs):
        result = {}
        for k, v in pairs:
            if k in result:
                raise ValueError("duplicate receipt field")
            result[k] = v
        return result
    with path.open("rb") as f:
        data = f.read(8193)
    if len(data) > 8192:
        raise ValueError("receipt size exceeds limit")
    return validate_receipt(json.loads(data, object_pairs_hook=unique))


def main():
    p = argparse.ArgumentParser()
    group = p.add_mutually_exclusive_group(required=True)
    group.add_argument("--revision")
    group.add_argument("--check-bundle-plist", type=Path)
    p.add_argument("--receipt", type=Path)
    a = p.parse_args()
    if a.check_bundle_plist:
        if not a.receipt:
            p.error("--check-bundle-plist requires --receipt")
        check_bundle(a.check_bundle_plist, load_receipt(a.receipt))
        print("Development bundle metadata matches receipt; signature and artifact provenance NOT verified.")
        return
    if a.receipt:
        p.error("--receipt requires --check-bundle-plist")
    stage, receipt = prepare(ROOT, a.revision)
    print(f"Prepared only: {stage / 'source'}")
    print(f"Development candidate {receipt['version']}+{receipt['build']} · {receipt['revision'][:12]}")
    print(f"Receipt: {stage / 'source-receipt.json'}")
    print("Not built, signed, installed or released.")
if __name__ == "__main__":
    main()
