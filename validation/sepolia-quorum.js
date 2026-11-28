import {createReadOnlyRpc} from '../scripts/check-glamsterdam-rpc.mjs';
import {inspectSepolia} from '../ops/sepolia-preflight.js';
import {validateRpcEndpoints} from '../ops/resilience/quorum.js';
import {atomicJSON} from '../ops/store.js';
import {pathToFileURL} from 'node:url';
import {assert} from './policy.js';
// No credentials or writes. Require all configured endpoints; no silent majority approval.
export async function compareSepolia(rpcs,{now=Math.floor(Date.now()/1000),maxSkew=128}={}){
 assert(Array.isArray(rpcs)&&rpcs.length>=2&&rpcs.length<=3&&new Set(rpcs).size===rpcs.length,'Need distinct read-only RPCs');
 assert(Number.isSafeInteger(maxSkew)&&maxSkew>=0&&maxSkew<=128,'Invalid head skew');
 const reports=await Promise.all(rpcs.map(rpc=>inspectSepolia(rpc,{now,requirePricing:false})));
 const heights=reports.map(r=>BigInt(r.finalized.number)),min=heights.reduce((a,b)=>a<b?a:b),max=heights.reduce((a,b)=>a>b?a:b);
 assert(max-min<=BigInt(maxSkew),'Finalized head skew exceeds policy');const tag='0x'+min.toString(16);
 const blocks=await Promise.all(rpcs.map(rpc=>rpc('eth_getBlockByNumber',[tag,false])));const b=blocks[0];
 assert(b&&/^0x[0-9a-f]{64}$/i.test(b.hash)&&BigInt(b.number)===min&&BigInt(b.timestamp)<=BigInt(now+60)&&BigInt(now)-BigInt(b.timestamp)<=2400n,'Invalid common finalized block');
 for(let i=0;i<blocks.length;i++){const v=blocks[i];assert(v&&v.hash===b.hash&&v.number===b.number&&v.timestamp===b.timestamp&& (heights[i]!==min||reports[i].finalized.hash===b.hash),'Providers disagree on common finalized block');}
 for(const rpc of rpcs){assert(BigInt(await rpc('eth_chainId',[]))===11155111n,'Chain changed');assert((await rpc('eth_getBlockByNumber',[tag,false]))?.hash===b.hash,'Finalized block changed');}
 return {schemaVersion:1,network:'sepolia',chainId:'11155111',providers:reports.length,commonFinalized:{number:min.toString(),hash:b.hash,timestamp:BigInt(b.timestamp).toString()},headSkew:(max-min).toString(),readOnly:true,broadcast:false,publicFundLifecycleVerified:false,independentUpstreamVerified:false,productionApproved:false};
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){try{const urls=validateRpcEndpoints(process.env.FUNDKIT_RPC_URLS,'11155111'),r=await compareSepolia(urls.map(url=>createReadOnlyRpc(url,{timeoutMs:15000})));if(process.env.FUNDKIT_PREFLIGHT_REPORT)await atomicJSON(process.env.FUNDKIT_PREFLIGHT_REPORT,r);console.log(JSON.stringify(r,null,2));}catch{console.error('Independent-endpoint Sepolia read-only preflight failed. No transaction sent.');process.exitCode=1;}}
