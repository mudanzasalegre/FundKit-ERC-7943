import test from 'node:test';
import assert from 'node:assert/strict';
import {BASE_INIT, WRITE_INIT, pricingMatches, createReadOnlyRpc, checkForkPricing} from '../../scripts/check-glamsterdam-rpc.mjs';
const hash='0x'+'ab'.repeat(32);
function fake({delta=110020n,chain='0xaa36a7',reorg=false}={}) {
  const calls=[];
  const rpc=async(method,params)=>{
    calls.push([method,params]);
    if(method==='eth_chainId')return chain;
    if(method==='eth_getBlockByNumber')return {number:'0x7',hash:reorg&&params[0]==='0x7'?'0x'+'cd'.repeat(32):hash};
    if(method==='eth_estimateGas')return '0x'+(54000n+(params[0].data===WRITE_INIT?delta:0n)).toString(16);
    if(method==='web3_clientVersion')return 'mock';
    assert.fail('unexpected RPC method');
  };
  return {rpc,calls};
}
test('Amsterdam probe has distinct constructor bytecode and never broadcasts',async()=>{
  assert.notEqual(BASE_INIT,WRITE_INIT);
  const {rpc,calls}=fake();const result=await checkForkPricing(rpc,{chainId:'11155111'});
  assert.equal(result.delta,'110020');assert.equal(result.fullForkCertified,false);assert.equal(result.broadcast,false);
  assert(!calls.some(([method])=>method.includes('send')));
});
test('legacy pricing cannot masquerade as Amsterdam',async()=>{
  await assert.rejects(checkForkPricing(fake({delta:22100n}).rpc,{chainId:'11155111'}),/does not match/);
  assert(pricingMatches(22100n,'osaka'));assert(!pricingMatches(110020n,'cancun'));
});
test('wrong chain and reorganized block fail closed',async()=>{
  await assert.rejects(checkForkPricing(fake({chain:'0x1'}).rpc,{chainId:'11155111'}),/chain mismatch/);
  await assert.rejects(checkForkPricing(fake({reorg:true}).rpc,{chainId:'11155111'}),/reorganized/);
});
test('transport is read only and refuses remote plaintext',async()=>{
  assert.throws(()=>createReadOnlyRpc('http://example.com'));
  const rpc=createReadOnlyRpc('https://example.com',{fetcher:async()=>assert.fail('network')});
  await assert.rejects(rpc('eth_sendRawTransaction',[]),/not allowed/);
});
test('transport checks JSON-RPC response ID and error',async()=>{
  const rpc=createReadOnlyRpc('https://example.com',{fetcher:async()=>({ok:true,json:async()=>({jsonrpc:'2.0',id:99,result:'0x1'})})});
  await assert.rejects(rpc('eth_chainId',[]),/rejected/);
});
