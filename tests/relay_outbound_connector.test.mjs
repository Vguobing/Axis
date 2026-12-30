import test from 'node:test';
import assert from 'node:assert/strict';
import {randomBytes} from 'node:crypto';
import {mkdtempSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync} from 'node:child_process';
import tls from 'node:tls';
import {once,EventEmitter} from 'node:events';
import {setTimeout as delay} from 'node:timers/promises';
import {createLocalRelay,routePhone,connectPinned,pin} from '../services/relay/local_splice.mjs';
import {createRelayOutboundConnector,inspectRelayOutboundConfiguration,createGatedRelayPump} from '../services/host/relay_outbound_connector.mjs';

const hex=n=>randomBytes(n).toString('hex'),owner=Object.freeze({}),other=Object.freeze({});
const code=c=>e=>e?.code===c;
function cert(dir,name,inner=false){
  const key=join(dir,name+'.key'),file=join(dir,name+'.pem');
  execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-nodes','-days','1','-subj','/CN='+name,
    '-addext','subjectAltName=DNS:'+name+(inner?',IP:127.0.0.1':''),
    '-addext','basicConstraints=critical,CA:FALSE','-addext','extendedKeyUsage=serverAuth',
    '-keyout',key,'-out',file],{stdio:'ignore'});
  const certificate=readFileSync(file);return {key:readFileSync(key),certificate,fingerprint:pin(certificate),servername:name};
}
async function fixture(t){
  const dir=mkdtempSync(join(tmpdir(),'axis-relay-outbound-'));
  const relayCert=cert(dir,'relay.test'),wrongRelayCert=cert(dir,'relay.test'),hostCert=cert(dir,'host.test',true),routeId=hex(16),credential=hex(32),
    publicCert=cert(dir,'relay.example.com');
  const opaque=[],requests=[],intents=[],managers=[];
  const relay=await createLocalRelay({key:relayCert.key,certificate:relayCert.certificate,
    hosts:new Map([[routeId,credential]]),attachMs:1200,onOpaqueBytes:bytes=>opaque.push(bytes)});
  const configuration={enabled:true,profile:'fixture-loopback-v0',host:'127.0.0.1',port:relay.hostPort,servername:'relay.test',
    routeId,credential,credentialExpiresAt:Date.now()+60000,relayCertificate:relayCert.certificate,relayFingerprint:relayCert.fingerprint,
    runtimeId:hex(32),journalId:hex(32),innerFingerprint:hostCert.fingerprint};
  let allowed=()=>true,current=true;
  const fixtureBridge={key:hostCert.key,certificate:hostCert.certificate,
    authorize(token){return token==='a'.repeat(43)?{id:'fixture-actor',role:'approver'}:null;},
    onApproverRequest({actor,method,path}){requests.push({actor,method,path});return {status:200,body:{message:'fixture-private-response'}};}};
  const options={configuration,fixtureBridge,
    authorizeLocal:(ctx,i)=>{intents.push(i);return ctx===owner&&allowed(i)===true;},
    isCurrent:()=>current};
  const make=(overrides={})=>{const manager=createRelayOutboundConnector({...options,...overrides});managers.push(manager);return manager;};
  t.after(async()=>{await Promise.allSettled(managers.map(m=>m.close()));await relay.close();rmSync(dir,{recursive:true,force:true});});
  return {configuration,relay,relayCert,wrongRelayCert,hostCert,publicCert,opaque,requests,intents,options,make,
    setCurrent(v){current=v;},allow(fn){allowed=fn;}};
}
async function waitFor(check,ms=1500){
  const until=Date.now()+ms;
  do{if(check())return;await delay(10);}while(Date.now()<until);
  throw Error('fixture deadline');
}
async function phone(f,options={}){
  const raw=await routePhone({relay:f.relay,id:f.configuration.routeId});
  return connectPinned({socket:raw,certificate:f.hostCert.certificate,fingerprint:f.hostCert.fingerprint,
    servername:'host.test',...options});
}
async function request(f,manager,path,{token=null,journal=f.configuration.journalId,method='GET',body=''}={}){
  const s=await phone(f);const data=[];
  try{
    const ended=once(s,'end');s.on('data',c=>data.push(c));
    const endpoint=new URL(manager.status().fixtureEndpoint);
    s.write(`${method} ${path} HTTP/1.1\r\nHost: ${endpoint.host}\r\nConnection: close\r\n`+
      (token?`Authorization: Bearer ${token}\r\nX-Axis-Journal-Id: ${journal}\r\n`:'')+
      (method==='POST'?`Content-Type: application/json\r\nContent-Length: ${Buffer.byteLength(body)}\r\n`:'')+'\r\n'+body);
    await ended;return Buffer.concat(data).toString();
  }finally{s.destroy();}
}
test('disabled default and explicit static-only DNS:443 profile never activate; strict config',async t=>{
  assert.equal(createRelayOutboundConnector().status().state,'disabled');
  assert.equal(inspectRelayOutboundConfiguration().activation,'disabled');
  const disabled=createRelayOutboundConnector({configuration:{enabled:false}});
  await assert.rejects(disabled.start(owner),code('relay_disabled'));
  const f=await fixture(t),c=f.configuration;
  assert.deepEqual(inspectRelayOutboundConfiguration(c),{enabled:true,profile:'fixture-loopback-v0',activation:'fixture_only'});
  for(const x of [{...c,targetPort:8788},{...c,host:'localhost'},{...c,port:8788},{...c,relayFingerprint:hex(32)},
      {...c,servername:'foreign.test'},{...c,credentialExpiresAt:Date.now()-1},{...c,credential:hex(16)}]){
    assert.throws(()=>inspectRelayOutboundConfiguration(x));
  }
  const prod={...c,profile:'relay-tls-v1',host:'relay.example.com',servername:'relay.example.com',port:443,
    relayCertificate:f.publicCert.certificate,relayFingerprint:f.publicCert.fingerprint};
  assert.equal(inspectRelayOutboundConfiguration(prod).activation,'blocked_new_scope_required');
  const m=f.make({configuration:prod,fixtureBridge:null});
  await assert.rejects(m.start(owner),code('relay_scope_not_implemented'));
  assert.equal(f.relay.status().registered,0);
  assert.equal(m.status().state,'idle');
});

test('explicit authorized start owns dedicated restricted loopback HTTPS bridge, pin and journal checked, admin API denied',async t=>{
  const f=await fixture(t),m=f.make();
  await assert.rejects(m.start(other),code('relay_authority_required'));
  assert.equal(f.relay.status().registered,0);
  const active=await m.start(owner);
  assert.equal(active.state,'active');assert.match(active.fixtureEndpoint,/^https:\/\/127\.0\.0\.1:[0-9]+$/);
  assert.notEqual(new URL(active.fixtureEndpoint).port,'8788');
  assert.equal(f.relay.status().registered,1);
  assert.match(await request(f,m,'/api/remote/identity'),new RegExp(f.configuration.journalId));
  const token='a'.repeat(43);
  assert.match(await request(f,m,'/api/state',{token}),/fixture-private-response/);
  assert.equal(f.requests.length,1);
  assert.match(await request(f,m,'/api/state',{token,journal:hex(32)}),/409/);
  assert.match(await request(f,m,'/api/host\/stop',{token,method:'POST',body:'{}'}),/403/);
  assert.match(await request(f,m,'/api/devices',{token}),/403/);
  assert.equal(f.requests.length,1);
  assert.ok(!Buffer.concat(f.opaque).includes(Buffer.from('fixture-private-response')));
  assert.ok(!Buffer.concat(f.opaque).includes(Buffer.from(token)));
  assert.ok(!JSON.stringify(f.intents).includes(f.configuration.credential));
  await assert.rejects(m.start(owner),code('relay_busy'));
  await assert.rejects(m.stop(other),code('relay_authority_required'));
  await m.stop(owner);await waitFor(()=>f.relay.status().registered===0);
  assert.equal(m.status().reason,'explicit_stop');
  await assert.rejects(phone(f));
});

test('wrong TLS/route credential denies registration and leaves no bridge; current revoked stops without auto reconnect',async t=>{
  const f=await fixture(t);
  const wrongCert=f.make({configuration:{...f.configuration,relayCertificate:f.wrongRelayCert.certificate,relayFingerprint:f.wrongRelayCert.fingerprint}});
  await assert.rejects(wrongCert.start(owner),code('relay_start_failed'));
  assert.equal(f.relay.status().registered,0);
  const wrong=f.make({configuration:{...f.configuration,credential:hex(32)}});
  await assert.rejects(wrong.start(owner),code('relay_start_failed'));
  assert.equal(wrong.status().state,'idle');assert.equal(f.relay.status().registered,0);
  const m=f.make();await m.start(owner);
  await assert.rejects(phone(f,{fingerprint:hex(32)}));
  const s=await phone(f);const closed=new Promise(resolve=>s.once('close',resolve));
  f.setCurrent(false);await closed;
  await waitFor(()=>m.status().state==='idle'&&f.relay.status().registered===0);
  assert.equal(m.status().reason,'scope_changed');
  f.setCurrent(true);await delay(80);
  assert.equal(f.relay.status().registered,0);
  await m.start(owner);assert.equal(m.status().state,'active');
  await m.close();assert.equal(m.status().state,'closed');
  await assert.rejects(m.start(owner),code('relay_busy'));
});

test('explicit close racing startup and relay shutdown invalidate sockets; no auto registration or replay',async t=>{
  const f=await fixture(t),m=f.make();
  const starting=m.start(owner);
  const denied=assert.rejects(starting,code('relay_start_failed'));
  await m.close();await denied;
  assert.equal(m.status().state,'closed');
  await waitFor(()=>f.relay.status().registered===0);
  const n=f.make();await n.start(owner);
  const s=await phone(f),closed=new Promise(resolve=>s.once('close',resolve));
  await f.relay.close();await closed;await waitFor(()=>n.status().state==='idle');
  assert.equal(n.status().reason,'control_lost_or_invalid');
});

test('malformed or duplicate relay control offers fail closed; stalled registration stop is bounded',async t=>{
  const f=await fixture(t),sockets=new Set();let registration=0,mode='duplicate';
  const server=tls.createServer({key:f.relayCert.key,cert:f.relayCert.certificate},socket=>{
    socket.on('error',()=>{});
    socket.once('data',chunk=>{
      const raw=chunk.toString('ascii');
      if(!raw.startsWith('REGISTER '))return;
      registration++;
      if(mode==='duplicate'){
        const ticket=hex(32);socket.write(`OK\nSTREAM ${ticket}\nSTREAM ${ticket}\n`);
      }
    });
  });
  server.on('connection',s=>{sockets.add(s);s.on('error',()=>{});s.once('close',()=>sockets.delete(s));});
  server.listen(0,'127.0.0.1');await once(server,'listening');
  t.after(async()=>{for(const s of sockets)s.destroy();await new Promise(resolve=>server.close(resolve));});
  const config={...f.configuration,port:server.address().port};
  const m=f.make({configuration:config});
  await m.start(owner);
  await waitFor(()=>m.status().state==='idle');
  assert.equal(m.status().reason,'control_lost_or_invalid');
  assert.equal(registration,1);
  await delay(100);assert.equal(registration,1);
  mode='stall';
  const n=f.make({configuration:config});
  const starting=n.start(owner),denied=assert.rejects(starting,code('relay_start_failed'));
  await waitFor(()=>registration===2);
  await n.stop(owner);await denied;
  assert.equal(n.status().state,'idle');assert.equal(n.status().reason,'explicit_stop');
  await waitFor(()=>sockets.size===0);
});

// Deterministic write-counter proof; no real endpoint or OS buffering can
// mask whether the rejected chunk reached downstream.write().
class StreamDouble extends EventEmitter {
  constructor(){super();this.destroyed=false;this.writes=[];this.paused=true;this.writeReady=true;this.ends=0;}
  pause(){this.paused=true;}
  resume(){this.paused=false;}
  write(chunk){this.writes.push(Buffer.from(chunk));return this.writeReady;}
  end(){this.ends++;}
}
test('gated pump never calls downstream write for revoked or over-limit chunk; backpressure drain rechecks scope',()=>{
  function pair(limit){
    const left=new StreamDouble(),right=new StreamDouble();let current=true,rejected=0;
    const pump=createGatedRelayPump({left,right,maxBytes:limit,isAllowed:()=>current,onReject:()=>rejected++});
    return {left,right,pump,revoke(){current=false;},get rejected(){return rejected;}};
  }
  const revoked=pair(10);
  revoked.left.emit('data',Buffer.from('ok'));
  revoked.revoke();
  revoked.left.emit('data',Buffer.from('forbidden'));
  revoked.right.emit('data',Buffer.from('also forbidden'));
  assert.deepEqual(revoked.right.writes.map(String),['ok']);
  assert.deepEqual(revoked.left.writes,[]);
  assert.equal(revoked.rejected,1);
  assert.ok(revoked.left.paused&&revoked.right.paused);
  const excessive=pair(5);
  excessive.left.emit('data',Buffer.from('ab'));
  excessive.right.emit('data',Buffer.from('cd'));
  excessive.left.emit('data',Buffer.from('ef')); // combined total 6 > 5
  assert.deepEqual(excessive.right.writes.map(String),['ab']);
  assert.deepEqual(excessive.left.writes.map(String),['cd']);
  assert.equal(excessive.rejected,1);
  const slow=pair(20);
  slow.right.writeReady=false;
  slow.left.emit('data',Buffer.from('sent'));
  assert.ok(slow.left.paused);
  slow.right.writeReady=true;
  slow.right.emit('drain');
  assert.equal(slow.left.paused,false);
  slow.right.writeReady=false;
  slow.left.emit('data',Buffer.from('queued'));
  slow.revoke();
  slow.right.emit('drain');
  assert.ok(slow.left.paused);
  slow.left.emit('data',Buffer.from('never written'));
  assert.deepEqual(slow.right.writes.map(String),['sent','queued']);
  assert.equal(slow.rejected,1);
});
