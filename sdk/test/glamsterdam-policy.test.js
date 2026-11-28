import test from 'node:test';
import assert from 'node:assert/strict';
import { EXECUTION_GAS_CAP, TOTAL_GAS_CAP, normalizeGasPolicy, paddedGas, probeStateCreation, estimateTransactionBudget, simulateBudgetedTransaction, gasPolicyFromEnvironment } from '../src/gas-policy.js';
import { waitVerifiedReceipt, receiptPolicyFromEnvironment } from '../src/receipt-policy.js';
import { sendEstimated, deployEstimated } from '../../scripts/tx-policy.js';
const from = '0x0000000000000000000000000000000000000011';
const to = '0x0000000000000000000000000000000000000022';
const tx = { from, to, data: '0x12345678', value: 0n, chainId: 31337n };
function rpc({ estimate=100001n, repriced=false, blockGasLimit=100000000n, changedChain=false, reorg=false, finality=true, simulationFails=false, receiptChanged=false }={}) {
  let chains=0; const calls=[];
  const block={number:7,hash:'0xa',gasLimit:blockGasLimit};
  return { calls, send:async(method)=>{assert.equal(method,'eth_chainId');return changedChain && chains++ ? '0x1':'0x7a69';},
    estimateGas:async(t)=>{calls.push(t); if(t.data==='0x60015060005060006000f3')return 54000n;if(t.data==='0x600160005560006000f3')return 54000n+(repriced?110020n:22100n);return estimate;},
    call:async(t)=>{if(simulationFails)throw new Error('simulation reverted');return '0x';}, getTransactionReceipt:async()=>receiptChanged?null:receipt,
    getNetwork:async()=>({chainId:31337n}), getBlock:async(tag)=>{if(tag==='safe'||tag==='finalized')return finality?{...block,number:8}:null;return reorg&&tag===7?{...block,hash:'0xb'}:tag===8?{...block,number:8}:block;} };
}
test('default margin rounds upward without float arithmetic',()=>{assert.equal(paddedGas(100001n,2000),120002n);assert.equal(paddedGas(1n,1),2n);assert.equal(normalizeGasPolicy().mode,'auto');});
test('invalid gas policy, numeric gas inputs and non-positive gas reject',()=>{for(const p of [{mode:'latest'},{marginBps:-1},{marginBps:10001},{marginBps:1.5},{maxGas:'0'},{maxGas:10},{extra:true}])assert.throws(()=>normalizeGasPolicy(p));assert.throws(()=>paddedGas(0n,0));assert.throws(()=>paddedGas(1,0));});
test('execution cap and total cap are distinct',()=>{assert.equal(EXECUTION_GAS_CAP,16777216n);assert.equal(TOTAL_GAS_CAP,4294967295n);});
test('legacy ordinary operation uses live estimate and no unnecessary fork probe',async()=>{const p=rpc();const b=await estimateTransactionBudget(p,tx);assert.equal(b.gasLimit,120002n);assert.equal(b.maxGas,EXECUTION_GAS_CAP);assert.equal(b.stateRepricingVerified,false);assert.deepEqual(p.calls,[tx]);});
test('repricing probe distinguishes one newly created slot from legacy pricing',async()=>{assert.equal((await probeStateCreation(rpc(),from)).repriced,false);assert.equal((await probeStateCreation(rpc({repriced:true}),from)).delta,110020n);});
test('Amsterdam mode refuses RPC lacking state repricing even for small tx',async()=>{await assert.rejects(estimateTransactionBudget(rpc(),tx,{mode:'amsterdam'}),/does not demonstrate/);});
test('auto supports estimates above execution cap only after repricing probe',async()=>{const b=await estimateTransactionBudget(rpc({estimate:24000000n,repriced:true}),tx);assert.equal(b.gasLimit,28800000n);assert.equal(b.stateRepricingVerified,true);});
test('auto rejects large legacy estimate without assuming activation by chain ID',async()=>{await assert.rejects(estimateTransactionBudget(rpc({estimate:24000000n}),tx),/does not demonstrate/);});
test('portable rejects above legacy execution cap even on repriced RPC',async()=>{await assert.rejects(estimateTransactionBudget(rpc({estimate:24000000n,repriced:true}),tx,{mode:'portable'}),/exceeds allowed/);});
test('operator and block caps fail closed without silently truncating margin',async()=>{await assert.rejects(estimateTransactionBudget(rpc(),tx,{maxGas:'100001'}),/exceeds allowed/);await assert.rejects(estimateTransactionBudget(rpc({blockGasLimit:110000n}),tx),/exceeds allowed/);});
test('checks protocol total limit even if RPC block limit is larger',async()=>{await assert.rejects(estimateTransactionBudget(rpc({estimate:TOTAL_GAS_CAP,blockGasLimit:TOTAL_GAS_CAP*2n,repriced:true}),tx,{mode:'amsterdam'}),/exceeds allowed/);});
test('reject caller gas overrides and 7702 authorization lists',async()=>{for(const patch of [{gasLimit:1n},{gas:1n},{authorizationList:[]},{type:4},{type:3},{blobVersionedHashes:[]}])await assert.rejects(estimateTransactionBudget(rpc(),{...tx,...patch}),/no gas override/);});
test('wrong or changed RPC chain rejected',async()=>{await assert.rejects(estimateTransactionBudget(rpc(),{...tx,chainId:1n}),/chain mismatch/);await assert.rejects(estimateTransactionBudget(rpc({changedChain:true}),tx),/chain changed/);});
test('reorg invalidates gas budget',async()=>{await assert.rejects(estimateTransactionBudget(rpc({reorg:true}),tx),/reorganized/);});
test('env accepts explicit controls and rejects unknown mode',()=>{assert.deepEqual(gasPolicyFromEnvironment({FUNDKIT_GAS_MODE:'portable',FUNDKIT_GAS_MARGIN_BPS:'0',FUNDKIT_MAX_TX_GAS:'123'}),{mode:'portable',marginBps:0,maxGas:123n});assert.throws(()=>gasPolicyFromEnvironment({FUNDKIT_GAS_MODE:'unknown'}));});
const receipt={status:1,hash:'0x1234',blockNumber:7,blockHash:'0xa',gasUsed:123n,gasPrice:2n};
const response=(r=receipt)=>({hash:receipt.hash,chainId:31337n,wait:async()=>r});
test('canonical receipt and actual receipt gas preserved',async()=>{assert.equal(await waitVerifiedReceipt(rpc(),response()),receipt);});
test('failed or replaced receipt rejected',async()=>{for(const r of [null,{...receipt,status:0},{...receipt,hash:'0x999'}])await assert.rejects(waitVerifiedReceipt(rpc(),response(r)),/expected successful receipt/);});
test('receipt reorg rejected even after successful execution',async()=>{await assert.rejects(waitVerifiedReceipt(rpc({reorg:true}),response()),/not canonical/);});
test('finalized receipt verified without fallback to latest',async()=>{assert.equal(await waitVerifiedReceipt(rpc(),response(),{finality:'finalized'}),receipt);await assert.rejects(waitVerifiedReceipt(rpc({finality:false}),response(),{finality:'finalized'}),/no finality downgrade/);});
test('invalid receipt policy rejects before waiting',async()=>{await assert.rejects(waitVerifiedReceipt(rpc(),response(),{confirmations:0}));await assert.rejects(waitVerifiedReceipt(rpc(),response(),{finality:'latest'}));assert.equal(receiptPolicyFromEnvironment({FUNDKIT_RECEIPT_FINALITY:'safe'}).finality,'safe');});
test('no broadcast on failed gas policy; valid write uses exact estimate and chain',async()=>{let sent=[];const signer={provider:rpc(),getAddress:async()=>from,sendTransaction:async(t)=>{sent.push(t);return t;}};await assert.rejects(sendEstimated(signer,{to,data:tx.data},{maxGas:'1'}));assert.equal(sent.length,0);await sendEstimated(signer,{to,data:tx.data});assert.equal(sent[0].gasLimit,120002n);assert.equal(sent[0].chainId,31337n);});
test('contract deployment uses estimated gas rather than hardcoded legacy budget',async()=>{const signer={provider:rpc({estimate:24000000n,repriced:true}),getAddress:async()=>from};const factory={getDeployTransaction:async()=>({data:'0x1234'}),connect:()=>factory,deploy:async(...a)=>a};assert.deepEqual(await deployEstimated(factory,signer,['arg']),['arg',{gasLimit:28800000n,chainId:31337n}]);});

test('simulation uses the explicit gas budget and anchors its canonical block', async()=>{
  const p=rpc(); let request; p.call=async t=>{request=t;return '0x1234';};
  const result=await simulateBudgetedTransaction(p,tx); assert.equal(result.result,'0x1234');
  assert.equal(request.gasLimit,120002n); assert.equal(request.blockTag,7);
});
test('failed padded simulation never broadcasts',async()=>{
  let sent=0; const signer={provider:rpc({simulationFails:true}),getAddress:async()=>from,sendTransaction:async()=>{sent++;}};
  await assert.rejects(sendEstimated(signer,{to,data:tx.data}),/simulation reverted/);assert.equal(sent,0);
});
test('sender mismatch is not silently replaced',async()=>{
  const signer={provider:rpc(),getAddress:async()=>from,sendTransaction:async()=>assert.fail('broadcast')};
  await assert.rejects(sendEstimated(signer,{...tx,from:to}),/Signer differs/);
});
test('receipt disappearance after wait fails closed',async()=>{
  await assert.rejects(waitVerifiedReceipt(rpc({receiptChanged:true}),response()),/Receipt disappeared/);
});
test('simulation reorg detected after successful estimate',async()=>{
  const p=rpc();let simulated=false; p.call=async()=>{simulated=true;return '0x';};const original=p.getBlock;
  p.getBlock=async(tag)=>simulated?{number:7,hash:'0xc',gasLimit:100000000n}:original(tag);
  await assert.rejects(simulateBudgetedTransaction(p,tx),/reorganized during simulation/);
});
test('simulation snapshots the payload before asynchronous RPC', async()=>{
  const mutable={...tx};const p=rpc();let observed;
  const original=p.estimateGas;p.estimateGas=async t=>{mutable.to=from;mutable.data='0xdeadbeef';return original(t);};
  p.call=async t=>{observed=t;return '0x';};
  await simulateBudgetedTransaction(p,mutable);assert.equal(observed.to,to);assert.equal(observed.data,tx.data);
});
test('wallet account changes after simulation prevent broadcasting',async()=>{
  let reads=0;const signer={provider:rpc(),getAddress:async()=>reads++?to:from,sendTransaction:async()=>assert.fail('broadcast')};
  await assert.rejects(sendEstimated(signer,{to,data:tx.data}),/Signer changed/);
});
