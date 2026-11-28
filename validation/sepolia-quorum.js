import {createReadOnlyRpc} from '../scripts/check-glamsterdam-rpc.mjs';
import {inspectSepolia} from '../ops/sepolia-preflight.js';
import {validateRpcEndpoints} from '../ops/resilience/quorum.js';
import {atomicJSON} from '../ops/store.js';
import {pathToFileURL} from 'node:url';
import {setTimeout as delay} from 'node:timers/promises';

class SepoliaPreflightError extends Error {
 constructor(code,context={}){super(code);this.diagnostic={code,...context};}
}
const requireCondition=(ok,code,context)=>{if(!ok)throw new SepoliaPreflightError(code,context);};
const quantity=(value,context)=>{
 requireCondition(typeof value==='string'&&/^0x(?:0|[1-9a-f][0-9a-f]*)$/i.test(value)&&value.length<=66,'INVALID_RPC_QUANTITY',context);
 return BigInt(value);
};
const knownFailures=new Map([
 ['Not Sepolia','WRONG_CHAIN'],['Invalid RPC quantity','INVALID_RPC_QUANTITY'],
 ['Invalid post-activation block','INVALID_BLOCK'],['Stale or inconsistent Sepolia finality','STALE_FINALITY'],
 ['Finalized block changed','BLOCK_CHANGED'],['RPC changed during preflight','CONTEXT_CHANGED']
]);
function classified(error,context,fallback){
 if(error instanceof SepoliaPreflightError){const {code,...details}=error.diagnostic;return new SepoliaPreflightError(code,{...context,...details});}
 const status=/^RPC HTTP failure \(([1-5][0-9]{2})\)$/.exec(error?.message??'');
 const code=status?'RPC_HTTP_FAILURE':knownFailures.get(error?.message)
  ??(['TimeoutError','AbortError'].includes(error?.name)?'RPC_TIMEOUT':/^RPC rejected (eth_chainId|eth_getBlockByNumber)$/.test(error?.message??'')?'RPC_REJECTED':fallback);
 return new SepoliaPreflightError(code,{...context,...(status?{httpStatus:Number(status[1])}:{})});
}
async function boundedCall(rpc,method,params,timeoutMs){
 let timer;
 try{return await Promise.race([rpc(method,params),new Promise((_,reject)=>{timer=setTimeout(()=>reject(new DOMException('RPC deadline exceeded','TimeoutError')),timeoutMs);})]);}
 finally{clearTimeout(timer);}
}
function rpcAt(rpc,provider,phase,retries,overallDeadline){return async(method,params)=>{
 const deadline=Math.min(overallDeadline,performance.now()+45000);
 for(let attempt=1;attempt<=3;attempt++){
  requireCondition(performance.now()<deadline,'RPC_TIMEOUT',{provider,phase,method,attempts:attempt-1});
  try{return await boundedCall(rpc,method,params,Math.min(15000,Math.max(1,deadline-performance.now())));}catch(error){
   const failure=classified(error,{provider,phase,method,attempts:attempt},'RPC_UNAVAILABLE');
   const {code,httpStatus}=failure.diagnostic;
   const transient=code==='RPC_TIMEOUT'||code==='RPC_HTTP_FAILURE'&&[429,502,503,504].includes(httpStatus);
   const backoff=attempt===1?3000:6000;
   if(!transient||attempt===3||performance.now()+backoff>=deadline)throw failure;
   retries[provider-1]++;await delay(backoff);
  }
 }
};}
function normalizedBlock(value,provider,phase){
 const context={provider,phase};
 try{
  requireCondition(value&&typeof value.hash==='string'&&/^0x[0-9a-f]{64}$/i.test(value.hash),'INVALID_COMMON_BLOCK',context);
  return {number:quantity(value.number),hash:value.hash.toLowerCase(),timestamp:quantity(value.timestamp)};
 }catch(error){throw classified(error,context,'INVALID_COMMON_BLOCK');}
}
const sameBlock=(a,b)=>a.number===b.number&&a.hash===b.hash&&a.timestamp===b.timestamp;

// All configured endpoints must agree; no retry can erase an observed dissent.
export async function compareSepolia(rpcs,{now=Math.floor(Date.now()/1000),maxSkew=128}={}){
 requireCondition(Array.isArray(rpcs)&&rpcs.length>=2&&rpcs.length<=3&&rpcs.every(r=>typeof r==='function')&&new Set(rpcs).size===rpcs.length,'INVALID_PROVIDERS');
 requireCondition(Number.isSafeInteger(now)&&now>=0&&Number.isSafeInteger(maxSkew)&&maxSkew>=0&&maxSkew<=128,'INVALID_POLICY');
 const retries=rpcs.map(()=>0),deadline=performance.now()+180000;
 const reports=await Promise.all(rpcs.map(async(rpc,index)=>{
  try{return await inspectSepolia(rpcAt(rpc,index+1,'inspect',retries,deadline),{now,requirePricing:false});}
  catch(error){throw classified(error,{provider:index+1,phase:'inspect'},'INVALID_RPC_RESULT');}
 }));
 const heights=reports.map(r=>BigInt(r.finalized.number));
 const min=heights.reduce((a,b)=>a<b?a:b),max=heights.reduce((a,b)=>a>b?a:b);
 requireCondition(max-min<=BigInt(maxSkew),'FINALIZED_HEAD_SKEW',{phase:'compare'});
 const tag='0x'+min.toString(16);
 const blocks=await Promise.all(rpcs.map(async(rpc,index)=>normalizedBlock(await rpcAt(rpc,index+1,'common',retries,deadline)('eth_getBlockByNumber',[tag,false]),index+1,'common')));
 const block=blocks[0];
 requireCondition(block.number===min&&block.timestamp<=BigInt(now+60)&&BigInt(now)-block.timestamp<=2400n,'INVALID_COMMON_BLOCK',{phase:'common',provider:1});
 for(let index=0;index<blocks.length;index++){
  requireCondition(sameBlock(blocks[index],block)&&(heights[index]!==min||reports[index].finalized.hash.toLowerCase()===block.hash),'RPC_DISAGREEMENT',{phase:'common',provider:index+1});
 }
 for(let index=0;index<rpcs.length;index++){
  const rpc=rpcAt(rpcs[index],index+1,'recheck',retries,deadline);
  requireCondition(quantity(await rpc('eth_chainId',[]),{phase:'recheck',provider:index+1})===11155111n,'CHAIN_CHANGED',{phase:'recheck',provider:index+1});
  const canonical=normalizedBlock(await rpc('eth_getBlockByNumber',[tag,false]),index+1,'recheck');
  requireCondition(sameBlock(canonical,block),'BLOCK_CHANGED',{phase:'recheck',provider:index+1});
 }
 return {schemaVersion:1,network:'sepolia',chainId:'11155111',providers:reports.length,transportRetries:retries,commonFinalized:{number:min.toString(),hash:block.hash,timestamp:block.timestamp.toString()},headSkew:(max-min).toString(),readOnly:true,broadcast:false,publicFundLifecycleVerified:false,independentUpstreamVerified:false,productionApproved:false};
}
// Never serialize provider URLs, credentials, arbitrary exception messages or stack traces.
export function sepoliaFailureReport(error){
 return {schemaVersion:1,network:'sepolia',chainId:'11155111',status:'failed',error:error instanceof SepoliaPreflightError?error.diagnostic:{code:'PREFLIGHT_FAILED'},readOnly:true,broadcast:false,publicFundLifecycleVerified:false,independentUpstreamVerified:false,productionApproved:false};
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 try{
  const urls=validateRpcEndpoints(process.env.FUNDKIT_RPC_URLS,'11155111');
  const report=await compareSepolia(urls.map(url=>createReadOnlyRpc(url,{timeoutMs:15000})));
  if(process.env.FUNDKIT_PREFLIGHT_REPORT)await atomicJSON(process.env.FUNDKIT_PREFLIGHT_REPORT,report);
  console.log(JSON.stringify(report,null,2));
 }catch(error){
  const failure=sepoliaFailureReport(error),path=process.env.FUNDKIT_PREFLIGHT_REPORT;
  if(path){try{await atomicJSON(path.replace(/\.json$/,'')+'.failure.json',failure);}catch{console.error('Could not write the sanitized preflight failure report.');}}
  console.error(JSON.stringify(failure));process.exitCode=1;
 }
}
