// Pure packaging metadata fixtures: never sign, build or launch an app.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, existsSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const preflight = join(root, 'scripts/host-helper-version.py');
const packager = join(root, 'scripts/package-host-helper.sh');
const revision = '0123456789abcdef0123456789abcdef01234567';
function py(code, args = []) {
  return spawnSync('python3', ['-c', code, ...args], { encoding: 'utf8' });
}
function run(app, packageFile) {
  return spawnSync('python3', [preflight, app, packageFile], { encoding: 'utf8' });
}
function fixture(t, info = {}, packageText = '{"version":"0.0.42"}', binary = false) {
  const dir = mkdtempSync(join(tmpdir(), 'axis-helper-version-fixture-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const app = join(dir, 'Synthetic.app');
  mkdirSync(join(app, 'Contents'), { recursive: true });
  const plist = join(app, 'Contents/Info.plist');
  const packageFile = join(dir, 'package.json');
  const writer = py('import json,plistlib,sys; plistlib.dump(json.loads(sys.argv[2]),open(sys.argv[1],"wb"),fmt=plistlib.FMT_BINARY if sys.argv[3]=="true" else plistlib.FMT_XML)',
    [plist, JSON.stringify(info), String(binary)]);
  assert.equal(writer.status, 0, writer.stderr);
  writeFileSync(packageFile, packageText);
  return {dir, app, plist, packageFile};
}
const valid = {CFBundleShortVersionString:'0.0.42', CFBundleVersion:'42'};

test('strict parent/host version preserved for XML and binary, including helper plist writer', t => {
  for (const binary of [false,true]) {
    const f = fixture(t,valid,'{"version":"0.0.42"}',binary);
    const result = run(f.app, f.packageFile);
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(JSON.parse(result.stdout),valid);
    // Exercise only the actual embedded plist writer, not packager build/sign.
    const script = readFileSync(packager,'utf8');
    const writer = /<<'PY'\n([\s\S]*?)\nPY/.exec(script);
    assert.ok(writer);
    const out = join(f.dir,'Helper.plist');
    const made = spawnSync('python3',['-',out,'/fake/node','/fake/runtime','8765','com.axis.local.hostHelper',result.stdout],
      {encoding:'utf8',input:writer[1]});
    assert.equal(made.status,0,made.stderr);
    const read = py('import json,plistlib,sys; print(json.dumps(plistlib.load(open(sys.argv[1],"rb"))))',[out]);
    assert.equal(read.status,0,read.stderr);
    const info = JSON.parse(read.stdout);
    assert.equal(info.CFBundleShortVersionString,'0.0.42');
    assert.equal(info.CFBundleVersion,'42');
    assert.equal(info.CFBundleIdentifier,'com.axis.local.hostHelper');
    assert.equal(info.AxisPort,8765);
    assert.equal(info.AxisNodePath,'/fake/node');
    assert.equal(info.AxisRuntimePath,'/fake/runtime');
  }
});

test('missing, numeric, malformed, noncanonical, mismatched or duplicate metadata rejected', t => {
  for (const [info,host] of [
    [{...valid,CFBundleShortVersionString:'0.0.042'},'{"version":"0.0.042"}'],
    [{...valid,CFBundleShortVersionString:'0.0.0',CFBundleVersion:'0'},'{"version":"0.0.0"}'],
    [{...valid,CFBundleShortVersionString:'0.0.1000000000',CFBundleVersion:'1000000000'},'{"version":"0.0.1000000000"}'],
    [{...valid,CFBundleVersion:'041'},'{"version":"0.0.42"}'],
    [{...valid,CFBundleVersion:42},'{"version":"0.0.42"}'],
    [{...valid,CFBundleVersion:'43'},'{"version":"0.0.42"}'],
    [{CFBundleVersion:'42'},'{"version":"0.0.42"}'],
    [{CFBundleShortVersionString:'0.0.42'},'{"version":"0.0.42"}'],
    [valid,'{"version":"0.0.43"}'],
    [valid,'{"version":42}'],
    [valid,'{"version":"0.0.42","version":"0.0.42"}'],
    [valid,'{"version":"0.0.42","invalid":NaN}'],
    [valid,'{invalid'],
  ]) {
    const f = fixture(t,info,host);
    assert.notEqual(run(f.app,f.packageFile).status,0);
  }
  const duplicate = fixture(t, valid);
  writeFileSync(duplicate.plist, '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleVersion</key><string>42</string><key>CFBundleVersion</key><string>42</string><key>CFBundleShortVersionString</key><string>0.0.42</string></dict></plist>');
  assert.notEqual(run(duplicate.app,duplicate.packageFile).status,0);
  writeFileSync(duplicate.plist,'not plist');
  assert.notEqual(run(duplicate.app,duplicate.packageFile).status,0);
});

test('optional source revision/channel copied only on verified existing seal, never invented', t => {
  const f = fixture(t,{...valid,AxisBuildChannel:'preview',AxisSourceRevision:revision});
  // Inject pure seal verdict; no codesign invocation or signed fixture.
  const code = 'import json,runpy,sys; from pathlib import Path; m=runpy.run_path(sys.argv[1]); print(json.dumps(m["parent_metadata"](Path(sys.argv[2]),Path(sys.argv[3]),verify_seal=lambda _: sys.argv[4]=="true")))';
  for (const sealed of [false,true]) {
    const r = py(code,[preflight,f.app,f.packageFile,String(sealed)]);
    assert.equal(r.status,0,r.stderr);
    assert.deepEqual(JSON.parse(r.stdout),sealed?{...valid,AxisSourceRevision:revision,AxisBuildChannel:'preview'}:valid);
  }
  const invalid = fixture(t,{...valid,AxisBuildChannel:'bogus',AxisSourceRevision:'NOT A COMMIT'});
  const r = py(code,[preflight,invalid.app,invalid.packageFile,'true']);
  assert.equal(r.status,0,r.stderr);
  assert.deepEqual(JSON.parse(r.stdout),valid);
  // A changed parent snapshot during the check is fatal, not a guessed version.
  const race = py('import runpy,sys; from pathlib import Path; m=runpy.run_path(sys.argv[1]); app=Path(sys.argv[2]); def_verify=lambda _: ((app/"Contents/Info.plist").write_bytes(b"changed") and True); m["parent_metadata"](app,Path(sys.argv[3]),verify_seal=def_verify)',
    [preflight,f.app,f.packageFile]);
  assert.notEqual(race.status,0);
});

test('actual shell fails before creating helper, even when host version disagrees', t => {
  // Actual packaging script only enters the preflight rejection path.
  const hostVersion = JSON.parse(readFileSync(join(root,'services/host/package.json'),'utf8')).version;
  const wrong = hostVersion==='0.0.999'?'0.0.998':'0.0.999';
  for (const info of [
    {CFBundleShortVersionString:wrong,CFBundleVersion:wrong.split('.').at(-1)},
    {CFBundleShortVersionString:hostVersion,CFBundleVersion:'0'},
  ]) {
    const f = fixture(t,info);
    const runtime = join(f.dir,'never-created-runtime');
    const result = spawnSync('bash',[packager,f.app,runtime,'8765','com.axis.local.hostHelper'],{encoding:'utf8'});
    assert.notEqual(result.status,0);
    assert.match(result.stderr,/Host helper version preflight failed/);
    assert.equal(existsSync(join(f.app,'Contents/Helpers')),false);
    assert.equal(existsSync(runtime),false);
  }
});
