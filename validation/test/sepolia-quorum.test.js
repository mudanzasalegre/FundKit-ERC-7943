import test from 'node:test';
import assert from 'node:assert/strict';
import {compareSepolia,sepoliaFailureReport} from '../sepolia-quorum.js';

const now=1795880000,hash=n=>'0x'+(n+0xabc000).toString(16).padStart(64,'0'),quantity=n=>'0x'+n.toString(16);
function endpoint({height=100,mutate=()=>{},failure}={}){
 const calls=[];
 const rpc=async(method,params)=>{
  calls.push([method,params]);
  if(failure)throw failure;
  if(method==='eth_chainId')return '0xaa36a7';
  assert.equal(method,'eth_getBlockByNumber');
  const tag=params[0],number=tag==='latest'?height+50:tag==='finalized'?height:Number(BigInt(tag));
  const result={number:quantity(number),hash:hash(number),timestamp:quantity(now-1200+(number-100)*12)};
  return mutate(result,{tag,calls})??result;
 };
 return {rpc,calls};
}
const code=expected=>error=>{assert.equal(sepoliaFailureReport(error).error.code,expected);return true;};
test('all providers agree on the lowest finalized checkpoint without any writes',async()=>{
 const providers=[endpoint(),endpoint({height:110}),endpoint({height:120})];
 const result=await compareSepolia(providers.map(p=>p.rpc),{now});
 assert.equal(result.providers,3);assert.equal(result.commonFinalized.number,'100');assert.equal(result.headSkew,'20');
 assert.equal(result.publicFundLifecycleVerified,false);assert.equal(result.independentUpstreamVerified,false);
 assert(providers.every(p=>p.calls.every(([method])=>['eth_chainId','eth_getBlockByNumber'].includes(method))));
});
test('equivalent uppercase hexadecimal checkpoint hashes are normalized',async()=>{
 const upper=endpoint({mutate:value=>({...value,hash:value.hash.toUpperCase().replace('0X','0x')})});
 const result=await compareSepolia([endpoint().rpc,upper.rpc],{now});
 assert.equal(result.commonFinalized.hash,hash(100));
});
test('one dissenting provider is fatal even when two agree',async()=>{
 const dissent=endpoint({height:110,mutate:(value,{tag})=>tag===quantity(100)?{...value,hash:hash(999)}:value});
 await assert.rejects(compareSepolia([endpoint().rpc,endpoint().rpc,dissent.rpc],{now}),code('RPC_DISAGREEMENT'));
});
test('canonical quantities are required for common block responses',async()=>{
 for(const replacement of ['100','0x064','-0x1',null]){
  const malformed=endpoint({height:110,mutate:(value,{tag})=>tag===quantity(100)?{...value,number:replacement}:value});
  await assert.rejects(compareSepolia([endpoint().rpc,malformed.rpc],{now}),code('INVALID_RPC_QUANTITY'));
 }
});
test('finalized skew, stale heads and unknown chains fail closed',async()=>{
 await assert.rejects(compareSepolia([endpoint().rpc,endpoint({height:229,mutate:value=>({...value,timestamp:quantity(now-(value.number===quantity(279)?12:612))})}).rpc],{now}),code('FINALIZED_HEAD_SKEW'));
 const stale=endpoint({mutate:value=>({...value,timestamp:quantity(now-4000)})});
 await assert.rejects(compareSepolia([endpoint().rpc,stale.rpc],{now}),code('STALE_FINALITY'));
 const other=endpoint();const wrong=async(method,params)=>method==='eth_chainId'?'0x1':other.rpc(method,params);
 await assert.rejects(compareSepolia([endpoint().rpc,wrong],{now}),code('WRONG_CHAIN'));
});
test('the final recheck also verifies checkpoint number and timestamp',async()=>{
 for(const key of ['number','timestamp']){
  let commonReads=0;
  const changed=endpoint({height:110,mutate:(value,{tag})=>{
   if(tag===quantity(100)&&++commonReads===2)return {...value,[key]:quantity(key==='number'?101:now-1199)};
   return value;
  }});
  await assert.rejects(compareSepolia([endpoint().rpc,changed.rpc],{now}),code('BLOCK_CHANGED'));
 }
});
test('all configured providers are required and failure diagnostics contain no secrets',async()=>{
 const secret='https://private.example/key/SECRET?token=SECRET';
 const failed=endpoint({failure:new Error(secret)});
 try{await compareSepolia([endpoint().rpc,endpoint().rpc,failed.rpc],{now});assert.fail('Expected provider failure');}
 catch(error){
  const report=sepoliaFailureReport(error);
  assert.deepEqual(report.error,{code:'RPC_UNAVAILABLE',provider:3,phase:'inspect',method:'eth_chainId',attempts:1});
  assert.equal(report.status,'failed');assert.equal(report.broadcast,false);assert(!JSON.stringify(report).includes('SECRET'));
 }
 assert(!JSON.stringify(sepoliaFailureReport(new Error(secret))).includes('SECRET'));
});
test('HTTP and timeout failures have useful bounded diagnostic fields',async()=>{
 for(const [error,expected] of [[new Error('RPC HTTP failure (429)'),{code:'RPC_HTTP_FAILURE',httpStatus:429}],[new DOMException('private url SECRET','TimeoutError'),{code:'RPC_TIMEOUT'}]]){
  try{await compareSepolia([endpoint().rpc,endpoint({failure:error}).rpc],{now});assert.fail('Expected failure');}
  catch(failure){const report=sepoliaFailureReport(failure);for(const [key,value]of Object.entries(expected))assert.equal(report.error[key],value);assert(!JSON.stringify(report).includes('SECRET'));}
 }
});
test('invalid comparison policy is rejected before any endpoint request',async()=>{
 const providers=[endpoint(),endpoint()];
 for(const policy of [{now:NaN},{now:-1},{now,maxSkew:129}])await assert.rejects(compareSepolia(providers.map(p=>p.rpc),policy),code('INVALID_POLICY'));
 assert.equal(providers.reduce((n,p)=>n+p.calls.length,0),0);
});

test('a transient HTTP 429 is retried on the same provider and recorded',async()=>{
 const recovering=endpoint();let attempts=0;
 const rpc=async(method,params)=>{if(++attempts===1)throw Error('RPC HTTP failure (429)');return recovering.rpc(method,params);};
 const result=await compareSepolia([endpoint().rpc,rpc],{now});
 assert.deepEqual(result.transportRetries,[0,1]);assert.equal(result.providers,2);
});
test('semantic RPC rejections and access denials are not retried',async()=>{
 for(const [message,expected] of [['RPC rejected eth_chainId','RPC_REJECTED'],['RPC HTTP failure (403)','RPC_HTTP_FAILURE']]){
  let attempts=0;const rejecting=async()=>{attempts++;throw Error(message);};
  await assert.rejects(compareSepolia([endpoint().rpc,rejecting],{now}),code(expected));
  assert.equal(attempts,1);
 }
});
