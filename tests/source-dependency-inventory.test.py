import importlib.util
import json
from pathlib import Path
import unittest
import tempfile

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('inventory', ROOT/'scripts/source-dependency-inventory.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class InventoryTests(unittest.TestCase):
    def test_current_repository_source_inventory(self):
        data = module.inventory()
        self.assertEqual(data, module.inventory())
        self.assertFalse(data['release_ready'])
        self.assertEqual(data['node_host']['declared_npm_dependencies'], [])
        self.assertTrue(data['dart']['packages'])
        self.assertTrue(all(p['license_spdx'] is None and p['artifact_inclusion']=='unverified' for p in data['dart']['packages']))
        self.assertTrue(any(p['source']=='pub.dev' and len(p['lock_sha256'])==64 for p in data['dart']['packages']))
        self.assertTrue(any(p['source']=='flutter_sdk' and p['lock_sha256'] is None for p in data['dart']['packages']))
        self.assertNotIn(str(ROOT), json.dumps(data))

    def test_unrecognized_hosted_url_and_duplicate(self):
        text = (ROOT/'apps/axis_client/pubspec.lock').read_text()
        for bad in (text.replace('https://pub.dev','https://example.invalid',1),
                    text.replace('    source: hosted','    source: git',1),
                    text.replace('    source: hosted','    source: hosted\n    source: hosted',1),
                    text.replace('packages:', 'packages:\n  async:\n    dependency: transitive\n    description: flutter\n    source: sdk\n    version: "0.0.0"',1),
                    text.replace('    description:', '    description: &alias',1)):
            with self.subTest(bad=bad[:100]), self.assertRaises(ValueError):
                module.parse_pub_lock(bad)

    def test_known_license_text_not_inferred_from_header(self):
        axis = (ROOT/'LICENSE').read_bytes()
        orca = (ROOT/'apps/axis_client/assets/licenses/ORCA-MIT.txt').read_bytes()
        self.assertEqual(module.license_declaration(axis, module.AXIS_MIT_SHA), 'MIT')
        self.assertEqual(module.license_declaration(orca, module.ORCA_MIT_SHA), 'MIT')
        self.assertIsNone(module.license_declaration(b'MIT License\nChanged obligations\n', module.AXIS_MIT_SHA))
        self.assertIsNone(module.license_declaration(orca, module.AXIS_MIT_SHA))
        self.assertIsNone(module.license_declaration(axis + b'\nExtra', module.AXIS_MIT_SHA))

    def test_direct_manifest_drift_is_refused(self):
        text = (ROOT/'apps/axis_client/pubspec.yaml').read_text()
        packages = module.parse_pub_lock((ROOT/'apps/axis_client/pubspec.lock').read_text())['packages']
        self.assertIn('full_graph_unverified', module.validate_direct_manifest(text, packages))
        for bad in (text.replace('  crypto:', '  renamed:'),
                    text.replace('  crypto: ^3.0.8','  crypto: ^4.0.0'),
                    text.replace('  crypto: ^3.0.8','  crypto: ^3.0.8\n  crypto: ^3.0.8'),
                    text.replace('  crypto: ^3.0.8','  crypto: any'),
                    text.replace('  crypto: ^3.0.8','  crypto: ^3.0.9'),
                    text + '\ndependency_overrides:\n  crypto: ^4.0.0\n',
                    text + '\n"dependency_overrides": {}\n',
                    text + '\nworkspace: []\n',
                    text + '\nresolution: workspace\n',
                    text + '\n<<: *unknown\n'):
            with self.assertRaises(ValueError):
                module.validate_direct_manifest(bad, packages)

    def test_separate_local_override_refused_without_reading(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root/'apps/axis_client').mkdir(parents=True)
            (root/'apps/axis_client/pubspec_overrides.yaml').write_text('unread local content')
            with self.assertRaises(ValueError):
                module.inventory(root)

    def test_host_new_dependency_needs_review(self):
        data = json.loads((ROOT/'services/host/package.json').read_text())
        data['dependencies'] = {'new-dep':'1.0.0'}
        with self.assertRaises(ValueError):
            module.parse_host(json.dumps(data))
        with self.assertRaises(ValueError):
            module.parse_host('{"name":"axis-local-host","name":"axis-local-host"}')


if __name__ == '__main__':
    unittest.main()
