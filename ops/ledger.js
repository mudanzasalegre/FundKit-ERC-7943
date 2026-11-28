// FundKit operational ledger: pure replay, no signing, bounded testnet state.
import { createHash } from 'node:crypto';
const ZERO = '0x'+'0'.repeat(40);
const MAX = (1n<<256n)-1n;
export const LIMITS = Object.freeze({chunks:4096,events:100000,accounts:10000,requests:10000,range:512,bytes:64*1024*1024});
export const hash = x => {if(typeof x!=='string'||!/^0x[0-9a-f]{64}$/i.test(x))throw Error('Invalid hash');return x.toLowerCase();};
export const addr = x => {if(typeof x!=='string'||!/^0x[0-9a-f]{40}$/i.test(x))throw Error('Invalid address');return x.toLowerCase();};
export const number = x => {if(!Number.isSafeInteger(x)||x<0)throw Error('Invalid block/index');return x;};
export function amount(x){if(typeof x!=='bigint'&&(typeof x!=='string'||! /^(0|[1-9][0-9]{0,77})$/.test(x)))throw Error('Invalid integer amount');const n=BigInt(x);if(n<0n||n>MAX)throw Error('uint256 out of bounds');return n;}
export const digest = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');
const assert = (b,m) => {if(!b)throw Error(m);};
const add=(a,b)=>amount(a+b), sub=(a,b)=>amount(a-b);
const sorted=(a,b)=>a.block-b.block||a.index-b.index;
export const FIELDS = Object.freeze({
 Transfer:['from','to','value'],
 DepositInstant:['assetsIn','fee','sharesOut'], RedeemInstant:['sharesIn','fee','assetsOut'],
 DepositRequested:['requestId','payer','receiver','assets','minSharesOut','deadline'],
 RedeemRequested:['requestId','owner','receiver','shares','minAssetsOut','deadline'],
 DepositProcessed:['requestId','receiver','assetsIn','fee','sharesOut'],
 RedeemProcessed:['requestId','owner','receiver','sharesIn','fee','assetsOut'],
 DepositRefundClaimed:['requestId','payer','assetsRefunded'],RedeemSharesClaimed:['requestId','owner','sharesReturned'],
 PeriodicFeePaid:['amount'], RequestCreated:['id','kind','account','amount','limit','deadline'],
 RequestProcessed:['id','fillAmount','fullyProcessed'],RequestCanceled:['id'],
 FundManagerUpdated:['newFundManager'],SettlementQueueUpdated:['newQueue'],ManagerUpdated:['newManager'],
 ForcedTransfer:['from','to','amount'],Frozen:['account','amount'],PauseTransfers:['paused'],PauseFundOps:['paused'],PauseOracle:['paused'],Paused:['paused'],
 OwnershipTransferred:['previousOwner','newOwner'],TreasuryUpdated:['oldTreasury','newTreasury'],FeesUpdated:['subscriptionFeeBps','redemptionFeeBps'],
 StatusChanged:['id','previous','current'],
});
const ADDRESS_FIELDS=new Set(['from','to','payer','receiver','owner','account','newFundManager','newQueue','newManager','previousOwner','newOwner','oldTreasury','newTreasury']);
const BOOL_FIELDS=new Set(['fullyProcessed','paused']);
export function normalizeEvent(name,values,meta){
 const fields=FIELDS[name];assert(fields,'Unknown event');
 const args={};for(const field of fields){const v=values[field];args[field]=name==='StatusChanged'&&field==='id'?hash(v):ADDRESS_FIELDS.has(field)?addr(v):BOOL_FIELDS.has(field)?(typeof v==='boolean'?v:(()=>{throw Error('Invalid event boolean');})()):amount(v).toString();}
 return {name,source:addr(meta.source),block:number(meta.block),blockHash:hash(meta.blockHash),tx:hash(meta.tx),index:number(meta.index),args};
}
export function blankLedger(binding){return {version:1,binding, chunks:[]};}
export function replay(ledger){
 assert(ledger?.version===1&&Array.isArray(ledger.chunks)&&ledger.chunks.length<=LIMITS.chunks,'Unsupported ledger');
 const b=ledger.binding;assert(b&&typeof b==='object','Missing binding');
 const first=number(b.start);const share=addr(b.share), manager=addr(b.manager),queue=addr(b.queue),registry=addr(b.registry);assert(new Set([share,manager,queue,registry]).size===4,'Duplicate source');
 const balances=new Map(), requests=new Map(), queues=new Map();let supply=0n, assets=0n, shares=0n, events=0, last=first-1;
 const totals={subscriptions:0n,redemptions:0n,subscriptionFees:0n,redemptionFees:0n,periodicFees:0n,depositRefunds:0n,shareRefunds:0n,forcedTransfers:0n,configEvents:0n};
 const bump=(k,n)=>{totals[k]+=n;};
 const balance=(a,n)=>{balances.set(a,amount(n));assert(balances.size<=LIMITS.accounts,'Account capacity exceeded');};
 const get=(map,id)=>{const r=map.get(id);assert(r,'Missing request '+id);return r;};
 for(const chunk of ledger.chunks){
  assert(number(chunk.from)===last+1&&number(chunk.to)>=chunk.from&&chunk.to-chunk.from<LIMITS.range,'Non-contiguous or oversized chunk');hash(chunk.hash);assert(Array.isArray(chunk.events),'Invalid chunk events');
  const issuance=new Map();const flow=(tx,key,v)=>{const x=issuance.get(tx)??{mint:0n,burn:0n,deposit:0n,redeem:0n};x[key]+=v;issuance.set(tx,x);};
  let previous=null;for(const event of chunk.events){
   events++;assert(events<=LIMITS.events,'Event capacity exceeded');const e=normalizeEvent(event.name,event.args,event);const a=e.args,n=e.name;assert(e.block>=chunk.from&&e.block<=chunk.to&&(!previous||sorted(previous,e)<0),'Out-of-order or duplicate log');if(e.block===chunk.to)assert(e.blockHash===chunk.hash,'Chunk end hash mismatch');previous=e;
   if(e.source===share){
    if(n==='Transfer'){const f=a.from,t=a.to,v=amount(a.value);assert(f!==ZERO||t!==ZERO,'Invalid zero-to-zero transfer');if(f===ZERO){supply=add(supply,v);flow(e.tx,'mint',v);}else balance(f,sub(balances.get(f)??0n,v));if(t===ZERO){supply=sub(supply,v);flow(e.tx,'burn',v);}else balance(t,add(balances.get(t)??0n,v));}
    else if(n==='FundManagerUpdated'){assert(a.newFundManager===manager,'Manager topology changed; re-onboard required');bump('configEvents',1n);}
    else if(n==='ForcedTransfer')bump('forcedTransfers',1n);
    else if(['Frozen','PauseTransfers','PauseFundOps','PauseOracle','OwnershipTransferred'].includes(n))bump('configEvents',1n);
    else throw Error('Unexpected share event '+n);
   }else if(e.source===queue){
    if(n==='RequestCreated'){assert(!queues.has(a.id)&&amount(a.id)===BigInt(queues.size+1),'Missing/duplicate queue ID');assert(a.kind==='0'||a.kind==='1','Invalid request kind');assert(amount(a.amount)>0n,'Empty request');queues.set(a.id,{kind:a.kind,account:a.account,initial:a.amount,remaining:a.amount,limit:a.limit,deadline:a.deadline,status:1,creationTx:e.tx});assert(queues.size<=LIMITS.requests,'Request capacity exceeded');}
    else if(n==='RequestCanceled'){const q=get(queues,a.id);assert(q.status===1||q.status===2,'Repeated terminal queue event');q.status=4;q.cancelTx=e.tx;}
    else if(n==='RequestProcessed'){const q=get(queues,a.id);assert(q.status===1||q.status===2,'Invalid processing state');const fill=amount(a.fillAmount);assert(fill>0n,'Zero fill');q.remaining=sub(amount(q.remaining),fill).toString();assert(a.fullyProcessed===(q.remaining==='0'),'Invalid finalization');q.status=a.fullyProcessed?3:2;q.processTx=e.tx;}
    else if(n==='ManagerUpdated'){assert(a.newManager===manager,'Queue topology changed; re-onboard required');bump('configEvents',1n);}
    else if(['Paused','OwnershipTransferred'].includes(n))bump('configEvents',1n);else throw Error('Unexpected queue event '+n);
   }else if(e.source===manager){
    if(n==='DepositInstant'){assert(amount(a.fee)<=amount(a.assetsIn),'Invalid fee');bump('subscriptions',amount(a.assetsIn));bump('subscriptionFees',amount(a.fee));flow(e.tx,'deposit',amount(a.sharesOut));}
    else if(n==='RedeemInstant'){bump('redemptions',amount(a.assetsOut));bump('redemptionFees',amount(a.fee));flow(e.tx,'redeem',amount(a.sharesIn));}
    else if(n==='DepositRequested'||n==='RedeemRequested'){const dep=n==='DepositRequested',kind=dep?'0':'1',v=amount(dep?a.assets:a.shares),id=a.requestId,q=get(queues,id);assert(!requests.has(id)&&v>0n&&q.kind===kind&&q.initial===v.toString()&&q.creationTx===e.tx&&q.account===(dep?a.receiver:a.owner)&&q.deadline===a.deadline&&q.limit===(dep?a.minSharesOut:a.minAssetsOut),'Manager/queue creation mismatch');requests.set(id,{kind,original:v.toString(),reserved:v.toString(),payer:dep?a.payer:a.owner,receiver:a.receiver,deadline:a.deadline,state:'reserved'});if(dep)assets=add(assets,v);else shares=add(shares,v);}
    else if(['DepositProcessed','RedeemProcessed','DepositRefundClaimed','RedeemSharesClaimed'].includes(n)){
     const dep=n.startsWith('Deposit'),processed=n.endsWith('Processed'),r=get(requests,a.requestId),q=get(queues,a.requestId);const v=amount(processed?(dep?a.assetsIn:a.sharesIn):(dep?a.assetsRefunded:a.sharesReturned));assert(r.state==='reserved'&&r.kind===(dep?'0':'1')&&v===amount(r.reserved)&&v>0n,'Invalid/duplicate escrow release');assert(processed?(q.status===3&&q.processTx===e.tx&&r.receiver===a.receiver&& (dep||r.payer===a.owner)):(q.status===4||q.status===1)&&r.payer===(dep?a.payer:a.owner),'Queue/recipient release mismatch');
     // Expired requests can be refunded directly without an explicit RequestCanceled event.
     r.state=processed?'processed':'refunded';r.reserved='0';if(dep)assets=sub(assets,v);else shares=sub(shares,v);
     if(processed){if(dep){assert(amount(a.fee)<=v,'Invalid deposit fee');bump('subscriptions',v);bump('subscriptionFees',amount(a.fee));flow(e.tx,'deposit',amount(a.sharesOut));}else{bump('redemptions',amount(a.assetsOut));bump('redemptionFees',amount(a.fee));flow(e.tx,'redeem',amount(a.sharesIn));}}else bump(dep?'depositRefunds':'shareRefunds',v);
    }else if(n==='PeriodicFeePaid')bump('periodicFees',amount(a.amount));
    else if(n==='SettlementQueueUpdated'){assert(a.newQueue===queue,'Queue topology changed; re-onboard required');bump('configEvents',1n);}
    else if(['Paused','OwnershipTransferred','TreasuryUpdated','FeesUpdated'].includes(n))bump('configEvents',1n);else throw Error('Unexpected manager event '+n);
   }else if(e.source===registry&&n==='StatusChanged'){assert(a.id===b.fundId,'Unexpected registry fund');bump('configEvents',1n);}else throw Error('Unexpected event source');
  }
  for(const x of issuance.values())assert(x.mint===x.deposit&&x.burn===x.redeem,'Mint/burn does not match manager financial events');
  last=chunk.to;
 }
 assert(queues.size===requests.size,'Unmatched queue requests');let sum=0n;for(const v of balances.values())sum+=v;assert(sum===supply,'Transfer supply mismatch');
 let av=0n,sv=0n;for(const r of requests.values()){if(r.kind==='0')av+=amount(r.reserved);else sv+=amount(r.reserved);}assert(av===assets&&sv===shares,'Escrow reduction mismatch');
 return {supply,assets,shares,balances,requests,queues,totals,last,events};
}

// Validate and scan to an explicitly chosen canonical head. A finalized regression fails closed;
// only local/latest mode allows a head to rewind. No persisted state changes until all reads pass.
export async function syncLedger(reader, old, {tag='finalized',chunkSize=128,maxChunks=32,allowLocalLatest=false}={}){
 assert(tag==='finalized'||tag==='safe'||(tag==='latest'&&allowLocalLatest&&old.binding.chainId==='31337'),'Unsafe read tag');
 assert(Number.isInteger(chunkSize)&&chunkSize>0&&chunkSize<=LIMITS.range&&Number.isInteger(maxChunks)&&maxChunks>0&&maxChunks<=128,'Invalid scan limits');
 replay(old);await reader.assertBinding(old.binding);
 const head=await reader.block(tag);const tip=number(head.number);const headHash=hash(head.hash);assert(tip>=old.binding.start,'Deployment not yet at selected finality');
 const chunks=[...old.chunks];let rolledBack=0;
 if(chunks.length&&chunks.at(-1).to>tip&&tag!=='latest')throw Error('Finality head regressed; investigate before replay');
 while(chunks.length){const last=chunks.at(-1);const now=last.to<=tip?await reader.block(last.to):null;if(now&&hash(now.hash)===last.hash)break;if(tag==='finalized')throw Error('Finalized checkpoint changed; manual incident investigation required');chunks.pop();rolledBack++;}
 let from=chunks.length?chunks.at(-1).to+1:old.binding.start;
 const before=chunks.length?chunks.at(-1):null;
 for(let i=0;from<=tip&&i<maxChunks;i++){
  assert(chunks.length<LIMITS.chunks,'Checkpoint capacity exceeded');const to=Math.min(tip,from+chunkSize-1);const end=await reader.block(to);assert(number(end.number)===to,'RPC returned wrong block');const raw=await reader.events(old.binding,from,to);assert(Array.isArray(raw)&&raw.length<=LIMITS.events,'RPC event capacity exceeded');const events=raw.map(e=>normalizeEvent(e.name,e.args,e)).sort(sorted);const blocks=new Map([[to,hash(end.hash)]]);
  for(const e of events){assert(e.block>=from&&e.block<=to,'Out-of-range log');if(!blocks.has(e.block)){const block=await reader.block(e.block);assert(number(block.number)===e.block,'RPC returned wrong log block');blocks.set(e.block,hash(block.hash));}assert(e.blockHash===blocks.get(e.block),'Noncanonical event');}
  assert(hash((await reader.block(to)).hash)===hash(end.hash),'Reorg during range read');chunks.push({from,to,hash:hash(end.hash),events});from=to+1;
 }
 assert(hash((await reader.block(tip)).hash)===headHash,'Reorg during sync');if(before)assert(hash((await reader.block(before.to)).hash)===before.hash,'Checkpoint reorganized during sync');for(const c of chunks.slice(before?chunks.indexOf(before)+1:0))assert(hash((await reader.block(c.to)).hash)===c.hash,'Range reorganized during sync');await reader.assertBinding(old.binding);
 const ledger={version:1,binding:old.binding,chunks};const state=replay(ledger);return {ledger,state,head:{number:tip,hash:headHash,timestamp:number(head.timestamp)},rolledBack,complete:state.last===tip,tag};
}
