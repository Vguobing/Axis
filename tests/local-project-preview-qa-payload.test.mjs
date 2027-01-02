import {test} from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {spawnSync} from 'node:child_process';
import {randomUUID} from 'node:crypto';
import {createLocalPreviewQAHost} from '../scripts/local-project-preview-qa-host.mjs';

const qaPrefix='com.axis.qa.localProjectPreview.';
const syntheticQAId=qaPrefix+'12345678-1234-4123-8123-123456789012';
const payloadArgs=(scope,id)=>['scripts/local-project-preview-qa-payload.mjs',scope,'ABCDEFGHIJ','a'.repeat(40),'b'.repeat(40),String(Math.floor(Date.now()/1000)+120),...(id===undefined?[]:[id])];

test('public QA payload accepts only exact bounded owned fixture scope and requires a fresh isolated identity', async () => {
  const fixture=await createLocalPreviewQAHost();
  const scope=fixture.root+'/public-scope.json';
  const raw=fs.readFileSync(scope);
  const other='/private/tmp/axis-local-preview-qa-'+randomUUID();
  fs.mkdirSync(other,{mode:0o700});
  const candidate=other+'/public-scope.json';
  const invoke=(p,id=syntheticQAId)=>spawnSync(process.execPath,payloadArgs(p,id),{encoding:'utf8'});
  const deny=p=>{const r=invoke(p); assert.notEqual(r.status,0);assert.equal(r.stdout,'');};
  try {
    const allowed=invoke(scope);
    assert.equal(allowed.status,0,allowed.stderr);
    const lines=allowed.stdout.trimEnd().split('\n');
    assert.equal(lines.length,25);
    assert.equal(lines[1],syntheticQAId);
    // Each new unsigned build has an exact new identity. The signer must
    // name it explicitly; no fallback to the consumed one-time container.
    const nextId=qaPrefix+'abcdefab-abcd-4abc-8abc-abcdefabcdef';
    const next=invoke(scope,nextId);
    assert.equal(next.status,0,next.stderr);
    assert.equal(next.stdout.split('\n')[1],nextId);
    assert.notEqual(allowed.stdout,next.stdout);
    const legacy=spawnSync(process.execPath,payloadArgs(scope,undefined),{encoding:'utf8'});
    assert.notEqual(legacy.status,0); assert.equal(legacy.stdout,'');
    for(const id of [qaPrefix+'20270101.v1','com.axis.local.axisClient',qaPrefix+'unconfigured',qaPrefix+'12345678-1234-1123-8123-123456789012',nextId+'\n']) {
      const r=invoke(scope,id);
      assert.notEqual(r.status,0);assert.equal(r.stdout,'');
    }
    assert.equal(lines[12],fixture.root+'/project');
    deny(other+'/other.json');
    fs.symlinkSync(scope,candidate);
    deny(candidate);
    fs.unlinkSync(candidate);
    fs.writeFileSync(candidate,raw,{mode:0o600,flag:'wx'});
    deny(candidate); // root identity mismatch
    const d=JSON.parse(raw);
    d.rootIdentity.path=other+'/project';
    fs.writeFileSync(candidate,JSON.stringify(d));
    fs.chmodSync(candidate,0o644);
    deny(candidate);
    fs.chmodSync(candidate,0o600);
    fs.writeFileSync(candidate,Buffer.alloc(4097,65));
    deny(candidate);
    fs.writeFileSync(candidate,' '+JSON.stringify(d));
    deny(candidate);
    fs.writeFileSync(candidate,JSON.stringify(d).replace('{"scope":','{"scope":null,"scope":'));
    deny(candidate);
    fs.writeFileSync(candidate,JSON.stringify(d));
    fs.chmodSync(other,0o755);
    deny(candidate);
  } finally {
    try{fs.unlinkSync(candidate);}catch{}
    fs.rmdirSync(other);
    await fixture.close();
  }
});

test('private unsigned source preparation binds each fresh receipt to exact Swift and build identities without reusing a stage',{skip:process.platform!=='darwin'},()=>{
  const stages=[];
  const revision='b'.repeat(40);
  const runner='apps/axis_client/macos/Runner';
  const names=['AxisLocalProjectPreviewQAPublisher.swift','Configs/AppInfo.xcconfig','Info.plist'];
  const prepare=stage=>spawnSync('python3',['scripts/prepare-local-project-preview-qa-source.py',stage,revision],{encoding:'utf8'});
  function create(){
    const stage=fs.mkdtempSync('/private/tmp/axis-local-preview-unsigned.');
    stages.push(stage);
    const source=stage+'/source/'+runner;
    fs.mkdirSync(source+'/Configs',{recursive:true});
    for(const name of names)fs.copyFileSync(runner+'/'+name,source+'/'+name);
    // Public test bytes only. No actual certificate/publisher private key.
    fs.writeFileSync(stage+'/publisher-public.der',Buffer.concat([Buffer.from('302a300506032b6570032100','hex'),Buffer.alloc(32,stages.length)]),{mode:0o600,flag:'wx'});
    const result=prepare(stage);
    assert.equal(result.status,0,result.stderr);
    const receipt=fs.readFileSync(stage+'/qa-bundle-id','utf8');
    assert.match(receipt,/^com\.axis\.qa\.localProjectPreview\.[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\n$/);
    const id=receipt.trim();
    const publisher=fs.readFileSync(source+'/'+names[0],'utf8');
    const config=fs.readFileSync(source+'/'+names[1],'utf8');
    assert.ok(publisher.includes(`static let bundleIdentifier = "${id}"`));
    assert.ok(publisher.includes(`static let publicKeyHex = "${Buffer.alloc(32,stages.length).toString('hex')}"`));
    assert.ok(!publisher.includes('unconfigured'));
    assert.ok(config.includes(`PRODUCT_BUNDLE_IDENTIFIER = ${id}\n`));
    assert.ok(!config.includes('PRODUCT_BUNDLE_IDENTIFIER = com.axis.local.axisClient'));
    const plist=fs.readFileSync(source+'/'+names[2],'utf8');
    assert.match(plist,/<key>AxisLocalProjectPreviewEnabled<\/key>\s*<false\/>/);
    assert.match(plist,/<key>AxisLocalProjectPreviewQAEnabled<\/key>\s*<true\/>/);
    assert.equal(fs.readFileSync(stage+'/source-revision','utf8'),revision+'\n');
    const previous=fs.readFileSync(source+'/'+names[0]);
    const reuse=prepare(stage);
    assert.equal(reuse.status,77);
    assert.ok(fs.readFileSync(source+'/'+names[0]).equals(previous));
    assert.equal(fs.readFileSync(stage+'/qa-bundle-id','utf8'),receipt);
    return id;
  }
  try {
    assert.notEqual(create(),create());
    assert.match(fs.readFileSync(runner+'/'+names[0],'utf8'),/bundleIdentifier = "com\.axis\.qa\.localProjectPreview\.unconfigured"/);
  } finally {
    // Only the scratch stages created by this test, never any OS container.
    for(const stage of stages)fs.rmSync(stage,{recursive:true});
  }
});
