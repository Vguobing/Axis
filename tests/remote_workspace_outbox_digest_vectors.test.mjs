// Shared literal synthetic vectors, used by Swift durable native outbox tests.
import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {createHash} from 'node:crypto';
const vectors=JSON.parse(readFileSync(new URL('./remote_workspace_outbox_digest_vectors.json',import.meta.url),'utf8'));
test('native V2 workspace outbox shared ECMAScript trim/JSON UTF8 golden vectors',()=>{
  assert.equal(vectors.length,6);
  for(const vector of vectors){
    const body=String.fromCodePoint(...vector.codePoints.map(s=>Number.parseInt(s,16)));
    assert(body.isWellFormed()&&body.length<=2000&&body.trim()&&!/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(body));
    const bytes=Buffer.from(JSON.stringify(body.trim()),'utf8');
    assert.equal(bytes.toString('hex'),vector.jsonHex);
    assert.equal(createHash('sha256').update(bytes).digest('hex'),vector.digest);
  }
});
