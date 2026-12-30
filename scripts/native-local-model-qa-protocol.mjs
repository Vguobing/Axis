// Pure synthetic receipt state machine, no app launch or I/O. Receiver
// separately authenticates actual local file ownership and dummy traffic.
// Nonce prevents accidental stale session acceptance, not malicious same-user
// forgery. No file/path/user text is accepted in receipts.
export const MODEL_LIGHT='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
export const MODEL_BYTES=491400064;
export const MAX_RECEIPT_BYTES=22000;
const deny=()=>{throw Error('Invalid local-model QA receipt');};
const hex64=x=>typeof x==='string'&&/^[0-9a-f]{64}$/.test(x);
const integer=x=>/^(?:0|[1-9][0-9]{0,15})$/.test(x)&&Number.isSafeInteger(Number(x));
const reasonOK=x=>/^[a-z_]{1,64}$/.test(x);
export function createSyntheticQAProtocol(nonce,modelHash=MODEL_LIGHT){
  if(!hex64(nonce)||modelHash!==MODEL_LIGHT)deny();
  let stage='waiting-probe';
  function accept(line){
    if(typeof line!=='string'||line.length>17000||!/^AXIS_QA1 [ -~]+$/.test(line))deny();
    const parts=line.split(' ');
    const [prefix,kind,n,h,...values]=parts;
    if(prefix!=='AXIS_QA1'||n!==nonce||h!==modelHash)deny();
    if(kind==='FAIL'&&values.length===1&&reasonOK(values[0])&&!['failed','complete'].includes(stage)){
      stage='failed';return {kind:'fail',reason:values[0]};
    }
    if(kind==='PROBE'&&stage==='waiting-probe'&&values.length===5&&values.every(x=>x==='EPERM'||x==='EACCES')){
      stage='probe-seen';return {kind:'probe',denials:Object.freeze(values)};
    }
    if(kind==='SELECTED'&&stage==='granted'&&values.length===3&&values.every(integer)&&
      Number(values[0])===MODEL_BYTES&&Number(values[1])>=Number(values[2])&&
      Number(values[2])===MODEL_BYTES+Math.floor(1.5*1073741824)+2*1073741824){
      stage='selected';return {kind:'selected',bytes:Number(values[0]),available:Number(values[1]),required:Number(values[2])};
    }
    if(kind==='RUN'&&stage==='selected'&&values.length===0){stage='running';return {kind:'run'};}
    if(kind==='RESULT'&&stage==='running'&&values.length===3&&integer(values[0])&&Number(values[0])>=1&&Number(values[0])<=32&&
      ['0','1'].includes(values[1])&&/^[0-9a-f]{2,16384}$/.test(values[2])&&values[2].length%2===0){
      const output=Buffer.from(values[2],'hex');const exact=values[1]==='1'&&
        /^\s*42\s*$/.test(output.toString('latin1'))&&output.every(x=>x===32||x===9||x===10||x===13||x===52||x===50);
      stage=exact?'complete':'failed';
      return {kind:'result',generated:Number(values[0]),eog:values[1]==='1',exact};
    }
    deny();
  }
  function grant(counts){
    if(stage!=='probe-seen'||!Array.isArray(counts)||counts.length!==5||!counts.every(x=>x===1))deny();
    stage='granted';return `AXIS_QA1 GRANT ${nonce} ${modelHash}\n`;
  }
  return Object.freeze({accept,grant,get stage(){return stage;}});
}
