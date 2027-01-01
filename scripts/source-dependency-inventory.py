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
             'docs/RELEASE-PROCESS.md', 'docs/RELEASE-COMPLIANCE-TODO.md')
    files = {}
    root = root.resolve(strict=True)
    for p in paths:
        fixed = root / p
        if fixed.resolve(strict=True) != fixed or not fixed.is_file() or fixed.stat().st_size > 1024 * 1024:
            fail()
        files[p] = fixed.read_bytes()
    return {
        'format': 'axis-source-dependency-inventory-v1',
        'release_ready': False,
        'scope': 'source_declarations_only',
        'input_sha256': {p: hashlib.sha256(files[p]).hexdigest() for p in paths},
        'dart': parse_pub_lock(files[paths[0]].decode('utf-8')),
        'node_host': parse_host(files[paths[1]].decode('utf-8')),
        'node_runtime_candidate_evidence': 'docs/RELEASE-PROCESS.md',
        'notice_evidence': {'axis_license_declared': 'MIT', 'orca_notice_declared': 'MIT',
                            'evidence_status': 'repository_declarations_not_legal_approval'},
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
