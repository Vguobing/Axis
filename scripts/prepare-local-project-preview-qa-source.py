"""Stamp a new exact QA identity in a private unsigned source stage.

This is not a signer nor a provisioning tool.  It never opens an app or a
system container.  A new UUID/publisher pair is sealed into the future app;
the signed native manifest parser still requires that exact identity.
"""
from pathlib import Path
import os
import plistlib
import re
import stat
import sys
import uuid


PREFIX = "com.axis.qa.localProjectPreview."
UNCONFIGURED = PREFIX + "unconfigured"


def prepare(stage: Path, revision: str) -> None:
    if (
        stage.parent != Path("/private/tmp")
        or not re.fullmatch(r"axis-local-preview-unsigned\.[A-Za-z0-9]+", stage.name)
        or stage.resolve(strict=True) != stage
        or not re.fullmatch(r"[0-9a-f]{40}", revision)
    ):
        raise ValueError("exact private unsigned source stage required")
    st = stage.stat()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) != 0o700:
        raise ValueError("private stage required")
    runner = stage / "source/apps/axis_client/macos/Runner"
    publisher = runner / "AxisLocalProjectPreviewQAPublisher.swift"
    config = runner / "Configs/AppInfo.xcconfig"
    info = runner / "Info.plist"
    der_path = stage / "publisher-public.der"
    for path in [publisher, config, info, der_path]:
        if path.resolve(strict=True) != path or not path.is_file() or path.stat().st_nlink != 1:
            raise ValueError("regular source files required")
    outputs = [
        stage / "publisher-public.hex",
        stage / "source-revision",
        stage / "qa-bundle-id",
        runner / "LocalProjectPreviewQA.entitlements",
    ]
    if any(os.path.lexists(path) for path in outputs):
        raise ValueError("stage already configured")
    der = der_path.read_bytes()
    if len(der) != 44 or der[:12].hex() != "302a300506032b6570032100" or not any(der[12:]):
        raise ValueError("nonzero Ed25519 public key required")
    pub = der[12:].hex()
    key_text = publisher.read_text()
    config_text = config.read_text()
    info_value = plistlib.loads(info.read_bytes())
    if (
        key_text.count("0" * 64) != 1
        or key_text.count(UNCONFIGURED) != 1
        or config_text.count("PRODUCT_NAME = Axis\n") != 1
        or config_text.count("PRODUCT_BUNDLE_IDENTIFIER = com.axis.local.axisClient\n") != 1
        or info_value.get("AxisLocalProjectPreviewEnabled") is not False
        or "AxisLocalProjectPreviewQAEnabled" in info_value
    ):
        raise ValueError("unmodified product source templates required")
    qa_id = PREFIX + str(uuid.uuid4())
    # Only this private build copy receives the generated exact identity and
    # publisher. The ordinary source continues shipping zero trust.
    publisher.write_text(key_text.replace("0" * 64, pub).replace(UNCONFIGURED, qa_id))
    config.write_text(
        config_text.replace("PRODUCT_NAME = Axis\n", "PRODUCT_NAME = AxisLocalPreviewQA\n")
        .replace("PRODUCT_BUNDLE_IDENTIFIER = com.axis.local.axisClient\n", f"PRODUCT_BUNDLE_IDENTIFIER = {qa_id}\n")
    )
    info_value["AxisLocalProjectPreviewQAEnabled"] = True
    info_value["AxisSourceRevision"] = revision
    info_value["AxisLocalProjectPreviewEnabled"] = False
    info_value["CFBundleDisplayName"] = "天枢 · 独立文件预览验证"
    info.write_bytes(plistlib.dumps(info_value))
    for path, value in zip(outputs[:3], [pub, revision, qa_id]):
        with path.open("x") as f:
            f.write(value + "\n")
    with outputs[3].open("xb") as f:
        plistlib.dump({
            "com.apple.security.app-sandbox": True,
            "com.apple.security.files.user-selected.read-only": True,
            "com.apple.security.network.client": True,
        }, f)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(77)
    try:
        prepare(Path(sys.argv[1]), sys.argv[2])
    except (ValueError, OSError) as exc:
        print(f"QA source preparation denied: {exc}", file=sys.stderr)
        sys.exit(77)
