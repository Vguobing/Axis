import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {resolve} from 'node:path';
import {createWANPolicy,canonicalWANScope,expectedWANInnerDNS,randomWANRouteId,wanDeviceTranscript,wanRelayRegistrationTranscript,wanRelayRegistrationMAC,wanTranscriptDigest} from '../services/relay/wan_scope_contract.mjs';
const p={routeDomain:'route.example',controlHost:'control.example',outerTlsFingerprint:'a'.repeat(64)},routeId='0123456789abcdef'.repeat(2),now=1700000000000;
const s={v:1,routeId,endpoint:`https://${routeId}.route.example:443`,innerTlsFingerprint:'b'.repeat(64),runtimeId:'c'.repeat(64),journalId:'d'.repeat(64)};
const d={actorId:'remote-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',installationFingerprint:'e'.repeat(64),intent:'authenticate',nonce:'f'.repeat(64),issuedAt:now-1,expiresAt:now+50000};
const o={routeId,controlEndpoint:'https://control.example:443',registrationId:'1'.repeat(64),nonce:'2'.repeat(64),issuedAt:now-1,expiresAt:now+20000},key='3'.repeat(64);
const variants=[
  ...['http://','HTTPS://'].map(x=>({...s,endpoint:x+s.endpoint.slice(8)})),
  ...['','/','?q=secret','#x'].map(x=>({...s,endpoint:s.endpoint.replace(':443','')+x})),
  ...[':0443',':444',':443/'].map(x=>({...s,endpoint:s.endpoint.replace(':443',x)})),
  ...['user@','user:secret@','*.','%61','xn--','A','é','[::1]','127.0.0.1.'].map(x=>({...s,endpoint:s.endpoint.replace('https://','https://'+x)})),
  {...s,routeId:'0'.repeat(32)}, {...s,routeId:'4'.repeat(32)}, {...s,v:2}, {...s,v:1.1}, {...s,routeDomain:p.routeDomain}, {...s,token:'secret'}, {...s,innerTlsFingerprint:p.outerTlsFingerprint}, {...s,journalId:'short'}, {...s,runtimeId:'C'.repeat(64)}, {...s,endpoint:`https://${routeId}.route.example.:443`}, {...s,endpoint:`https://${routeId}.evil.example:443`}];
const policies=[{...p,routeDomain:'127.0.0.1'}, {...p,routeDomain:'*.example'}, {...p,routeDomain:'xn--x.example'}, {...p,routeDomain:'ROUTE.example'}, {...p,routeDomain:'route.local'}, {...p,routeDomain:'route.example.'}, {...p,routeDomain:'route\n.example'}, {...p,controlHost:p.routeDomain}, {...p,controlHost:'control.route.example'}, {...p,outerTlsFingerprint:'x'.repeat(64)},{...p,extra:true}];
const devices=[{...d,actorId:'host-admin'}, {...d,actorId:'remote-aaaaaaaa-aaaa-3aaa-8aaa-aaaaaaaaaaaa'}, {...d,installationFingerprint:'other'}, {...d,nonce:'short'}, {...d,intent:'relay-register'}, {...d,expiresAt:now}, {...d,issuedAt:now+1}, {...d,expiresAt:now+60000}, {...d,actorId:'remote-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa\n'}, {...d,relayCredential:key},o];
const outer=[{...o,controlEndpoint:s.endpoint},{...o,controlEndpoint:'https://control.example'},{...o,routeId:'bad'}, {...o,registrationId:'bad'}, {...o,expiresAt:now}, {...o,issuedAt:now+1},{...o,expiresAt:now+30000},{...o,actorId:d.actorId},{...o,journalId:s.journalId},d];
test('strict independent WAN endpoint + provisioning policy, no legacy URI or pin crossover',()=>{
  assert.ok(Object.isFrozen(createWANPolicy(p)));assert.deepEqual(canonicalWANScope(s,p),s);assert.equal(expectedWANInnerDNS(s,p),routeId+'.route.example');
  for(const wrong of variants)assert.throws(()=>canonicalWANScope(wrong,p),/wan_scope_denied/);
  for(const policy of policies)assert.throws(()=>canonicalWANScope(s,policy),/wan_scope_denied/);
  for(const i of Array(10)){assert.match(randomWANRouteId(),/^[a-f0-9]{32}$/);}
  assert.throws(()=>canonicalWANScope(s,{...p,routeDomain:'other.example'}));
  assert.throws(()=>canonicalWANScope({v:1,endpoint:'https://192.168.1.2:4443',tlsFingerprint:s.innerTlsFingerprint,runtimeId:s.runtimeId,journalId:s.journalId},p));
});
test('inner device vs outer relay exact role domains, identities, nonce and strict expiry',()=>{
  const device=wanDeviceTranscript(s,p,d,{now}),relay=wanRelayRegistrationTranscript(p,o,{now});
  assert.equal(JSON.parse(device)[0],'axis/wan-device-proof/v1');assert.equal(JSON.parse(relay)[0],'axis/wan-relay-registration/v1');
  for(const value of [d.actorId,d.installationFingerprint,s.runtimeId,s.journalId,s.innerTlsFingerprint])assert.ok(!relay.includes(value));
  assert.notEqual(wanTranscriptDigest(device),wanTranscriptDigest(relay));assert.match(wanRelayRegistrationMAC(p,o,key,{now}),/^[0-9a-f]{64}$/);
  for(const wrong of devices)assert.throws(()=>wanDeviceTranscript(s,p,wrong,{now}));
  for(const wrong of outer)assert.throws(()=>wanRelayRegistrationTranscript(p,wrong,{now}));
  assert.throws(()=>wanRelayRegistrationMAC(p,o,'Q'.repeat(43),{now}));
  for(const field of ['actorId','installationFingerprint','nonce','intent']){const next={...d,[field]:field==='actorId'?'remote-bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb':field==='intent'?'renew':'9'.repeat(64)};assert.notEqual(wanTranscriptDigest(wanDeviceTranscript(s,p,next,{now})),wanTranscriptDigest(device));}
  for(const field of ['runtimeId','journalId','innerTlsFingerprint'])assert.notEqual(wanTranscriptDigest(wanDeviceTranscript({...s,[field]:'9'.repeat(64)},p,d,{now})),wanTranscriptDigest(device));
});
test('actual Dart and Node canonical transcript bytes/digests plus rejection parity',()=>{
  const base={scope:s,policy:p,raw:d,now,key},cases=[{...base,operation:'scope'},{...base,operation:'device'},{...base,operation:'device',raw:{...d,intent:'renew'}},{...base,operation:'outer',raw:o},
    ...variants.map(scope=>({...base,operation:'scope',scope})),...policies.map(policy=>({...base,operation:'scope',policy})),
    ...devices.map(raw=>({...base,operation:'device',raw})),...outer.map(raw=>({...base,operation:'outer',raw})),{...base,operation:'outer',raw:o,key:'x'.repeat(43)}];
  const node=cases.map(c=>{try{switch(c.operation){case'scope':return expectedWANInnerDNS(c.scope,c.policy);case'device':{const b=wanDeviceTranscript(c.scope,c.policy,c.raw,c);return [b.toString('base64'),wanTranscriptDigest(b)];}case'outer':{const b=wanRelayRegistrationTranscript(c.policy,c.raw,c);return[b.toString('base64'),wanRelayRegistrationMAC(c.policy,c.raw,c.key,c)];}}}catch{return'denied';}});
  assert.ok(node.slice(4).every(x=>x==='denied'));
  const r=spawnSync(process.env.DART_BIN||'/opt/homebrew/bin/dart',[resolve('apps/axis_client/test_support/wan_scope_contract_probe.dart')],{input:JSON.stringify({cases}),encoding:'utf8',timeout:10000,maxBuffer:65536});
  assert.equal(r.status,0,'pure Dart probe unsuccessful');assert.deepEqual(JSON.parse(r.stdout),node);
});
