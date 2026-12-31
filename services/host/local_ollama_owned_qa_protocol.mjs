// Pure parsing/validation for the explicit trusted-local QA runtime.
// No network access, execution authority or caller-supplied endpoint.
export function strictOwnedQaJSON(buffer,{maxNodes=16384,maxDepth=32}={}) {
  if(buffer.length>=3&&buffer[0]===0xef&&buffer[1]===0xbb&&buffer[2]===0xbf)throw Error('JSON BOM');
  const source=new TextDecoder('utf-8',{fatal:true}).decode(buffer);let at=0,count=0;
  const ws=()=>{while(at<source.length&&/[\t\r\n ]/.test(source[at]))at++;};
  const take=c=>{ws();if(source[at++]!==c)throw Error('JSON syntax');};
  function string(){ws();let begin=at;take('"');while(at<source.length){const c=source[at++];if(c==='\\'){if(at>=source.length)throw Error('JSON escape');at++;}else if(c==='"'){const s=JSON.parse(source.slice(begin,at));if(Buffer.from(s).toString('utf8')!==s)throw Error('JSON Unicode');return s;}}throw Error('JSON string');}
  function value(depth){if(++count>maxNodes||depth>maxDepth)throw Error('JSON complexity');ws();if(source[at]==='{'){at++;ws();const keys=new Set();if(source[at]==='}'){at++;return;}for(;;){const k=string();if(keys.has(k))throw Error('JSON duplicate key');keys.add(k);take(':');value(depth+1);ws();if(source[at]==='}'){at++;return;}take(',');}}if(source[at]==='['){at++;ws();if(source[at]===']'){at++;return;}for(;;){value(depth+1);ws();if(source[at]===']'){at++;return;}take(',');}}if(source[at]==='"'){string();return;}const t=/^(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)/.exec(source.slice(at));if(!t)throw Error('JSON value');at+=t[0].length;}
  value(0);ws();if(at!==source.length)throw Error('JSON trailing');return JSON.parse(source);
}
export function ownedQaHeadersOK(r,max){
  const counts=Object.create(null);
  for(let i=0;i<r.rawHeaders.length;i+=2){const k=r.rawHeaders[i].toLowerCase();counts[k]=(counts[k]??0)+1;}
  const h=r.headers,l=h['content-length'];
  return r.statusCode===200&&['content-length','transfer-encoding','content-type','content-encoding','trailer'].every(k=>(counts[k]??0)<=1)&&
    !counts.trailer&&!(counts['content-length']&&counts['transfer-encoding'])&&!!(counts['content-length']||counts['transfer-encoding'])&&
    typeof h['content-type']==='string'&&/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(h['content-type'])&&
    (!h['content-encoding']||h['content-encoding']==='identity')&&(!h['transfer-encoding']||h['transfer-encoding']==='chunked')&&
    (l===undefined||(/^(0|[1-9][0-9]{0,6})$/.test(l)&&Number(l)<=max));
}
const exact=(o,required,optional=[])=>o&&Object.getPrototypeOf(o)===Object.prototype&&required.every(k=>Object.hasOwn(o,k))&&Object.keys(o).every(k=>required.includes(k)||optional.includes(k));
export function validOwnedQaText(s,bytes,units){return typeof s==='string'&&s.trim().length>0&&s.length<=units&&Buffer.byteLength(s)<=bytes&&Buffer.from(s).toString('utf8')===s&&!/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069\ufeff]/.test(s);}
export function ownedQaChatEnvelope(r,model){
  const metrics=['total_duration','load_duration','prompt_eval_count','prompt_eval_cached_count','prompt_eval_duration','eval_count','eval_duration'];
  if(!exact(r,['model','created_at','message','done','done_reason','eval_count'],metrics)||r.model!==model||
    typeof r.created_at!=='string'||!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?Z$/.test(r.created_at)||!Number.isFinite(Date.parse(r.created_at))||
    r.done!==true||!['stop','length'].includes(r.done_reason)||!exact(r.message,['role','content'])||r.message.role!=='assistant'||
    !validOwnedQaText(r.message.content,8192,2000)||!Number.isSafeInteger(r.eval_count)||r.eval_count<1||r.eval_count>128||
    metrics.some(k=>Object.hasOwn(r,k)&&(!Number.isSafeInteger(r[k])||r[k]<0))||
    (Object.hasOwn(r,'prompt_eval_cached_count')&&(r.prompt_eval_cached_count>1024||(Object.hasOwn(r,'prompt_eval_count')&&r.prompt_eval_cached_count>r.prompt_eval_count))))
    throw Error('unproved completion');
  return Object.freeze({reply:r.message.content,generatedTokens:r.eval_count,doneReason:r.done_reason});
}
