import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import path from 'node:path';

test('fixed-revision development source stamp, no release or arbitrary revision', () => {
  const script = fileURLToPath(new URL('../scripts/prepare-development-build.py', import.meta.url));
  const python = String.raw`
import importlib.util, io, json, os, plistlib, subprocess, sys, tarfile, tempfile
from pathlib import Path
spec=importlib.util.spec_from_file_location("prep",sys.argv[1])
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
def reject(fn):
  try: fn()
  except (ValueError, subprocess.CalledProcessError): return
  raise AssertionError("expected rejection")
with tempfile.TemporaryDirectory() as temp:
  root=Path(temp); repo=root/"repo";repo.mkdir()
  def git(*args):return subprocess.check_output(["git","-C",str(repo),*args],stderr=subprocess.DEVNULL)
  git("init","-q")
  for rel in m.PLISTS:
    path=repo/rel;path.parent.mkdir(parents=True,exist_ok=True)
    path.write_bytes(plistlib.dumps({"CFBundleShortVersionString":"$(FLUTTER_BUILD_NAME)","CFBundleVersion":"$(FLUTTER_BUILD_NUMBER)"}))
  pub=repo/"apps/axis_client/pubspec.yaml";pub.write_text("version: 0.0.128+128\n")
  host=repo/"services/host/package.json";host.parent.mkdir(parents=True);host.write_text('{"version":"0.0.128"}')
  (repo/"matter").write_text("committed")
  git("add",".");git("-c","user.email=fixture@example.invalid","-c","user.name=Fixture","commit","-qm","fixture")
  sha=git("rev-parse","HEAD").decode().strip()
  (repo/"matter").write_text("uncommitted")
  (repo/"not-tracked").write_text("not part of archive")
  reject(lambda:m.prepare(repo,"HEAD"))
  reject(lambda:m.prepare(repo,sha[:12]))
  stage,receipt=m.prepare(repo,sha)
  try:
    assert (stage/"source/matter").read_text()=="committed"
    assert not (stage/"source/not-tracked").exists()
    assert receipt["revision"]==sha and receipt["version"]=="0.0.128"
    assert len(receipt["archiveSHA256"])==64
    for rel in m.PLISTS:
      base=plistlib.loads((repo/rel).read_bytes())
      assert "AxisSourceRevision" not in base
      stamped=plistlib.loads((stage/"source"/rel).read_bytes())
      assert stamped["AxisSourceRevision"]==sha and stamped["AxisBuildChannel"]=="local-development"
    bundle=root/"bundle.plist"
    meta=dict(CFBundleShortVersionString="0.0.128",CFBundleVersion="128",AxisBuildChannel="local-development",AxisSourceRevision=sha)
    bundle.write_bytes(plistlib.dumps(meta));assert m.check_bundle(bundle,receipt)
    receipt_path=stage/"source-receipt.json"
    assert m.load_receipt(receipt_path)==receipt
    check=[sys.executable,"-B",sys.argv[1],"--check-bundle-plist",str(bundle),"--receipt",str(receipt_path)]
    assert subprocess.run(check,capture_output=True).returncode==0
    assert subprocess.run(check+["--revision",sha],capture_output=True).returncode!=0
    for field,wrong in [("format","wrong"),("revision",12),("build","129"),("version","0.0.129"),("archiveSHA256","bad"),("preparedPlists",[]),("channel","stable")]:
      altered=dict(receipt);altered[field]=wrong
      reject(lambda:m.check_bundle(bundle,altered))
    duplicate=root/"dup.json";duplicate.write_text('{"format":"x","format":"y"}')
    reject(lambda:m.load_receipt(duplicate))
    for field,wrong in [("AxisSourceRevision","a"*40),("AxisBuildChannel","stable"),("CFBundleVersion","129")]:
      altered=dict(meta);altered[field]=wrong;bundle.write_bytes(plistlib.dumps(altered))
      reject(lambda:m.check_bundle(bundle,receipt))
  finally: m.shutil.rmtree(stage)
  # Crafted archives are not extracted through links or traversal.
  for name,kind in [("../escape",tarfile.REGTYPE),("ln",tarfile.SYMTYPE)]:
    data=io.BytesIO()
    with tarfile.open(fileobj=data,mode="w") as tar:
      member=tarfile.TarInfo(name);member.type=kind;member.linkname="../escape";tar.addfile(member)
    out=root/"out";out.mkdir(exist_ok=True)
    reject(lambda:m.extract_members(data.getvalue(),out))
  assert not (root/"escape").exists()
print("development identity fixture PASS")
`;
  const result=spawnSync('python3',['-B','-c',python,script],{encoding:'utf8'});
  assert.equal(result.status,0,result.stderr||result.stdout);
  assert.match(result.stdout,/fixture PASS/);
});
