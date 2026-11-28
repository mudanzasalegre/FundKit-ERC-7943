import { amount, addr, hash } from './ledger.js';
import { economicExposure } from './economic.js';
const ZERO='0x'+'0'.repeat(40);
const txt=x=>amount(x).toString();
const eq=(a,b)=>String(a).toLowerCase()===String(b).toLowerCase();
export async function reconcile(reader,result,{now=Math.floor(Date.now()/1000),maxFinalityLagSeconds=2400}={}){
 const {ledger,state,head,tag,complete,rolledBack}=result,b=ledger.binding;
 if(!Number.isSafeInteger(now)||now<0||!Number.isSafeInteger(maxFinalityLagSeconds)||maxFinalityLagSeconds<1)throw Error('Invalid monitor time policy');
 const issues=[];const add=(severity,code)=>{if(!issues.some(x=>x.code===code))issues.push({severity,code});};
 const report={schemaVersion:1,chainId:b.chainId,fundId:b.fundId,head,tag,indexedThrough:state.last,complete,rolledBack,counts:{events:state.events,accounts:state.balances.size,requests:state.requests.size},totals:Object.fromEntries(Object.entries(state.totals).map(([k,v])=>[k,v.toString()])),checks:{},issues};
 const finish=()=>({...report,generatedAt:new Date(now*1000).toISOString(),ready:complete&&issues.length===0,status:issues.some(x=>x.severity==='critical')?'critical':issues.length?'attention':'ok'});
 if(!complete){add('warning','INDEX_BACKLOG');return finish();}
 const on=await reader.snapshot(b,head);const check=(name,ok)=>{report.checks[name]=Boolean(ok);if(!ok)add('critical',name);};
 check('SUPPLY_MATCH',amount(on.totalSupply)===state.supply);
 check('ASSET_ESCROW_MATCH',amount(on.escrowAssets)===state.assets);
 check('SHARE_ESCROW_MATCH',amount(on.escrowShares)===state.shares);
 check('ASSET_RESERVE_COVERED',amount(on.managerAssets)>=state.assets);
 check('SHARE_RESERVE_COVERED',amount(on.managerShares)>=state.shares);
 const treasuryAssets=amount(on.treasuryAssets),reserved=eq(on.treasury,b.manager)?state.assets:0n;
 check('AVAILABLE_LIQUIDITY_MATCH',amount(on.availableLiquidity)===(treasuryAssets>reserved?treasuryAssets-reserved:0n));
 check('QUEUE_COUNT_MATCH',amount(on.nextId)===BigInt(state.requests.size+1));
 check('TOPOLOGY_MATCH',on.topologyMatches===true);
 check('RUNTIME_MATCH',on.runtimeMatches===true);
 check('GOVERNANCE_OWNER_MATCH',on.governanceMatches===true);
 let balancesOk=true;for(const [account,balance] of state.balances){if(amount(await reader.balance(b,account,head))!==balance)balancesOk=false;}
 check('HOLDER_BALANCES_MATCH',balancesOk);
 let requestsOk=true;let expired=0,canceled=0,open=0;for(const [id,r] of state.requests){const q=state.queues.get(id);const actual=await reader.request(b,id,head);
  const passedDeadline=amount(q.deadline)!==0n&&BigInt(head.timestamp)>amount(q.deadline);
  const expectedStatus=q.status===4?(passedDeadline?[4,5]:[4]):q.status===1&&passedDeadline?[5]:[q.status];
  const status=Number(actual.status);const reservedAmount=amount(r.reserved);const ae=r.kind==='0'?reservedAmount:0n,se=r.kind==='1'?reservedAmount:0n;
  const payerOk=r.kind==='0'?eq(actual.payer,r.payer):eq(actual.receiver,r.receiver);
  if(!eq(actual.id,id)||!eq(actual.kind,q.kind)||!eq(actual.account,q.account)||!eq(actual.amount,q.remaining)||!eq(actual.limit,q.limit)||!eq(actual.deadline,q.deadline)||!expectedStatus.includes(status)||amount(actual.escrowAssets)!==ae||amount(actual.escrowShares)!==se||!payerOk||q.status===2||(r.state==='processed'&&status!==3)||(r.state==='refunded'&&![4,5].includes(status))||(r.state==='reserved'&&status===3))requestsOk=false;
  if(reservedAmount>0n){if(status===5)expired++;else if(status===4)canceled++;else open++;}
 }
 check('REQUESTS_MATCH',requestsOk);
 report.requests={open,canceledAwaitingRefund:canceled,expiredAwaitingRefund:expired};
 if(expired||canceled)add('warning','REFUNDS_PENDING');
 if(on.paused||on.transferPaused||on.fundOpsPaused||on.oraclePaused)add('warning','FUND_PAUSED');
 if(!on.navUsable)add('warning','NAV_UNUSABLE');if(!on.custodyFresh)add('warning','CUSTODY_STALE');
 if(now-head.timestamp>maxFinalityLagSeconds||head.timestamp>now+60)add('warning','HEAD_TIMESTAMP_OUT_OF_POLICY');
 if(on.registryStatus!==2)add('warning','FUND_NOT_ACTIVE');
 if(rolledBack)add('warning','REORG_ROLLBACK');
 report.financial={totalSupply:txt(on.totalSupply),reservedAssets:txt(on.escrowAssets),reservedShares:txt(on.escrowShares),managerAssets:txt(on.managerAssets),managerShares:txt(on.managerShares),treasuryAssets:txt(on.treasuryAssets),availableLiquidity:txt(on.availableLiquidity),nav1e18:txt(on.nav1e18),navEpoch:txt(on.navEpoch),custodyAttestedAssets:txt(on.custodyAssets),assetDecimals:Number(on.assetDecimals),shareDecimals:Number(on.shareDecimals)};
 report.economic=economicExposure(on,state,head);
 if(hash((await reader.block(head.number)).hash)!==head.hash)throw Error('Reorg during reconciliation');await reader.assertBinding(b);
 return finish();
}
