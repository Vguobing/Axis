import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync,spawnSync} from 'node:child_process';
import {mkdtempSync,chmodSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {createHash} from 'node:crypto';
import {expectedWANInnerDNS,wanDeviceTranscript,wanRelayRegistrationTranscript,wanRelayRegistrationMAC,wanTranscriptDigest} from '../services/relay/wan_scope_contract.mjs';
const policy={routeDomain:'route.example',controlHost:'control.example',outerTlsFingerprint:'a'.repeat(64)},routeId='0123456789abcdef'.repeat(2),dns=routeId+'.route.example',now=1700000000000;
const scope={v:1,routeId,endpoint:`https://${dns}:443`,innerTlsFingerprint:'b'.repeat(64),runtimeId:'c'.repeat(64),journalId:'d'.repeat(64)};
const device={actorId:'remote-aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',installationFingerprint:'e'.repeat(64),intent:'authenticate',nonce:'f'.repeat(64),issuedAt:now-1,expiresAt:now+50000};
const outer={routeId,controlEndpoint:'https://control.example:443',registrationId:'1'.repeat(64),nonce:'2'.repeat(64),issuedAt:now-1,expiresAt:now+20000},key='3'.repeat(64);
const base={scope,policy,raw:device,now,key};
function nodeResult(c){try{switch(c.operation){case'scope':return expectedWANInnerDNS(c.scope,c.policy);case'device':{const b=wanDeviceTranscript(c.scope,c.policy,c.raw,c);return [b.toString('base64'),wanTranscriptDigest(b)];}case'outer':{const b=wanRelayRegistrationTranscript(c.policy,c.raw,c);return [b.toString('base64'),wanRelayRegistrationMAC(c.policy,c.raw,c.key,c)];}}}catch{return 'denied';}}
function run(exe,cases){const r=spawnSync(exe,[],{input:JSON.stringify({cases}),encoding:'utf8',timeout:10000,maxBuffer:65536});assert.equal(r.status,0,'synthetic Swift probe failed');return JSON.parse(r.stdout);}
const gate={timeout:60000,skip:process.platform!=='darwin'?'Apple SDK/CryptoKit/Security required':false};
test('independent Swift native WAN exact bytes and DNS SAN pin, real synthetic certs only',gate,t=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-wan-native-scope-'));chmodSync(dir,0o700);t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const probe=join(dir,'probe'),source=resolve('apps/axis_client/ios/Runner/AxisWANSyntheticScope.swift');
  execFileSync('swiftc',['-parse-as-library','-warnings-as-errors',source,resolve('tests/native-wan-scope-probe.swift'),'-o',probe],{stdio:'inherit',timeout:20000});
  const cases=[{...base,operation:'scope'},{...base,operation:'device'},{...base,operation:'device',raw:{...device,intent:'renew'}},{...base,operation:'outer',raw:outer},
    ...['http://'+dns+':443','https://'+dns,'https://'+dns+':443/','https://'+dns+':0443','https://'+dns.toUpperCase()+':443','https://user@'+dns+':443','https://'+dns+':443?secret=x','https://*.route.example:443','https://127.0.0.1:443','https://x'+dns+':443','https://'+dns+'.:443','https://'+dns+':443#x'].map(endpoint=>({...base,operation:'scope',scope:{...scope,endpoint}})),
    ...[{...scope,v:true},{...scope,v:1.1},{...scope,routeId:'0'.repeat(32)},{...scope,routeId:'4'.repeat(32)},{...scope,innerTlsFingerprint:policy.outerTlsFingerprint},{...scope,token:'secret'},{...scope,runtimeId:'short'}].map(scope=>({...base,operation:'scope',scope})),
    ...['*.example','xn--x.example','127.0.0.1','route.local','ROUTE.example','route.example.','different.example'].map(routeDomain=>({...base,operation:'scope',policy:{...policy,routeDomain}})),
    ...[{...device,actorId:'host-admin'},{...device,nonce:'short'},{...device,expiresAt:now},{...device,issuedAt:now+1},{...device,expiresAt:now+60000},{...device,installationFingerprint:'wrong'},{...device,intent:'relay'},{...device,token:'secret'},outer].map(raw=>({...base,operation:'device',raw})),
    ...[{...outer,controlEndpoint:scope.endpoint},{...outer,registrationId:'short'},{...outer,expiresAt:now},{...outer,issuedAt:now+1},{...outer,expiresAt:now+30000},{...outer,actorId:device.actorId},device].map(raw=>({...base,operation:'outer',raw})),{...base,operation:'outer',raw:outer,key:'x'.repeat(43)}];
  const expected=cases.map(nodeResult);assert.ok(expected.slice(4).every(x=>x==='denied'));assert.deepEqual(run(probe,cases),expected);
  // Existing Dart candidate shares these exact vectors and never opens a socket.
  const dart=spawnSync(process.env.DART_BIN||'dart',[resolve('apps/axis_client/test_support/wan_scope_contract_probe.dart')],{input:JSON.stringify({cases}),encoding:'utf8',timeout:10000,maxBuffer:65536});assert.equal(dart.status,0);assert.deepEqual(JSON.parse(dart.stdout),expected);
  const certificateCases=[];let index=0;
  function cert({san=`DNS:${dns}`,cn='synthetic route',eku='serverAuth',ca=false}={}){
    const stem=join(dir,'cert_'+index++),pem=stem+'.pem',priv=stem+'.key',der=stem+'.der';
    const args=['req','-x509','-newkey','ec','-pkeyopt','ec_paramgen_curve:P-256','-sha256','-nodes','-days','1','-subj','/CN='+cn,'-addext','basicConstraints=critical,CA:'+(ca?'TRUE':'FALSE'),'-addext','keyUsage=critical,digitalSignature',...(eku?['-addext','extendedKeyUsage='+eku]:[]),...(san?['-addext','subjectAltName='+san]:[]),'-keyout',priv,'-out',pem];
    execFileSync('openssl',args,{stdio:'ignore',timeout:5000});chmodSync(priv,0o600);execFileSync('openssl',['x509','-in',pem,'-outform','DER','-out',der],{stdio:'ignore'});return readFileSync(der);
  }
  function add(der,want,{pin=createHash('sha256').update(der).digest('hex'),at=Date.now()}={}){certificateCases.push({input:{...base,operation:'certificate',now:at,scope:{...scope,innerTlsFingerprint:pin},der:der.toString('base64')},want});}
  const exact=cert();add(exact,true);add(exact,false,{pin:'9'.repeat(64)});add(exact,false,{at:Date.now()+2*86400000});add(exact.subarray(0,exact.length-1),false);
  add(cert({san:null,cn:dns}),false); // CN is never a substitute
  for(const san of ['DNS:*.route.example','DNS:wrong.route.example',`DNS:${dns},DNS:wrong.route.example`,`DNS:${dns},DNS:${dns}`,`DNS:${dns},IP:127.0.0.1`,'IP:127.0.0.1',`DNS:${dns},URI:https://${dns}`,`DNS:${dns.toUpperCase()}`])add(cert({san}),false);
  add(cert({eku:null}),false);add(cert({eku:'clientAuth'}),false);add(cert({eku:'serverAuth,clientAuth'}),false);add(cert({ca:true}),false);
  assert.deepEqual(run(probe,certificateCases.map(x=>x.input)),certificateCases.map(x=>x.want));
  // SDK compile only, never an app launch or certificate trust store change.
  const sdk=execFileSync('xcrun',['--sdk','iphoneos','--show-sdk-path'],{encoding:'utf8'}).trim();
  execFileSync('xcrun',['--sdk','iphoneos','swiftc','-sdk',sdk,'-target','arm64-apple-ios15.0','-typecheck','-warnings-as-errors',source],{stdio:'inherit',timeout:20000});
});
