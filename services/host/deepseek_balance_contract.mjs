// First external provider balance read contract; not imported by production.
// Official API: https://api-docs.deepseek.com/api/get-user-balance/
// Terms: https://cdn.deepseek.com/policies/en-US/deepseek-open-platform-terms-of-service.html
// A provider API key may also have paid inference capability. Only Axis's
// trusted native broker is limited to the balance GET. This is not a provider
// restricted key, a subscription meter, a free-use proof or authorization to
// call the API. Neither host/UI nor journal receives a secret from that broker.
const URL='https://api.deepseek.com/user/balance',SOURCE='deepseek_user_balance';
const MAX_BYTES=16*1024,MAX_ACCOUNTS=128,STALE_AFTER_MS=5*60*1000;
const UUID='[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}';
const ACCOUNT=new RegExp('^account-'+UUID+'$'),CREDENTIAL=new RegExp('^nativecred-'+UUID+'$');
const CONSENT=new RegExp('^'+UUID+'$'),HEX=/^[a-f0-9]{64}$/;
const match=(v,re)=>typeof v==='string'&&re.exec(v)?.[0]===v;
const time=v=>Number.isSafeInteger(v)&&v>=0&&v<=8640000000000000;
const epoch=v=>Number.isSafeInteger(v)&&v>0;
const publicKeys=['provider','accountRef','runtimeId','credentialEpoch'];
const privateKeys=[...publicKeys,'credentialRef','expiresAt'];
function object(v,keys){
  if(!v||typeof v!=='object'||![Object.prototype,null].includes(Object.getPrototypeOf(v)))return null;
  const d=Object.getOwnPropertyDescriptors(v),actual=Reflect.ownKeys(d);
  if(actual.length!==keys.length||keys.some(k=>!Object.hasOwn(d,k)||!Object.hasOwn(d[k],'value')))return null;
  return Object.fromEntries(keys.map(k=>[k,d[k].value]));
}
function authorization(v){
  const a=object(v,privateKeys);
  if(!a||a.provider!=='deepseek'||!match(a.accountRef,ACCOUNT)||!match(a.runtimeId,HEX)||
     !epoch(a.credentialEpoch)||!match(a.credentialRef,CREDENTIAL)||!time(a.expiresAt))return null;
  return Object.freeze(a);
}
function publicScope(a){return Object.freeze(Object.fromEntries(publicKeys.map(k=>[k,a[k]])));}
const same=(a,b)=>!!a&&!!b&&privateKeys.every(k=>a[k]===b[k]);
export class DeepSeekBalanceError extends Error{
  constructor(code){super(code);this.name='DeepSeekBalanceError';this.code=code;}
}
const fail=code=>{throw new DeepSeekBalanceError(code);};

// Bounded duplicate-decoded-key JSON scan before ordinary JSON.parse. Preserve
// provider decimal strings verbatim; never convert via floating point, sum
// currencies, derive a token count or invent an amount from is_available.
function strictJSON(bytes){
  try{
    if(!(bytes instanceof Uint8Array)||bytes.byteLength===0||bytes.byteLength>MAX_BYTES)throw Error();
    const text=new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(bytes);
    let at=0,nodes=0;
    const ws=()=>{while(/[\x09\x0a\x0d\x20]/.test(text[at]??'')&&at<text.length)at++;};
    const take=c=>{ws();if(text[at++]!==c)throw Error();};
    function string(){
      ws();const start=at;take('"');
      while(at<text.length){
        const c=text[at++];
        if(c==='\\'){if(at>=text.length)throw Error();at++;continue;}
        if(c==='"'){
          const s=JSON.parse(text.slice(start,at));if(!s.isWellFormed())throw Error();return s;
        }
      }
      throw Error();
    }
    function scan(depth){
      if(depth>5||++nodes>64)throw Error();ws();
      const c=text[at];
      if(c==='{'){
        at++;ws();if(text[at]==='}'){at++;return;}const keys=new Set();
        for(;;){const k=string();if(keys.has(k))throw Error();keys.add(k);take(':');scan(depth+1);ws();if(text[at]==='}'){at++;return;}take(',');}
      }
      if(c==='['){
        at++;ws();if(text[at]===']'){at++;return;}
        for(;;){scan(depth+1);ws();if(text[at]===']'){at++;return;}take(',');}
      }
      if(c==='"'){string();return;}
      const token=/^(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)/.exec(text.slice(at));
      if(!token)throw Error();at+=token[0].length;
    }
    scan(0);ws();if(at!==text.length)throw Error();
    return JSON.parse(text);
  }catch{fail('invalid_response');}
}
const amount=/^-?(?:0|[1-9][0-9]{0,17})(?:\.[0-9]{1,18})?$/;
export function parseDeepSeekBalance(bytes){
  const top=object(strictJSON(bytes),['is_available','balance_infos']);
  if(!top||typeof top.is_available!=='boolean'||!Array.isArray(top.balance_infos)||top.balance_infos.length>2)fail('invalid_response');
  const currencies=new Set(),balances=[];
  for(const row of top.balance_infos){
    const b=object(row,['currency','total_balance','granted_balance','topped_up_balance']);
    if(!b||!['CNY','USD'].includes(b.currency)||currencies.has(b.currency)||
       ![b.total_balance,b.granted_balance,b.topped_up_balance].every(v=>match(v,amount)))fail('invalid_response');
    currencies.add(b.currency);
    balances.push(Object.freeze({currency:b.currency,totalBalance:b.total_balance,grantedBalance:b.granted_balance,toppedUpBalance:b.topped_up_balance}));
  }
  return Object.freeze({apiAvailable:top.is_available,balances:Object.freeze(balances)});
}
function classify(status){
  if(status===401)return 'authentication_denied';
  if(status===403)return 'scope_denied';
  if(status===402)return 'provider_payment_required'; // not a numeric 0
  if(status===408||status===504)return 'provider_timeout';
  if(status===429)return 'rate_limited';
  if(status>=300&&status<400)return 'redirect_denied';
  if(status>=500&&status<=599)return 'provider_unavailable';
  return 'provider_rejected';
}
const outcome=(a,status,observedAt=null,parsed=null)=>Object.freeze({
  ...publicScope(a),source:SOURCE,meter:'api_prepaid_balance',status,observedAt,
  // API returns neither verified account identity/plan nor token use/limits.
  accountIdentity:'not_returned',plan:'unknown',tokenUsage:'unknown',
  apiAvailable:parsed?.apiAvailable??null,balances:parsed?.balances??null,
});
function syncValue(fn,...args){
  try{const v=fn(...args);if(v instanceof Promise){Promise.prototype.then.call(v,undefined,()=>{});return null;}return v;}
  catch{return null;}
}

/**
 * Trusted, authenticated local-host callbacks; never map client-supplied
 * context or refs to authorization blindly. authorize must re-read current
 * policy, consumeConsent must atomically consume a one-shot manual read
 * grant bound to publicScope. privateBroker owns the native secret reference
 * and strict fixed HTTPS request (no key can be returned). No scheduler,
 * account discovery, default CLI token reading or route is wired here.
 */
export function createDeepSeekBalanceContract({authorize,consumeConsent,privateBroker,clock=Date.now,timeoutMs=8000}={}){
  if([authorize,consumeConsent,privateBroker,clock].some(fn=>typeof fn!=='function')||
     !Number.isSafeInteger(timeoutMs)||timeoutMs<1||timeoutMs>15000)fail('invalid_configuration');
  const observations=new Map(),flights=new Map(),revokedEpochs=new Map();
  let last=-1,clockFault=false;
  function now(){
    const t=syncValue(clock);
    if(clockFault||!time(t)||t<last){
      clockFault=true;for(const f of flights.values())f.controller.abort();
      observations.clear();fail('clock_unavailable');
    }
    last=t;return t;
  }
  function current(context,accountRef){
    if(!match(accountRef,ACCOUNT))return null;
    const a=authorization(syncValue(authorize,context,accountRef)),at=now();
    if(!a||a.accountRef!==accountRef||a.expiresAt<=at||
       (revokedEpochs.get(accountRef)??0)>=a.credentialEpoch)return null;
    return a;
  }
  // No I/O; hidden unless an actual current authorization exists. A previous
  // generation's amount is never reused. Expired observations lose amounts.
  function snapshot(context,accountRef){
    const a=current(context,accountRef);if(!a)return null;
    const observed=observations.get(accountRef),at=now();
    if(!observed||!same(observed.binding,a))return outcome(a,'not_queried');
    if(observed.value.observedAt!==null&&at-observed.value.observedAt>STALE_AFTER_MS)
      return outcome(a,'stale',observed.value.observedAt);
    return observed.value;
  }
  async function refresh(context,input){
    const req=object(input,['accountRef','consentId']);
    if(!req||!match(req.accountRef,ACCOUNT)||!match(req.consentId,CONSENT))fail('invalid_request');
    const a=current(context,req.accountRef);if(!a)fail('authorization_denied');
    if(flights.has(a.accountRef))fail('busy');
    if(new Set([...observations.keys(),...flights.keys(),a.accountRef]).size>MAX_ACCOUNTS)fail('capacity');
    if(syncValue(consumeConsent,context,Object.freeze({scope:publicScope(a),consentId:req.consentId}))!==true)
      fail('consent_denied');
    if(!same(current(context,a.accountRef),a))fail('authorization_denied');
    const controller=new AbortController(),flight=Object.freeze({binding:a,controller});
    flights.set(a.accountRef,flight);
    let timer,abortListener;
    const stopped=new Promise((_,reject)=>{
      abortListener=()=>reject(new DeepSeekBalanceError('cancelled'));
      controller.signal.addEventListener('abort',abortListener,{once:true});
    });
    const deadline=new Promise((_,reject)=>{timer=setTimeout(()=>{reject(new DeepSeekBalanceError('timeout'));controller.abort();},timeoutMs);});
    let value;
    try{
      // privateBroker receives only the *opaque native credential reference*
      // and fixed endpoint. It must verify current scope+generation before
      // resolving any secret, honour cancellation, and never mint new auth.
      const raw=await Promise.race([Promise.resolve().then(()=>{
        if(controller.signal.aborted||!same(current(context,a.accountRef),a))fail('authorization_denied');
        return privateBroker(Object.freeze({binding:a,method:'GET',url:URL,timeoutMs,signal:controller.signal}));
      }),stopped,deadline]);
      const r=object(raw,['binding','status','body']);
      if(!r||!same(authorization(r.binding),a)||!Number.isInteger(r.status)||r.status<100||r.status>599||
         !(r.body instanceof Uint8Array)||r.body.byteLength>MAX_BYTES)fail('invalid_response');
      const at=now();
      if(r.status!==200){value=outcome(a,classify(r.status),at);}
      else{
        const parsed=parseDeepSeekBalance(r.body);
        value=outcome(a,parsed.balances.length?'observed':'no_balance_data',at,parsed);
      }
    }catch(error){
      // Native/proxy/server text is never exposed. Only fixed safe codes.
      const code=error instanceof DeepSeekBalanceError&&['invalid_response','timeout','cancelled','authorization_denied'].includes(error.code)?error.code:'transport_unavailable';
      value=outcome(a,code,now());
    }finally{
      clearTimeout(timer);controller.signal.removeEventListener('abort',abortListener);
      if(flights.get(a.accountRef)===flight)flights.delete(a.accountRef);
    }
    if(controller.signal.aborted&&value.status==='cancelled')fail('authorization_denied');
    if(!same(current(context,a.accountRef),a))fail('authorization_denied');
    observations.set(a.accountRef,Object.freeze({binding:a,value}));return value;
  }
  // Trusted policy administration, not an HTTP endpoint. Permanently block
  // this credential generation and abort in-flight read. A later authorized
  // generation is separate; no old callback can resurrect prior amounts.
  function revoke(accountRef,credentialEpoch){
    if(!match(accountRef,ACCOUNT)||!epoch(credentialEpoch))fail('invalid_request');
    if(!revokedEpochs.has(accountRef)&&revokedEpochs.size>=MAX_ACCOUNTS)fail('capacity');
    revokedEpochs.set(accountRef,Math.max(revokedEpochs.get(accountRef)??0,credentialEpoch));
    if((flights.get(accountRef)?.binding.credentialEpoch??Infinity)<=credentialEpoch)flights.get(accountRef).controller.abort();
    if((observations.get(accountRef)?.binding.credentialEpoch??Infinity)<=credentialEpoch)observations.delete(accountRef);
  }
  return Object.freeze({snapshot,refresh,revoke});
}
