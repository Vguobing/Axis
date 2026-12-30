#!/usr/bin/env python3
"""Read staged parent version before helper creation. No Git/build/sign/install.

Optional source fields come only from the parent plist after verification of
its existing code seal. A valid-looking field in an unsigned fixture is not
sealed evidence. This checker does not itself authorize a release.
"""
import json
import plistlib
import re
import subprocess
import sys
from xml.parsers.expat import ExpatError
from pathlib import Path


class VersionError(ValueError):
    pass


class UniqueDict(dict):
    def __setitem__(self, key, value):
        if key in self:
            raise VersionError("duplicate metadata key")
        super().__setitem__(key, value)


def unique_pairs(pairs):
    result = UniqueDict()
    for key, value in pairs:
        result[key] = value
    return result


def invalid_constant(_):
    raise VersionError("invalid JSON constant")


def bounded_file(path):
    if path.is_symlink() or not path.is_file():
        raise VersionError("metadata is not a regular file")
    with path.open("rb") as f:
        data = f.read(1024 * 1024 + 1)
    if not data or len(data) > 1024 * 1024:
        raise VersionError("invalid metadata size")
    return data


def verify_parent_seal(app):
    try:
        return subprocess.run(
            ["/usr/bin/codesign", "--verify", "--strict", str(app)],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            timeout=30, check=False,
        ).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def parent_metadata(app, host_package, verify_seal=verify_parent_seal):
    info_path = app / "Contents" / "Info.plist"
    snapshot = bounded_file(info_path)
    info = plistlib.loads(snapshot, dict_type=UniqueDict)
    host = json.loads(bounded_file(host_package), object_pairs_hook=unique_pairs, parse_constant=invalid_constant)
    if not isinstance(info, dict) or not isinstance(host, dict):
        raise VersionError("invalid metadata object")

    version = info.get("CFBundleShortVersionString")
    build = info.get("CFBundleVersion")
    match = re.fullmatch(r"0\.0\.([1-9][0-9]{0,8})", version) if isinstance(version, str) else None
    if not match or not isinstance(build, str) or build != match[1]:
        raise VersionError("parent bundle must use canonical 0.0.N / N")
    if host.get("version") != version:
        raise VersionError("host package version does not match staged parent")

    metadata = {"CFBundleShortVersionString": version, "CFBundleVersion": build}
    optional = {}
    revision = info.get("AxisSourceRevision")
    if isinstance(revision, str) and re.fullmatch(r"[0-9a-f]{40}", revision):
        optional["AxisSourceRevision"] = revision
    channel = info.get("AxisBuildChannel")
    if isinstance(channel, str) and channel in ("local-development", "preview", "stable"):
        optional["AxisBuildChannel"] = channel

    if optional:
        sealed = verify_seal(app)
        # Guard against a changed parent snapshot during seal verification,
        # including mandatory version fields. This is not an adversarial
        # same-user concurrent packaging lock.
        if bounded_file(info_path) != snapshot:
            raise VersionError("parent bundle metadata changed during verification")
        if sealed:
            metadata.update(optional)
    return metadata


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: host-helper-version.py STAGED_APP HOST_PACKAGE")
    try:
        app, package = map(Path, sys.argv[1:])
        print(json.dumps(parent_metadata(app, package), separators=(",", ":")))
    except (OSError, ValueError, TypeError, plistlib.InvalidFileException, OverflowError, ExpatError):
        # Fixed diagnostic; do not output arbitrary plist or JSON data.
        raise SystemExit("Host helper version preflight failed: staged parent metadata or host package version is invalid")


if __name__ == "__main__":
    main()
