// Synthetic subprocess fixture only. No production state, file reads, external
// dial targets or key forwarding. Parent supplies each role's own credential
// material over its inherited private IPC channel. All sockets are loopback.
import tls from 'node:tls';
import {createHash, randomBytes} from 'node:crypto';
import {once} from 'node:events';
import {createLocalRelay, connectHost, routePhone, connectPinned} from '../services/relay/local_splice.mjs';

const role = process.argv[2];
const digest = bytes => createHash('sha256').update(bytes).digest('hex');
const deadline = (promise, ms = 1500) => {
  let timer;
  return Promise.race([
    promise,
    new Promise((_, reject) => { timer = setTimeout(() => reject(Error('fixture deadline')), ms); }),
  ]).finally(() => clearTimeout(timer));
};
const exact = (obj, keys) => {
  if (!obj || typeof obj !== 'object' || Object.keys(obj).length !== keys.length ||
      keys.some(key => !Object.hasOwn(obj, key))) throw Error('unexpected fixture configuration');
};

async function runRelay(config) {
  exact(config, ['key', 'certificate', 'hostId', 'hostSecret']);
  let opaqueBytes = 0;
  const relay = await createLocalRelay({
    key:config.key, certificate:config.certificate,
    hosts:new Map([[config.hostId, config.hostSecret]]),
    attachMs:1200,
    // Only aggregate ciphertext length is retained, never keys or payload.
    onOpaqueBytes:chunk => { opaqueBytes += chunk.length; },
  });
  return {
    ready:{hostPort:relay.hostPort, phonePort:relay.phonePort},
    status:() => ({...relay.status(), opaqueBytes}),
    close:() => relay.close(),
  };
}

async function runHost(config) {
  exact(config, ['key', 'certificate', 'relayPort', 'relayTrust', 'hostId', 'hostSecret', 'replyMode']);
  if (!['reply', 'hold'].includes(config.replyMode)) throw Error('invalid fixture reply mode');
  let messages = 0, lastDigest = null;
  const sockets = new Set();
  const target = tls.createServer({
    key:config.key, cert:config.certificate, minVersion:'TLSv1.2',
  }, socket => {
    let buffer = Buffer.alloc(0);
    socket.on('data', chunk => {
      buffer = Buffer.concat([buffer, chunk]);
      if (buffer.length > 256) { socket.destroy(); return; }
      const end = buffer.indexOf(10);
      if (end < 0) return;
      const body = buffer.subarray(0, end).toString('ascii');
      if (!/^fixture-[a-f0-9]{64}$/.test(body) || end+1 !== buffer.length) {
        socket.destroy();
        return;
      }
      messages++;
      lastDigest = digest(body);
      buffer = Buffer.alloc(0);
      if (config.replyMode === 'reply') socket.write('reply:' + body + '\n');
    });
  });
  target.on('connection', socket => {
    sockets.add(socket);
    socket.on('error', () => {});
    socket.once('close', () => sockets.delete(socket));
  });
  target.listen(0, '127.0.0.1');
  await once(target, 'listening');
  let tunnel;
  try {
    tunnel = await connectHost({
      relay:{hostPort:config.relayPort, trust:config.relayTrust},
      id:config.hostId, secret:config.hostSecret, targetPort:target.address().port,
    });
  } catch {
    for (const socket of sockets) socket.destroy();
    await new Promise(resolve => target.close(resolve));
    throw Error('host registration denied');
  }
  return {
    ready:{},
    status:() => ({messages, lastDigest, connections:sockets.size}),
    close:async () => {
      tunnel.close();
      for (const socket of sockets) socket.destroy();
      await new Promise(resolve => target.close(resolve));
    },
  };
}

async function runPhone(config) {
  exact(config, ['relayPort', 'hostId', 'hostTrust']);
  const raw = await routePhone({relay:{phonePort:config.relayPort}, id:config.hostId});
  const socket = await connectPinned({socket:raw, ...config.hostTrust});
  let closed = false, sends = 0;
  socket.once('close', () => { closed = true; });
  return {
    ready:{},
    status:() => ({closed:closed || socket.destroyed, sends}),
    send:async () => {
      if (closed || socket.destroyed || sends !== 0) throw Error('phone has no usable unsent request');
      // Plaintext originates inside the phone process and is never passed by IPC.
      const body = 'fixture-' + randomBytes(32).toString('hex');
      sends++;
      let buffer = Buffer.alloc(0);
      let onData, onClose, onError;
      const response = new Promise((resolve, reject) => {
        onData = chunk => {
          buffer = Buffer.concat([buffer, chunk]);
          if (buffer.length > 256) { reject(Error('fixture response overflow')); return; }
          const end = buffer.indexOf(10);
          if (end < 0) return;
          if (end+1 !== buffer.length || buffer.toString('ascii') !== 'reply:' + body + '\n') {
            reject(Error('fixture response differs'));
            return;
          }
          resolve({requestDigest:digest(body), replyVerified:true});
        };
        onClose = () => reject(Error('fixture stream closed'));
        onError = () => reject(Error('fixture stream error'));
        socket.on('data', onData);
        socket.once('close', onClose);
        socket.once('error', onError);
      });
      try {
        socket.write(body + '\n');
        return await deadline(response);
      } finally {
        socket.removeListener('data', onData);
        socket.removeListener('close', onClose);
        socket.removeListener('error', onError);
      }
    },
    close:async () => { socket.destroy(); },
  };
}

const start = {relay:runRelay, host:runHost, phone:runPhone}[role];
if (!start || !process.send) process.exit(2);
let service, stopping = false;
const stop = async () => {
  if (stopping) return;
  stopping = true;
  try { await deadline(service?.close?.() ?? Promise.resolve()); } catch {}
  process.exit(0);
};
process.once('disconnect', () => void stop());
process.on('message', async msg => {
  try {
    if (msg.command === 'init' && !service) {
      service = await start(msg.config);
      process.send({rid:msg.rid, ok:true, value:{role, pid:process.pid, ...service.ready}});
      return;
    }
    if (msg.command === 'status' && service) {
      process.send({rid:msg.rid, ok:true, value:service.status()});
      return;
    }
    if (msg.command === 'send' && role === 'phone' && service) {
      process.send({rid:msg.rid, ok:true, value:await service.send()});
      return;
    }
    if (msg.command === 'stop') { await stop(); return; }
    throw Error('fixture command denied');
  } catch {
    // Never echo exception messages, configs, plaintext, or key material.
    if (process.connected) process.send({rid:msg.rid, ok:false});
  }
});
