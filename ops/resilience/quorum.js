import { hash, number, LIMITS } from '../ledger.js';
const RPC_DOWN=new Set(['NETWORK_ERROR','TIMEOUT','SERVER_ERROR','ECONNREFUSED','ECONNRESET','ETIMEDOUT','EAI_AGAIN','ENOTFOUND']);
export class RpcFault extends Error {constructor(code){super(code);this.code=code;}}
const disagree=()=>{throw new RpcFault('RPC_DISAGREEMENT');};
const unavailable=()=>{throw new RpcFault('RPC_QUORUM_UNAVAILABLE');};
function canon(x){if(typeof x==='bigint')return x.toString();if(typeof x==='string')return /^0x[0-9a-f]+$/i.test(x)?x.toLowerCase():x;if(x===null||typeof x==='boolean'||typeof x==='number')return x;if(Array.isArray(x))return x.map(canon);if(x&&typeof x==='object')return Object.fromEntries(Object.keys(x).sort().map(k=>[k,canon(x[k])]));throw Error('Invalid RPC result');}
const same=(a,b)=>JSON.stringify(canon(a))===JSON.stringify(canon(b));
const blockValue=b=>({number:number(b.number),hash:hash(b.hash),timestamp:number(b.timestamp)});
async function bounded(fn,ms){let timer;try{return await Promise.race([Promise.resolve().then(fn),new Promise((_,r)=>{timer=setTimeout(()=>r(new RpcFault('TIMEOUT')),ms);})]);}finally{clearTimeout(timer);}}
export function validateRpcEndpoints(raw,chainId){
 const urls=typeof raw==='string'?JSON.parse(raw):raw;if(!Array.isArray(urls)||urls.length<2||urls.length>3)throw Error('Configure 2 or 3 independent RPC endpoints');
 const parsed=urls.map(s=>{if(typeof s!=='string'||s.length>2048)throw Error('Invalid RPC URL');const u=new URL(s);if(u.username||u.password||u.hash)throw Error('Invalid RPC URL');const local=['127.0.0.1','localhost','[::1]'].includes(u.hostname);if(u.protocol!=='https:'&&!(local&&chainId==='31337'&&u.protocol==='http:'))throw Error('RPC HTTPS required');return u;});
 const identities=parsed.map(u=>chainId==='31337'?u.origin:u.hostname.toLowerCase().replace(/\.$/,''));if(new Set(identities).size!==parsed.length)throw Error('RPC endpoints must be distinct');return parsed.map(u=>u.href);
}
export class QuorumReader {
 constructor(readers,{timeoutMs=120000,maxHeadSkew=128}={}){if(!Array.isArray(readers)||readers.length<2||readers.length>3||new Set(readers).size!==readers.length||!Number.isSafeInteger(timeoutMs)||timeoutMs<100||timeoutMs>180000||!Number.isSafeInteger(maxHeadSkew)||maxHeadSkew<0||maxHeadSkew>1024)throw Error('Invalid RPC quorum policy');this.readers=readers;this.required=Math.floor(readers.length/2)+1;this.timeoutMs=timeoutMs;this.maxHeadSkew=maxHeadSkew;this.members=null;this.skew=0;}
 async open(binding){if(this.members)throw Error('Quorum session already opened');const results=await Promise.allSettled(this.readers.map(r=>bounded(()=>r.assertBinding(binding),this.timeoutMs)));const active=[];for(let n=0;n<results.length;n++){const v=results[n];if(v.status==='fulfilled')active.push(this.readers[n]);else if(!RPC_DOWN.has(v.reason?.code))disagree();}if(active.length<this.required)unavailable();this.members=active;}
 async all(method,args){if(!this.members)throw Error('Quorum session not opened');const results=await Promise.allSettled(this.members.map(r=>bounded(()=>r[method](...args),this.timeoutMs)));if(results.some(x=>x.status==='rejected'&&!RPC_DOWN.has(x.reason?.code)))disagree();if(results.some(x=>x.status==='rejected'))unavailable();return results.map(x=>x.value);}
 async equal(method,args,normalize=v=>v){const result=(await this.all(method,args)).map(normalize);if(result.slice(1).some(v=>!same(result[0],v)))disagree();return result[0];}
 async assertBinding(binding){await this.all('assertBinding',[binding]);}
 async block(tag){if(typeof tag==='string'){if(!['finalized','safe','latest'].includes(tag))throw Error('Invalid block tag');const heads=(await this.all('block',[tag])).map(blockValue);const heights=heads.map(x=>x.number),min=Math.min(...heights);this.skew=Math.max(...heights)-min;if(this.skew>this.maxHeadSkew)disagree();const result=await this.block(min);for(const head of heads)if(head.number===min&&!same(head,result))disagree();return result;}const result=await this.equal('block',[tag],blockValue);if(result.number!==tag)disagree();return result;}
 async events(binding,from,to){return this.equal('events',[binding,from,to],events=>{if(!Array.isArray(events)||events.length>LIMITS.events)throw Error('Event capacity exceeded');return [...events].sort((a,b)=>a.block-b.block||a.index-b.index);});}
 async snapshot(binding,head){return this.equal('snapshot',[binding,head]);}
 async balance(binding,account,head){return this.equal('balance',[binding,account,head]);}
 async request(binding,id,head){return this.equal('request',[binding,id,head]);}
 evidence(){return{configured:this.readers.length,available:this.members?.length??0,required:this.required,degraded:(this.members?.length??0)<this.readers.length,headSkew:this.skew,policy:'fixed-session-majority-with-no-observed-dissent'};}
}
