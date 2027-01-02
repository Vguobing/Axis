"""Prepare a new provider-signing QA identity, never sign/build/launch.

Only two Swift files from an exact Git commit enter the fresh private stage.
The compiled source identity, signed plist, and future entitlement group must
agree. This preparation does not prove Apple provisioning or Keychain access.
"""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import uuid

SOURCES = ("AxisProviderSigningQA.swift", "AxisProviderSigningQACandidate.swift")
SOURCE_DIR = "services/host/native"
PREFIX = "com.axis.qa.providerSigning."
STAMPS = {
    'private static let bundle="com.axis.qa.providerSigning.unconfigured"': "bundle",
    'private static let preparedTeam="UNCONFIGURED"': "team",
    'private static let preparedRevision="UNCONFIGURED_REVISION"': "revision",
}


def prepare(parent: Path, revision: str, team: str, sources: dict[str, bytes]) -> Path:
    if not re.fullmatch(r"[0-9a-f]{40}", revision) or not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise ValueError("exact commit and ten-character team required")
    if set(sources) != set(SOURCES) or any(not isinstance(v, bytes) or not 1 <= len(v) <= 128 * 1024 for v in sources.values()):
        raise ValueError("exact two source templates required")
    if parent.resolve(strict=True) != parent or not parent.is_dir():
        raise ValueError("canonical stage parent required")
    # Only system private temporary root or its owner-private immediate child.
    root = Path("/private/tmp")
    if parent != root:
        st = parent.stat()
        if parent.parent != root or st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) != 0o700:
            raise ValueError("private stage parent required")
    candidate = sources[SOURCES[1]].decode("utf-8")
    if any(candidate.count(stamp) != 1 for stamp in STAMPS):
        raise ValueError("unconfigured candidate template required")
    bundle = PREFIX + str(uuid.uuid4())
    group = team + "." + bundle
    values = {"bundle": bundle, "team": team, "revision": revision}
    for stamp, key in STAMPS.items():
        candidate = candidate.replace(stamp, stamp.split('="')[0] + '="' + values[key] + '"')
    files = {
        SOURCES[0]: sources[SOURCES[0]],
        SOURCES[1]: candidate.encode("utf-8"),
        "Info.plist": plistlib.dumps({
            "CFBundleIdentifier": bundle,
            "CFBundleExecutable": "AxisProviderSigningQA",
            "CFBundleName": "AxisProviderSigningQA",
            "CFBundleDisplayName": "天枢 · 独立钥匙串验证",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "12.0",
            "AxisProviderSigningQAEnabled": True,
            "AxisProviderSigningQATeamID": team,
            "AxisSourceRevision": revision,
        }),
        "Candidate.entitlements": plistlib.dumps({
            "com.apple.application-identifier": group,
            "keychain-access-groups": [group],
            "com.apple.developer.team-identifier": team,
            "com.apple.security.app-sandbox": True,
        }),
    }
    receipt = {
        "schema": "axis/provider-signing-qa-source/v1",
        "status": "source-only-not-signed-or-built",
        "sourceRevision": revision, "bundleId": bundle,
        "teamId": team, "accessGroup": group,
        "templateSHA256": {k: hashlib.sha256(v).hexdigest() for k, v in sources.items()},
        "preparedSHA256": {k: hashlib.sha256(v).hexdigest() for k, v in files.items()},
    }
    # Every call allocates a new private directory; no existing location is
    # reused even if a previous attempt was partial. Receipt written last.
    stage = Path(tempfile.mkdtemp(prefix="axis-provider-signing-qa-source.", dir=parent))
    for name, data in [*files.items(), ("source-receipt.json", (json.dumps(receipt, indent=2, sort_keys=True) + "\n").encode())]:
        fd = os.open(stage / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
    fd = os.open(stage, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)
    return stage


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: prepare-provider-signing-qa-source.py EXACT_COMMIT TEAM_ID", file=sys.stderr)
        return 77
    revision, team = sys.argv[1:]
    try:
        if not re.fullmatch(r"[0-9a-f]{40}", revision) or not re.fullmatch(r"[A-Z0-9]{10}", team):
            raise ValueError("exact commit and ten-character team required")
        repo = Path(__file__).resolve().parents[1]
        def git(*args: str) -> bytes:
            return subprocess.check_output(["git", "-C", str(repo), *args], stderr=subprocess.DEVNULL)
        if git("rev-parse", "--verify", revision + "^{commit}").decode().strip() != revision:
            raise ValueError("not an exact commit")
        sources = {name: git("show", f"{revision}:{SOURCE_DIR}/{name}") for name in SOURCES}
        stage = prepare(Path("/private/tmp"), revision, team, sources)
        print(f"QA_SOURCE_STAGE={stage}")
        print("SOURCE_ONLY; no build, signature, profile, launch or Keychain access")
        return 0
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
        print("QA source preparation denied: " + str(exc), file=sys.stderr)
        return 77


if __name__ == "__main__":
    sys.exit(main())
