#!/usr/bin/env python3
"""Read-only source dependency evidence; NOT an artifact SBOM or license approval."""
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent
NAME = r'[a-z][a-z0-9_]*'
VERSION = r'[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?'
SHA = r'[0-9a-f]{64}'
# Exact known repository texts; changed texts require explicit review, never
# infer a license from a filename, first line, or prior inventory.
AXIS_MIT_SHA = '1e78b209ee8d149dac6dab028eac4f5b0220bc42fbfefd5fb04c59fe239977e7'
ORCA_MIT_SHA = 'ff1b611f80580d49f4b97e93a97b24eb050b0671b26b8afe16341fab699112f3'



def fail():
    raise ValueError('unsupported or malformed source dependency input')


def parse_pub_lock(text):
    # Parse only Dart pub's generated hosted/Flutter-SDK lockfile shape. No
    # YAML features, aliases, arbitrary URLs, filesystem paths or custom Git
    # sources; new schemas must gain an explicit evidence review.
    lines = [line for line in text.splitlines() if line and not line.startswith('#')]
    if not lines or lines.pop(0) != 'packages:':
        fail()
    packages = {}
    def take(pattern):
        if not lines:
            fail()
        match = re.fullmatch(pattern, lines.pop(0))
        if not match:
            fail()
        return match.group(1) if match.lastindex else None
    while lines and lines[0] != 'sdks:':
        name = take(r'  (' + NAME + '):')
        if name in packages:
            fail()
        role = take(r'    dependency: ("direct main"|"direct dev"|transitive)').strip('"')
        if lines and lines[0] == '    description:':
            lines.pop(0)
            if take(r'      name: (' + NAME + ')') != name:
                fail()
            digest = take(r'      sha256: ("' + SHA + r'"|' + SHA + ')').strip('"')
            take(r'      url: "https://pub\.dev"')
            take(r'    source: hosted')
            source = 'pub.dev'
            integrity = digest
        else:
            take(r'    description: flutter')
            take(r'    source: sdk')
            source = 'flutter_sdk'
            integrity = None
        version = take(r'    version: "(' + VERSION + ')"')
        packages[name] = {'name': name, 'locked_version': version, 'declared_role': role,
                          'source': source, 'lock_sha256': integrity,
                          'license_spdx': None, 'license_status': 'unverified',
                          'artifact_inclusion': 'unverified'}
    take(r'sdks:')
    constraints = {}
    for sdk in ('dart', 'flutter'):
        constraints[sdk] = take(r'  ' + sdk + r': "([0-9. <>=^]+)"')
    if lines or not packages:
        fail()
    return {'packages': [packages[key] for key in sorted(packages)], 'sdk_constraints': constraints}


def license_declaration(text, known_sha):
    return 'MIT' if hashlib.sha256(text).hexdigest() == known_sha else None


def validate_direct_manifest(text, packages):
    # Recognize only the direct hosted ^x.y.z and Flutter SDK forms in the
    # current manifest. This does not establish full dependency graph reachability.
    lines = text.splitlines()
    # These declarations can change the effective lock independently of the
    # direct dependency blocks we understand; do not claim a match for them.
    for line in lines:
        if re.match(r"^(?:['\"])?(?:dependency_overrides|workspace|resolution|<<)(?:['\"])?\s*:", line):
            fail()
    declarations = {}
    for section, role in [('dependencies', 'direct main'), ('dev_dependencies', 'direct dev')]:
        indexes = [i for i, line in enumerate(lines) if line == section + ':']
        if len(indexes) != 1:
            fail()
        i = indexes[0] + 1
        while i < len(lines):
            line = lines[i]
            if not line.strip() or line.lstrip().startswith('#'):
                i += 1
                continue
            if not line.startswith(' '):
                break
            match = re.fullmatch(r'  (' + NAME + r'):(?: \^([0-9]+\.[0-9]+\.[0-9]+))?', line)
            if not match:
                fail()
            name, version = match.groups()
            if name in declarations:
                fail()
            if version is None:
                i += 1
                if i >= len(lines) or lines[i] != '    sdk: flutter':
                    fail()
                declarations[name] = (role, 'flutter_sdk', None)
            else:
                declarations[name] = (role, 'pub.dev', tuple(map(int, version.split('.'))))
            i += 1
    locked = {p['name']: p for p in packages if p['declared_role'] != 'transitive'}
    if set(locked) != set(declarations):
        fail()
    for name, (role, source, lower) in declarations.items():
        p = locked[name]
        if p['declared_role'] != role or p['source'] != source:
            fail()
        if lower is None:
            continue
        # Stable numeric caret supported only; reject new prerelease syntax or
        # noncanonical version components pending explicit review.
        if not re.fullmatch(r'(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)', p['locked_version']):
            fail()
        actual = tuple(map(int, p['locked_version'].split('.')))
        major, minor, patch = lower
        upper = (major + 1, 0, 0) if major else ((0, minor + 1, 0) if minor else (0, 0, patch + 1))
        if not lower <= actual < upper:
            fail()
    return 'direct_names_roles_and_supported_constraints_checked_full_graph_unverified'


def unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            fail()
        result[key] = value
    return result


def parse_host(text):
    data = json.loads(text, object_pairs_hook=unique_pairs)
    if (data.get('name') != 'axis-local-host' or data.get('private') is not True or
            not isinstance(data.get('version'), str) or not re.fullmatch(VERSION, data['version']) or
            not isinstance(data.get('engines'), dict) or
            not isinstance(data['engines'].get('node'), str) or
            not re.fullmatch(r'>=' + VERSION, data['engines']['node'])):
        fail()
    for key in ('dependencies', 'devDependencies', 'optionalDependencies', 'peerDependencies', 'bundledDependencies', 'bundleDependencies'):
        if key in data and data[key] != {}:
            fail()  # npm dependencies require a reviewed lock inventory, not a guess
    return {'version': data['version'], 'node_engine_constraint': data['engines']['node'],
            'declared_npm_dependencies': [], 'runtime_inclusion': 'unverified'}


def inventory(root=ROOT):
    paths = ('apps/axis_client/pubspec.lock', 'services/host/package.json', 'LICENSE',
             'THIRD_PARTY_NOTICES.md', 'apps/axis_client/assets/licenses/ORCA-MIT.txt',
             'docs/RELEASE-PROCESS.md', 'docs/RELEASE-COMPLIANCE-TODO.md',
             'apps/axis_client/pubspec.yaml')
    files = {}
    root = root.resolve(strict=True)
    # Dart supports a separate override file beside pubspec.yaml; refuse if
    # present (even ignored), without reading its potentially local contents.
    overrides = root / 'apps/axis_client/pubspec_overrides.yaml'
    if overrides.exists() or overrides.is_symlink():
        fail()
    for p in paths:
        fixed = root / p
        if fixed.resolve(strict=True) != fixed or not fixed.is_file() or fixed.stat().st_size > 1024 * 1024:
            fail()
        files[p] = fixed.read_bytes()
    dart = parse_pub_lock(files[paths[0]].decode('utf-8'))
    dart['manifest_consistency'] = validate_direct_manifest(files[paths[7]].decode('utf-8'), dart['packages'])
    return {
        'format': 'axis-source-dependency-inventory-v1',
        'release_ready': False,
        'scope': 'source_declarations_only',
        'input_sha256': {p: hashlib.sha256(files[p]).hexdigest() for p in paths},
        'dart': dart,
        'node_host': parse_host(files[paths[1]].decode('utf-8')),
        'node_runtime_candidate_evidence': 'docs/RELEASE-PROCESS.md',
        'notice_evidence': {
            'axis_license_declared': license_declaration(files[paths[2]], AXIS_MIT_SHA),
            'orca_notice_declared': license_declaration(files[paths[4]], ORCA_MIT_SHA),
            'evidence_status': 'exact_known_repository_text_or_unknown_not_legal_approval'},
        'additional_review_required': ['actual bundled Flutter/Dart SDK and notices',
            'actual runtime/dev package reachability and dependency licenses',
            'actual Node runtime and its bundled dependency notices',
            'native frameworks and model weights', 'fonts, icons and other assets',
            'final signed platform artifact contents, licensing and distribution obligations'],
    }


if __name__ == '__main__':
    try:
        if len(sys.argv) != 1:
            fail()
        print(json.dumps(inventory(), indent=2, sort_keys=True))
    except (OSError, ValueError, TypeError, AttributeError):
        print('source dependency inventory refused; review source manifests', file=sys.stderr)
        sys.exit(1)
