import importlib.util
import json
from pathlib import Path
import unittest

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

    def test_host_new_dependency_needs_review(self):
        data = json.loads((ROOT/'services/host/package.json').read_text())
        data['dependencies'] = {'new-dep':'1.0.0'}
        with self.assertRaises(ValueError):
            module.parse_host(json.dumps(data))
        with self.assertRaises(ValueError):
            module.parse_host('{"name":"axis-local-host","name":"axis-local-host"}')


if __name__ == '__main__':
    unittest.main()
