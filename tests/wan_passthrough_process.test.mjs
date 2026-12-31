import test from 'node:test';
import assert from 'node:assert/strict';
import {spawn,execFileSync} from 'node:child_process';
import {createInterface} from 'node:readline';
import {mkdtempSync,chmodSync,readFileSync,rmSync} from 'node:fs';
import {join,resolve} from 'node:path';
import {tmpdir} from 'node:os';
import {randomBytes,createHash,X509Certificate} from 'node:crypto';
import {once} from 'node:events';
import {createWANRelayIngress} from '../services/relay/wan_relay_ingress.mjs';
import {createWANOnePortIngress} from '../services/relay/wan_one_port_ingress.mjs';
import {createWANOutboundService} from '../services/host/wan_outbound_service.mjs';
import {fixtureRegister} from '../services/host/wan_outbound_service.mjs';
const id=()=>randomBytes(32).toString('hex'),pin=cert=>createHash('sha256').update(new X509Certificate(cert).raw).digest('hex');
const wait=ms=>new Promise(r=>setTimeout(r,ms));
async function until(check,timeout=3000){const stop=Date.now()+timeout;while(Date.now()<stop){if(await check())return;await wait(20);}assert.fail('fixture deadline');}
// Relay status IPC can report deletion of the control before a separate
// process/front TCP hop delivers the local TLS close. Require both observed
// facts within the original single 2s heartbeat-revocation budget.
async function untilSilentClosed(relay,socket,singlePort){
  const stop=performance.now()+2000;
  let closeObserved=socket.closed===true,last=null,timer=null;
  const onClose=()=>{closeObserved=true;};
  socket.once('close',onClose);
  try{
    while(performance.now()<stop){
      const remaining=Math.max(1,Math.ceil(stop-performance.now()));
      try{
        last=await Promise.race([relay.ask('status'),new Promise((_,reject)=>{
          timer=setTimeout(()=>reject(Error('heartbeat revocation deadline')),remaining);
        })]);
      }finally{clearTimeout(timer);timer=null;}
      if(performance.now()>=stop)break;
      if(closeObserved&&socket.destroyed&&last.controls===0&&last.pending===0&&last.active===0&&
          (!singlePort||last.frontClients===0))return;
      await wait(Math.min(20,Math.max(0,stop-performance.now())));
    }
    assert.fail('heartbeat revocation deadline: clientClosed='+closeObserved+', relay='+JSON.stringify({
      controls:last?.controls,pending:last?.pending,active:last?.active,frontClients:last?.frontClients}));
  }finally{clearTimeout(timer);socket.removeListener('close',onClose);}
}
function role(t,name){
  const child=spawn(process.execPath,[resolve('tests/wan_passthrough_process_fixture.mjs'),name],{env:{PATH:'/usr/bin:/bin',TMPDIR:tmpdir()},stdio:['pipe','pipe','pipe']});
  child.stderr.resume();const reader=createInterface({input:child.stdout});let counter=0,waiter=null,exited=false;
  const exit=new Promise(r=>child.once('close',()=>{exited=true;if(waiter){clearTimeout(waiter.timer);waiter.reject(Error('fixture process closed'));waiter=null;}r();}));
  reader.on('line',line=>{try{assert.ok(Buffer.byteLength(line)<4096);const m=JSON.parse(line);if(!waiter||m.id!==waiter.id)throw Error();const w=waiter;waiter=null;clearTimeout(w.timer);w.resolve(m.value);}catch{child.kill('SIGTERM');}});
  t.after(async()=>{if(!exited){child.kill('SIGTERM');await exit;}reader.close();});
  function ask(op,config=null){assert.ok(!exited&&!waiter);const id=++counter;return new Promise((resolve,reject)=>{waiter={id,resolve,reject,timer:setTimeout(()=>{waiter=null;child.kill('SIGTERM');reject(Error('fixture process deadline'));},5000)};child.stdin.write(JSON.stringify({id,op,config})+'\n');});}
  return {ask,kill:async()=>{if(!exited)child.kill('SIGTERM');await exit;},exit};
}
function makeCerts(){const dir=mkdtempSync(join(tmpdir(),'axis-wan-process-'));chmodSync(dir,0o700);let index=0;
  function cert(host){const stem=join(dir,'cert'+index++),key=stem+'.key',cert=stem+'.pem';execFileSync('openssl',['req','-x509','-newkey','ec','-pkeyopt','ec_paramgen_curve:P-256','-sha256','-nodes','-days','1','-subj','/CN=Synthetic WAN process','-addext','basicConstraints=critical,CA:FALSE','-addext','keyUsage=critical,digitalSignature','-addext','extendedKeyUsage=serverAuth','-addext','subjectAltName=DNS:'+host,'-keyout',key,'-out',cert],{stdio:'ignore',timeout:5000});chmodSync(key,0o600);return {key:readFileSync(key,'utf8'),certificate:readFileSync(cert,'utf8')};}
  const routeId=randomBytes(16).toString('hex'),routeDomain='route.example',controlHost='control.example';try{return {routeId,routeDomain,controlHost,outer:cert(controlHost),inner:cert(routeId+'.'+routeDomain),wrongInner:cert(routeId+'.'+routeDomain)};}finally{rmSync(dir,{recursive:true,force:true});}
}
test('reusable modules default-off; public profile hard blocked (no I/O)',async()=>{
  for(const f of [createWANRelayIngress(),createWANRelayIngress({fixtureOnly:true,profile:'relay-tls-v1'}),createWANOutboundService(),createWANOutboundService({fixtureOnly:true,profile:'relay-tls-v1'}),createWANOnePortIngress(),createWANOnePortIngress({fixtureOnly:true,profile:'relay-tls-v1'})]){assert.equal(f.status().state,'disabled');await assert.rejects(f.start());await f.close();assert.equal(f.status().state,'closed');}
});
test('explicit two-port/one-port start/close races never return a usable listener',{timeout:5000},async()=>{
  const {routeId,routeDomain,controlHost,outer}=makeCerts(),policy={routeDomain,controlHost,outerTlsFingerprint:pin(outer.certificate)};
  for(const create of [createWANRelayIngress,createWANOnePortIngress]){const relay=create({fixtureOnly:true,profile:'fixture-loopback-v1',policy,...outer,registrations:[{routeId,registrationId:id(),secret:id()}]});
  const start=relay.start(),close=relay.close();await assert.rejects(start);await close;assert.equal(relay.status().state,'closed');await assert.rejects(relay.start());}
});
for(const singlePort of [false,true])test(`three actual processes ${singlePort?'single-port':'two-port'}, distinct role credentials, heartbeat, lost response and no replay`,{timeout:30000},async t=>{
  const {routeId,routeDomain,controlHost,outer,inner,wrongInner}=makeCerts(),policy={routeDomain,controlHost,outerTlsFingerprint:pin(outer.certificate)};
  const registration={routeId,registrationId:id(),secret:id()},innerToken=id(),scope={v:1,routeId,endpoint:`https://${routeId}.${routeDomain}:443`,innerTlsFingerprint:pin(inner.certificate),runtimeId:id(),journalId:id()};
  const relay=role(t,'relay'),relayConfig={policy,certificate:outer.certificate,key:outer.key,registrations:[registration],singlePort};
  // Assert configs have no cross-role secrets before handing them to pipes.
  assert.ok(!JSON.stringify(relayConfig).includes(inner.key));assert.ok(!JSON.stringify(relayConfig).includes(innerToken));
  const ports=await relay.ask('init',relayConfig);assert.ok(Number.isInteger(ports.outerPort)&&Number.isInteger(ports.ingressPort));assert.equal(ports.outerPort===ports.ingressPort,singlePort);
  const hostConfig={relay:ports,policy,outerCertificate:outer.certificate,registration,innerCertificate:inner.certificate,innerKey:inner.key,scope,innerToken,holdResponse:false};
  assert.ok(!JSON.stringify(hostConfig).includes(outer.key));
  async function phone(over={}){const f=role(t,'phone'),cfg={relay:ports,policy,scope,certificate:inner.certificate,innerToken,...over};assert.ok(!JSON.stringify(cfg).includes(outer.key)&&!JSON.stringify(cfg).includes(inner.key)&&!JSON.stringify(cfg).includes(registration.secret));const answer=await f.ask('init',cfg);await f.exit;return answer;}
  const denied=role(t,'host');assert.deepEqual(await denied.ask('init',{...hostConfig,registration:{...registration,secret:id()}}),{error:'fixture_denied'});await denied.kill();
  const first=role(t,'host');assert.deepEqual(await first.ask('init',hostConfig),{ready:true});
  // Existing local registration API with no pong (separate manual synthetic
  // reader) cannot take over active host. Heartbeat is actual process traffic.
  await until(async()=>((await relay.ask('status')).heartbeats>=3));assert.ok((await first.ask('status')).heartbeats>=3);
  await wait(2100);assert.equal((await first.ask('status')).state,'active','heartbeat survives idle beyond old next() timeout');
  assert.deepEqual(await phone(),{ok:true});assert.equal((await first.ask('status')).requests,1);
  assert.deepEqual(await phone({innerToken:id()}),{error:'fixture_denied'});assert.deepEqual(await phone({certificate:wrongInner.certificate,scope:{...scope,innerTlsFingerprint:pin(wrongInner.certificate)}}),{error:'fixture_denied'});assert.equal((await first.ask('status')).requests,1);
  assert.equal((await relay.ask('status')).markerSeen,false);await first.kill();await until(async()=>{const s=await relay.ask('status');return s.controls===0&&s.active===0&&s.pending===0;});
  // Authenticated inner request received but no response: kill host process,
  // client reports failure; relay cannot replay, next host starts at zero.
  const held=role(t,'host');assert.deepEqual(await held.ask('init',{...hostConfig,holdResponse:true}),{ready:true});
  const pending=phone();await until(async()=>((await held.ask('status')).requests===1));await held.kill();assert.deepEqual(await pending,{error:'fixture_denied'});
  await until(async()=>{const s=await relay.ask('status');return s.controls===0&&s.active===0&&s.pending===0;});
  const second=role(t,'host');assert.deepEqual(await second.ask('init',hostConfig),{ready:true});await wait(250);assert.equal((await second.ask('status')).requests,0);assert.deepEqual(await phone(),{ok:true});assert.equal((await second.ask('status')).requests,1);assert.equal((await relay.ask('status')).markerSeen,false);
  await second.ask('close');await second.exit;await until(async()=>((await relay.ask('status')).controls===0));
  // Explicit synthetic registration which withholds heartbeat cannot survive.
  const silent=await fixtureRegister({relay:ports,policy,certificate:outer.certificate,registration,respondHeartbeat:false});t.after(()=>silent.close());
  await untilSilentClosed(relay,silent.socket,singlePort);
  if(singlePort){const s=await relay.ask('status');assert.ok(s.controlHints>0&&s.routeHints>0);assert.equal(s.active,0);}
  await relay.ask('close');await relay.exit;
});
