// M4 isolated synthetic read-only contract. No live integration, network, storage,
// discovery, credential handling or invocation. The host must authenticate and
// derive the authorized scope before constructing any future real adapter.
// A supplied scope or cursor is NOT an authorization grant.
import { randomUUID } from 'node:crypto';

const SCOPE_KEYS=['engineId','projectId','sessionId'];
const SYNTHETIC_ENGINE='synthetic-engine';
const ID=/^[A-Za-z0-9_-]{1,128}$/;
const isRecord=value=>value!==null&&typeof value==='object'&&
  [Object.prototype,null].includes(Object.getPrototypeOf(value));
const hasOwn=(value,key)=>Object.prototype.hasOwnProperty.call(value,key);

function normalizeScope(value){
  if(!isRecord(value)||Reflect.ownKeys(value).length!==SCOPE_KEYS.length||
    SCOPE_KEYS.some(key=>!hasOwn(value,key)))
    throw new TypeError('Invalid engine scope');
  const copy={engineId:value.engineId,projectId:value.projectId,sessionId:value.sessionId};
  if(copy.engineId!==SYNTHETIC_ENGINE||
    SCOPE_KEYS.some(key=>typeof copy[key]!=='string'||!ID.test(copy[key])))
    throw new TypeError('Invalid engine scope');
  return Object.freeze(copy);
}

export function createSyntheticEngineReadAdapter(grantedScope){
  const scope=normalizeScope(grantedScope);
  const streamId=randomUUID();
  const statuses=['idle','running','completed'];
  const events=Object.freeze(statuses.map((status,i)=>Object.freeze({seq:i+1,status})));
  const session=Object.freeze({
    scope,
    source:'synthetic',
    integrationStatus:'not_connected',
    observedStatus:statuses.at(-1),
    model:Object.freeze({status:'unknown',name:null}),
    usage:Object.freeze({status:'unknown',used:null,limit:null}),
    capabilities:Object.freeze({
      readSession:'synthetic_only',readEvents:'synthetic_only',
      sendMessage:'not_supported',approveAction:'not_supported',
    }),
  });
  function authorize(requestedScope){
    const requested=normalizeScope(requestedScope);
    if(SCOPE_KEYS.some(key=>requested[key]!==scope[key]))
      throw new Error('Engine scope mismatch');
  }
  // The offset only selects within this already scoped, immutable fixture.
  // Stream IDs intentionally differ between adapter constructions. Stale cursors
  // must be rejected and explicitly restarted, never silently reset.
  function parseCursor(cursor){
    if(cursor===null)return 0;
    if(typeof cursor!=='string'||!cursor.startsWith(streamId+'.'))
      throw new TypeError('Invalid event cursor');
    const raw=cursor.slice(streamId.length+1);
    if(!/^(0|[1-9][0-9]*)$/.test(raw))
      throw new TypeError('Invalid event cursor');
    const offset=Number(raw);
    if(!Number.isSafeInteger(offset)||offset>events.length)
      throw new TypeError('Invalid event cursor');
    return offset;
  }
  function readSession(requestedScope){
    authorize(requestedScope);
    return session;
  }
  function readEvents(request){
    if(!isRecord(request)||!hasOwn(request,'scope')||
      Reflect.ownKeys(request).some(k=>!['scope','cursor','limit'].includes(k)))
      throw new TypeError('Invalid event request');
    authorize(request.scope);
    const limit=hasOwn(request,'limit')?request.limit:50;
    if(!Number.isSafeInteger(limit)||limit<1||limit>100)
      throw new TypeError('Invalid event limit');
    const offset=parseCursor(hasOwn(request,'cursor')?request.cursor:null);
    const page=Object.freeze(events.slice(offset,offset+limit));
    const end=offset+page.length;
    return Object.freeze({
      scope,source:'synthetic',events:page,
      nextCursor:streamId+'.'+end,hasMore:end<events.length,
    });
  }
  return Object.freeze({readSession,readEvents});
}
