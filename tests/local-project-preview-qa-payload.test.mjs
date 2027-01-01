import {test} from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {spawnSync} from 'node:child_process';
import {randomUUID} from 'node:crypto';
import {createLocalPreviewQAHost} from '../scripts/local-project-preview-qa-host.mjs';

test('public QA payload accepts only exact bounded owned fixture scope', async () => {
  const fixture=await createLocalPreviewQAHost();
  const scope=fixture.root+'/public-scope.json';
  const raw=fs.readFileSync(scope);
  const other='/private/tmp/axis-local-preview-qa-'+randomUUID();
  fs.mkdirSync(other,{mode:0o700});
  const candidate=other+'/public-scope.json';
  const invoke=p=>spawnSync(process.execPath,['scripts/local-project-preview-qa-payload.mjs',p,'ABCDEFGHIJ','a'.repeat(40),'b'.repeat(40),String(Math.floor(Date.now()/1000)+120)],{encoding:'utf8'});
  const deny=p=>{const r=invoke(p); assert.notEqual(r.status,0);assert.equal(r.stdout,'');};
  try {
    const allowed=invoke(scope);
    assert.equal(allowed.status,0,allowed.stderr);
    const lines=allowed.stdout.trimEnd().split('\n');
    assert.equal(lines.length,25);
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
