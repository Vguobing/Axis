import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdtempSync,chmodSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes,createHash,X509Certificate} from 'node:crypto';
import tls from 'node:tls';
import {createWANPassthroughRelay,createWANPassthroughHost,fixtureRegister,fixtureAttach,fixturePhone} from './wan_passthrough_fixture.mjs';
const id=()=>randomBytes(32).toString('hex'),pin=cert=>createHash('sha256').update(new X509Certificate(cert).raw).digest('hex');
const routeId='0123456789abcdef'.repeat(2),otherId='1234567890abcdef'.repeat(2),domain='route.example',controlHost='control.example';
const wait=ms=>new Promise(r=>setTimeout(r,ms));
async function until(check,timeout=2000){const stop=Date.now()+timeout;while(!check()&&Date.now()<stop)await wait(10);assert.ok(check(),'synthetic lifecycle deadline');}
function certificates(t){const dir=mkdtempSync(join(tmpdir(),'axis-wan-passthrough-'));chmodSync(dir,0o700);t.after(()=>rmSync(dir,{recursive:true,force:true}));let index=0;
  return host=>{const stem=join(dir,'cert'+index++),key=stem+'.key',cert=stem+'.pem';execFileSync('openssl',['req','-x509','-newkey','ec','-pkeyopt','ec_paramgen_curve:P-256','-sha256','-nodes','-days','1','-subj','/CN=Synthetic WAN','-addext','basicConstraints=critical,CA:FALSE','-addext','keyUsage=critical,digitalSignature','-addext','extendedKeyUsage=serverAuth','-addext','subjectAltName=DNS:'+host,'-keyout',key,'-out',cert],{stdio:'ignore',timeout:5000});chmodSync(key,0o600);return {certificate:readFileSync(cert),key:readFileSync(key)};};}
async function fixture(t){const make=certificates(t),outer=make(controlHost),inner=make(routeId+'.'+domain),other=make(otherId+'.'+domain),registrations=[routeId,otherId].map(routeId=>({routeId,registrationId:id(),secret:id()}));
  const policy={routeDomain:domain,controlHost,outerTlsFingerprint:pin(outer.certificate)},scope={v:1,routeId,endpoint:`https://${routeId}.${domain}:443`,innerTlsFingerprint:pin(inner.certificate),runtimeId:id(),journalId:id()};
  const relay=await createWANPassthroughRelay({fixtureOnly:true,policy,...outer,registrations});t.after(()=>relay.close());
  const reg=registrations[0],registration=()=>({relay,policy,certificate:outer.certificate,registration:reg});
  const hostOptions={fixtureOnly:true,relay,policy,outerCertificate:outer.certificate,registration:reg,innerCertificate:inner.certificate,innerKey:inner.key,scope};
  return {relay,policy,scope,outer,inner,other,registrations,registration,hostOptions,phone:over=>fixturePhone({relay,policy,scope,certificate:inner.certificate,...over})};}
function stalled(f,servername=f.scope.routeId+'.'+domain){const s=tls.connect({host:'127.0.0.1',port:f.relay.ingressPort,servername,ca:f.inner.certificate,rejectUnauthorized:true});s.on('error',()=>{});return s;}

test('real inner TLS handshake and fixed request through authenticated outer TLS byte splice; explicit reconnect no replay',{timeout:15000},async t=>{
  const f=await fixture(t),host=await createWANPassthroughHost(f.hostOptions);t.after(()=>host.close());
  assert.equal(await f.phone(),true);assert.equal(host.requests(),1);await until(()=>f.relay.status().active===0);const first=f.relay.status();assert.equal(first.attached,1);assert.equal(first.markerSeen,false);assert.ok(first.bytesSeen>0);
  // Wrong trust/pin does not send application data. A different self-signed
  // leaf for the same DNS name passes local config but fails actual TLS peer.
  const fake=certificates(t)(routeId+'.'+domain);await assert.rejects(f.phone({certificate:fake.certificate,scope:{...f.scope,innerTlsFingerprint:pin(fake.certificate)}}));
  assert.equal(host.requests(),1);await until(()=>f.relay.status().active===0);
  await assert.rejects(f.phone({servername:'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee.'+domain}));assert.equal(host.requests(),1);
  await host.close();await until(()=>f.relay.status().controls===0);await assert.rejects(f.phone());assert.equal(host.requests(),1);
  const second=await createWANPassthroughHost(f.hostOptions);t.after(()=>second.close());assert.equal(second.requests(),0);await wait(30);assert.equal(second.requests(),0);
  assert.equal(await f.phone(),true);assert.equal(second.requests(),1);assert.equal(host.requests(),1);await until(()=>f.relay.status().active===0);assert.equal(f.relay.status().markerSeen,false);
});
test('registration and attach one-use, wrong authentication, route isolation, capacity and pending shutdown',{timeout:15000},async t=>{
  const f=await fixture(t),nonce=id();await assert.rejects(fixtureRegister({...f.registration(),secret:id()}));assert.equal(f.relay.status().controls,0);
  const control=await fixtureRegister({...f.registration(),nonce});t.after(()=>control.close());await assert.rejects(fixtureRegister(f.registration()));
  const p1=stalled(f);t.after(()=>p1.destroy());const ticket1=await control.next();assert.equal(ticket1.type,'stream');assert.ok(f.relay.status().pending===1);
  const p2=stalled(f);t.after(()=>p2.destroy());const ticket2=await control.next();assert.ok(f.relay.status().pending===2);
  const p3=stalled(f);t.after(()=>p3.destroy());await new Promise(resolve=>p3.once('close',resolve));assert.ok(f.relay.status().pending<=2);
  await assert.rejects(fixtureAttach({...f.registration(),control,ticket:ticket1,secret:id()}));assert.equal(f.relay.status().attached,0);
  // A different correctly registered host cannot claim this route's ticket.
  const other=await fixtureRegister({...f.registration(),registration:f.registrations[1]});t.after(()=>other.close());
  const otherPhone=stalled(f,otherId+'.'+domain);t.after(()=>otherPhone.destroy());const otherTicket=await other.next();assert.equal(otherTicket.type,'stream');assert.equal(f.relay.status().pending,3,'full first route does not exhaust second route capacity');
  await assert.rejects(fixtureAttach({...f.registration(),registration:f.registrations[1],control:other,ticket:ticket1}));assert.equal(f.relay.status().attached,0);
  const attachment=await fixtureAttach({...f.registration(),control,ticket:ticket1});t.after(()=>attachment.destroy());assert.equal(f.relay.status().attached,1);
  await assert.rejects(fixtureAttach({...f.registration(),control,ticket:ticket1}));assert.equal(f.relay.status().attached,1);
  // Pending ticket expiration, then another active control teardown.
  await until(()=>f.relay.status().pending===0,2000);await assert.rejects(fixtureAttach({...f.registration(),control,ticket:ticket2}));
  control.close();await until(()=>f.relay.status().controls===1&&f.relay.status().active===0);assert.ok(p1.destroyed||p1.closed);assert.ok(p2.destroyed||p2.closed);
  await assert.rejects(fixtureRegister({...f.registration(),nonce}));const again=await fixtureRegister(f.registration());t.after(()=>again.close());
  assert.equal(f.relay.status().pending,0);assert.equal(f.relay.status().attached,1);assert.equal(f.relay.status().markerSeen,false);
});
test('short-lived outer registration lease expires and closes pending; no auto-registration',{timeout:10000},async t=>{
  const f=await fixture(t),control=await fixtureRegister({...f.registration(),ttl:500});t.after(()=>control.close());const phone=stalled(f);t.after(()=>phone.destroy());await control.next();
  await until(()=>f.relay.status().controls===0&&f.relay.status().pending===0,1500);assert.equal(f.relay.status().attached,0);await assert.rejects(f.phone());assert.equal(f.relay.status().controls,0);
});
