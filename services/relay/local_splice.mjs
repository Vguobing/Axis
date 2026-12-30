// OFFLINE ONLY: byte-transparent, explicit selector proof. No app integration,
// public listener, account or deployment. Both listener addresses hardcoded
// loopback, ephemeral ports. Selector is not production SNI; host auth is a
// separately provisioned synthetic secret over pinned outer TLS.
import net from 'node:net';
import tls from 'node:tls';
import { randomBytes,timingSafeEqual,createHash,X509Certificate } from 'node:crypto';
import { once } from 'node:events';
const hex=(v,n)=>typeof v==='string'&&v.length===n&&/^[0-9a-f]+$/.test(v);
const random=()=>randomBytes(32).toString('hex');
const equal=(a,b)=>hex(a,64)&&hex(b,64)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
export const pin=cert=>createHash('sha256').update(new X509Certificate(cert).raw).digest('hex');
const reject=()=>Error('relay_denied');
function line(socket,max=512,deadline=1000){
  return new Promise((resolve,rejectLine)=>{
    let bytes=Buffer.alloc(0);const timer=setTimeout(()=>done(rejectLine,reject()),deadline);
    const done=(fn,value)=>{clearTimeout(timer);socket.removeListener('data',data);socket.removeListener('close',closed);socket.removeListener('error',closed);socket.pause();fn(value);};
    const closed=()=>done(rejectLine,reject());
    const data=chunk=>{
      bytes=Buffer.concat([bytes,chunk]);const end=bytes.indexOf(10);
      if(end<0){if(bytes.length>max)done(rejectLine,reject());return;}
      if(end>max){done(rejectLine,reject());return;}
      const text=bytes.subarray(0,end).toString('ascii');
      if(!/^[A-Z0-9a-f ]+$/.test(text)){done(rejectLine,reject());return;}
      const remainder=bytes.subarray(end+1);done(resolve,text);if(remainder.length)socket.unshift(remainder);
    };
    socket.on('data',data);socket.once('close',closed);socket.once('error',closed);socket.resume();
  });
}
function tracked(server,set,max){server.on('connection',s=>{s.on('error',()=>{});if(set.size>=max){s.destroy();return;}set.add(s);s.setTimeout(3000,()=>s.destroy());s.once('close',()=>set.delete(s));});}
async function bind(server){server.listen(0,'127.0.0.1');await once(server,'listening');return server.address().port;}
function closeServer(s){return new Promise(resolve=>s.close(()=>resolve()));}
export async function connectPinned({port,certificate,fingerprint,servername,socket}){
  const conn=tls.connect({...(socket?{socket}:{host:'127.0.0.1',port}),servername,ca:certificate,rejectUnauthorized:true,minVersion:'TLSv1.2',checkServerIdentity:(_host,peer)=>{
    const err=tls.checkServerIdentity(servername,peer);if(err)return err;
    if(!equal(createHash('sha256').update(peer.raw).digest('hex'),fingerprint))return reject();
  }});conn.on('error',()=>{});
  const timer=setTimeout(()=>conn.destroy(reject()),1000);
  try{await once(conn,'secureConnect');if(!conn.authorized||!equal(createHash('sha256').update(conn.getPeerCertificate().raw).digest('hex'),fingerprint))throw reject();return conn;}
  catch{conn.destroy();throw reject();}finally{clearTimeout(timer);}
}
export async function createLocalRelay({key,certificate,hosts,maxStreams=4,attachMs=500,maxBytes=1024*1024,onOpaqueBytes=()=>{}}){
  // Trusted fixture supplies preauthorized host registration credentials.
  if(!(hosts instanceof Map)||hosts.size>16||![...hosts].every(([id,secret])=>hex(id,32)&&hex(secret,64)))throw reject();
  const registered=new Map(),pending=new Map(),streams=new Set(),sockets=new Set();let closed=false;
  const endPair=(p)=>{clearTimeout(p.timer);pending.delete(p.ticket);streams.delete(p);p.phone.destroy();p.host?.destroy();};
  const unregister=(id,control)=>{if(registered.get(id)!==control)return;registered.delete(id);for(const p of [...pending.values(),...streams])if(p.id===id)endPair(p);};
  const hostServer=tls.createServer({key,cert:certificate,minVersion:'TLSv1.2',handshakeTimeout:1000},async s=>{
    s.on('error',()=>{});
    try{
      const command=(await line(s)).split(' '),[kind,id,secret,ticket]=command;
      if(closed||!hex(id,32)||!equal(hosts.get(id),secret))throw reject();
      if(kind==='REGISTER'&&command.length===3){if(registered.has(id))throw reject();registered.set(id,s);s.once('close',()=>unregister(id,s));s.setTimeout(0);s.write('OK\n');s.resume();s.on('data',()=>s.destroy());return;}
      if(kind!=='ATTACH'||command.length!==4||!hex(ticket,64))throw reject();
      const p=pending.get(ticket);if(!p||p.id!==id||registered.get(id)!==p.control||p.phone.destroyed)throw reject();
      pending.delete(ticket);clearTimeout(p.timer);p.host=s;streams.add(p);
      s.write('OK\n');p.phone.write('OK\n');
      let total=0;const count=chunk=>{total+=chunk.length;onOpaqueBytes(Buffer.from(chunk));if(total>maxBytes)endPair(p);};
      p.phone.on('data',count);s.on('data',count);p.phone.once('close',()=>endPair(p));s.once('close',()=>endPair(p));
      p.phone.pipe(s).pipe(p.phone);p.phone.resume();s.resume();
    }catch{s.destroy();}
  });
  const phoneServer=net.createServer(async phone=>{
    phone.on('error',()=>{});
    try{
      const command=(await line(phone)).split(' '),[kind,id]=command,control=registered.get(id);
      if(closed||kind!=='ROUTE'||command.length!==2||!control||control.destroyed||pending.size+streams.size>=maxStreams)throw reject();
      const ticket=random(),p={id,ticket,control,phone,host:null};pending.set(ticket,p);p.timer=setTimeout(()=>endPair(p),attachMs);
      phone.once('close',()=>endPair(p));control.write(`STREAM ${ticket}\n`);
    }catch{phone.destroy();}
  });
  tracked(hostServer,sockets,32);tracked(phoneServer,sockets,32);
  const hostPort=await bind(hostServer),phonePort=await bind(phoneServer);
  return {hostPort,phonePort,status:()=>({registered:registered.size,pending:pending.size,streams:streams.size}),async close(){closed=true;for(const p of [...pending.values(),...streams])endPair(p);for(const s of sockets)s.destroy();await Promise.all([closeServer(hostServer),closeServer(phoneServer)]);}};
}
export async function connectHost({relay,id,secret,targetPort,onTicket=()=>{}}){
  const control=await connectPinned({port:relay.hostPort,...relay.trust});control.write(`REGISTER ${id} ${secret}\n`);
  if(await line(control)!=='OK')throw reject();const active=new Set();let stopped=false;
  async function attach(ticket){
    let outer,local;try{
      onTicket(ticket);outer=await connectPinned({port:relay.hostPort,...relay.trust});active.add(outer);
      local=net.connect(targetPort,'127.0.0.1');local.on('error',()=>{});active.add(local);await once(local,'connect');
      if(stopped)throw reject();outer.write(`ATTACH ${id} ${secret} ${ticket}\n`);if(await line(outer)!=='OK')throw reject();
      outer.once('close',()=>{active.delete(outer);local.destroy();});local.once('close',()=>{active.delete(local);outer.destroy();});outer.pipe(local).pipe(outer);outer.resume();local.resume();
    }catch{outer?.destroy();local?.destroy();if(outer)active.delete(outer);if(local)active.delete(local);}
  }
  void (async()=>{try{while(!stopped){const [kind,ticket]= (await line(control,512,30000)).split(' ');if(kind!=='STREAM'||!hex(ticket,64))throw reject();void attach(ticket);}}catch{control.destroy();for(const s of active)s.destroy();}})();
  return {close(){stopped=true;control.destroy();for(const s of active)s.destroy();}};
}
export async function routePhone({relay,id}){
  const raw=net.connect(relay.phonePort,'127.0.0.1');raw.on('error',()=>{});await once(raw,'connect');
  raw.write(`ROUTE ${id}\n`);try{if(await line(raw)!=='OK')throw reject();return raw;}catch{raw.destroy();throw reject();}
}
