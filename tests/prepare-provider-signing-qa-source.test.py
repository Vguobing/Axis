import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/prepare-provider-signing-qa-source.py"
SPEC = importlib.util.spec_from_file_location("prepare", SCRIPT)
M = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(M)
ROOT = SCRIPT.parents[1]
REV = "a" * 40
TEAM = "FAKETEAM01"


class Preparation(unittest.TestCase):
    def setUp(self):
        self.sources = {
            name: (ROOT / "services/host/native" / name).read_bytes() for name in M.SOURCES
        }
        self.tmp = tempfile.TemporaryDirectory(dir="/private/tmp", prefix="axis-provider-signing-qa-test.")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_fresh_exact_identity_and_group(self):
        a = M.prepare(self.root, REV, TEAM, self.sources)
        b = M.prepare(self.root, REV, TEAM, self.sources)
        self.assertNotEqual(a, b)
        for path in [a, b]:
            receipt = json.loads((path / "source-receipt.json").read_bytes())
            bundle = receipt["bundleId"]
            self.assertRegex(bundle, r"^com\.axis\.qa\.providerSigning\.[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$")
            self.assertEqual(receipt["accessGroup"], TEAM + "." + bundle)
            self.assertEqual(receipt["sourceRevision"], REV)
            self.assertEqual(receipt["status"], "source-only-not-signed-or-built")
            self.assertEqual(receipt["templateSHA256"], {
                key: hashlib.sha256(value).hexdigest() for key, value in self.sources.items()
            })
            self.assertEqual(receipt["preparedSHA256"], {
                file.name: hashlib.sha256(file.read_bytes()).hexdigest()
                for file in path.iterdir() if file.name != "source-receipt.json"
            })
            plist = plistlib.loads((path / "Info.plist").read_bytes())
            self.assertEqual(plist["CFBundleIdentifier"], bundle)
            self.assertEqual(plist["AxisProviderSigningQATeamID"], TEAM)
            self.assertEqual(plist["AxisSourceRevision"], REV)
            ent = plistlib.loads((path / "Candidate.entitlements").read_bytes())
            self.assertEqual(ent, {
                "com.apple.application-identifier": TEAM + "." + bundle,
                "keychain-access-groups": [TEAM + "." + bundle],
                "com.apple.developer.team-identifier": TEAM,
                "com.apple.security.app-sandbox": True,
            })
            candidate = (path / M.SOURCES[1]).read_text()
            self.assertIn('private static let bundle="' + bundle + '"', candidate)
            self.assertIn('private static let preparedTeam="' + TEAM + '"', candidate)
            self.assertIn('private static let preparedRevision="' + REV + '"', candidate)
            self.assertEqual(path.stat().st_mode & 0o777, 0o700)
            self.assertFalse(list(path.glob("*.app")))
            for file in path.iterdir():
                self.assertEqual(file.stat().st_mode & 0o777, 0o600)

    def test_bad_identity_source_inputs_denied_before_stage(self):
        for rev, team, sources in [
            ("main", TEAM, self.sources),
            (REV, "TEAM!", self.sources),
            (REV, TEAM, {**self.sources, "unrelated": b"x"}),
            (REV, TEAM, {**self.sources, M.SOURCES[1]: b"not the template"}),
        ]:
            with self.assertRaises(ValueError):
                M.prepare(self.root, rev, team, sources)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_nonprivate_stage_parent_denied(self):
        self.root.chmod(0o755)
        with self.assertRaises(ValueError):
            M.prepare(self.root, REV, TEAM, self.sources)
        self.assertEqual(list(self.root.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
