import {addr,hash,amount,number} from '../ops/ledger.js';
export const assert=(ok,msg)=>{if(!ok)throw new Error(msg);};
const eq=(a,b)=>String(a).toLowerCase()===String(b).toLowerCase();
const positive=x=>amount(x)>0n;
export const cloneRuntime=implementation=>'0x363d3d373d3d3d363d73'+addr(implementation).slice(2)+'5af43d82803e903d91602b57fd5bf3';
export const STEPS=['nav','custody','identityA','identityB','deposit','redeem','requestDeposit','processDeposit','requestRedeem','processRedeem','requestCancelDeposit','cancelDeposit','refundDeposit','requestCancelRedeem','cancelRedeem','refundRedeem'];
export function validateJournal(j,binding){
 assert(j&&j.schemaVersion===1&&j.chainId===binding.chainId&&hash(j.fundId)===binding.fundId,'Journal binding mismatch');
 const roles={issuer:addr(j.roles.issuer),operator:addr(j.roles.operator),investorA:addr(j.roles.investorA),investorB:addr(j.roles.investorB)};
 assert(roles.investorA!==roles.investorB&&roles.issuer!==roles.investorA&&roles.issuer!==roles.investorB&&roles.operator!==roles.investorA&&roles.operator!==roles.investorB,'Investor roles must be separate');
 const txs={assetCreation:hash(j.assetCreation)};for(const k of STEPS)txs[k]=hash(j.transactions[k]);
 for(const stage of ['activation','queued']){const g=j.governance[stage];assert(Array.isArray(g.approvals)&&g.approvals.length>=2&&g.approvals.length<=32,'Need 2–32 approvals');txs[stage]={approvals:g.approvals.map(hash),schedule:hash(g.schedule),execute:hash(g.execute)};}
 const all=[txs.assetCreation,...STEPS.map(k=>txs[k]),...['activation','queued'].flatMap(k=>[...txs[k].approvals,txs[k].schedule,txs[k].execute])];
 assert(new Set(all).size===all.length&&!all.includes(binding.creationTx),'Duplicate transaction hash');return {roles,txs,all};
}
const before=(a,b)=>a.blockNumber<b.blockNumber||a.blockNumber===b.blockNumber&&a.index<b.index;
function event(r,source,name,predicate=()=>true){const logs=r.logs.filter(x=>eq(x.address,source)&&x.name===name&&predicate(x.args));assert(logs.length===1,'Missing/ambiguous '+name+' in '+r.hash);return logs[0].args;}
function direct(r,to,method,from){assert(eq(r.to,to)&&r.method===method&&(!from||eq(r.from,from))&&r.value==='0','Wrong transaction intent: '+method);return r;}
export function checkJourney(binding,config,journal,receipts,head,expectedCalls){
 const {roles,txs,all}=validateJournal(journal,binding), by=new Map(receipts.map(r=>[hash(r.hash),r]));
 assert(by.size===receipts.length&&all.every(h=>by.has(h)),'Missing or duplicate receipts');
 const get=h=>{const r=by.get(h);assert(r.status===1&&number(r.blockNumber)<=head.number&&r.canonical===true,'Receipt not successful/canonical/finalized');number(r.index);number(r.timestamp);return r;};
 for(const h of all)get(h);
 assert(get(txs.assetCreation).blockNumber<=binding.start,'Settlement token deployed after fund');
 const cfgSigners=[config.navSigner,config.custodySigner,config.identitySigner,config.feeRecipient,...config.guardians].map(addr);
 assert(new Set(cfgSigners).size===cfgSigners.length&&[roles.investorA,roles.investorB,roles.operator,roles.issuer].every(a=>!cfgSigners.includes(a)),'Operational, investor and attestation roles overlap');
 const at=k=>{const r=get(txs[k]);assert(r.blockNumber>=binding.start,'Operation predates fund creation');return r;};
 const nav=at('nav'),custody=at('custody');direct(nav,binding.navOracle,'submitSignedNav');direct(custody,binding.custodyOracle,'submitSignedCustody');assert(positive(event(nav,binding.navOracle,'NavUpdated').nav1e18),'Missing NAV');assert(positive(event(custody,binding.custodyOracle,'CustodyUpdated').totalUnderlyingAssets),'Missing custody attestation');
 for(const [k,a] of [['identityA',roles.investorA],['identityB',roles.investorB]]){const r=direct(at(k),binding.identity,'register');event(r,binding.identity,'IdentityRegistered',x=>eq(x.account,a)&&eq(x.signer,config.identitySigner));}
 const gov=stage=>{const g=txs[stage],s=direct(get(g.schedule),binding.guardian,'execute'),e=direct(get(g.execute),binding.timelock,'executeBatch');assert(s.blockNumber>=binding.start&&before(s,e),'Wrong governance order');
  const exec=event(s,binding.guardian,'Executed',x=>eq(x.target,binding.timelock)&&x.value==='0');const opHash=hash(exec.opHash);
  const approvals=g.approvals.map(h=>{const r=direct(get(h),binding.guardian,'approve');assert(r.blockNumber>=binding.start&&before(r,s),'Approval must precede scheduling');return event(r,binding.guardian,'Approved',x=>eq(x.opHash,opHash)&&eq(x.signer,r.from));});
  const signers=approvals.map(a=>addr(a.signer));assert(new Set(signers).size===signers.length&&signers.every(a=>config.guardians.map(addr).includes(a))&&signers.length>=Number(config.threshold),'Insufficient distinct guardians');
  const scheduled=s.logs.filter(x=>eq(x.address,binding.timelock)&&x.name==='CallScheduled').sort((a,b)=>Number(a.args.index)-Number(b.args.index));
  const executed=e.logs.filter(x=>eq(x.address,binding.timelock)&&x.name==='CallExecuted').sort((a,b)=>Number(a.args.index)-Number(b.args.index));
  const calls=expectedCalls[stage];assert(scheduled.length===calls.length&&executed.length===calls.length,'Unexpected governance batch');
  const op=hash(scheduled[0].args.id);for(let i=0;i<calls.length;i++){const a=scheduled[i].args,b=executed[i].args,c=calls[i];assert(eq(a.id,op)&&eq(b.id,op)&&a.index===String(i)&&b.index===String(i)&&a.value==='0'&&b.value==='0'&&eq(a.target,c.target)&&eq(b.target,c.target)&&eq(a.data,b.data)&&eq(a.data,c.data)&&amount(a.delay)>=amount(config.governanceDelay)&&BigInt(e.timestamp-s.timestamp)>=amount(a.delay),'Incorrect governance batch/delay');}
  return {schedule:s,execute:e,operationId:op,approvals:signers.length};};
 const a=gov('activation'),q=gov('queued');for(const k of ['nav','custody','identityA','identityB'])assert(before(at(k),a.execute),'Attestation must precede activation');
 const dep=direct(at('deposit'),binding.manager,'deposit',roles.investorA),red=at('redeem');assert(['redeem','redeemWithPermit'].includes(red.method),'Wrong redemption method');direct(red,binding.manager,red.method,roles.investorA);
 const d=event(dep,binding.manager,'DepositInstant',x=>eq(x.payer,roles.investorA)&&eq(x.receiver,roles.investorA)&&positive(x.assetsIn)&&positive(x.sharesOut));const r=event(red,binding.manager,'RedeemInstant',x=>eq(x.owner,roles.investorA)&&eq(x.receiver,roles.investorB)&&positive(x.sharesIn)&&positive(x.assetsOut));
 assert(before(a.execute,dep)&&before(dep,red)&&before(red,q.schedule)&&before(q.execute,at('requestDeposit')),'Instant/queued lifecycle order');
 const requestIds=[];
 function request(k,kind){const deposit=kind==='deposit',rc=direct(at(k),binding.manager,deposit?'requestDeposit':'requestRedeem',roles.investorA);assert(before(q.execute,rc),'Request predates queue activation');const row=event(rc,binding.manager,deposit?'DepositRequested':'RedeemRequested',x=>eq(deposit?x.payer:x.owner,roles.investorA)&&eq(x.receiver,roles.investorB)&&positive(deposit?x.assets:x.shares));const id=amount(row.requestId).toString();assert(!requestIds.includes(id),'Request reused across scenarios');requestIds.push(id);event(rc,binding.queue,'RequestCreated',x=>eq(x.id,id)&&x.kind===(deposit?'0':'1')&&x.amount===(deposit?row.assets:row.shares)&&eq(x.account,deposit?roles.investorB:roles.investorA));return {rc,id,row};}
 function process(k,p,kind){const deposit=kind==='deposit',r=direct(at(k),binding.manager,deposit?'processDeposit':'processRedeem',roles.operator);assert(before(p.rc,r),'Settlement precedes request');event(r,binding.queue,'RequestProcessed',x=>eq(x.id,p.id)&&x.fullyProcessed===true&&x.fillAmount===(deposit?p.row.assets:p.row.shares));event(r,binding.manager,deposit?'DepositProcessed':'RedeemProcessed',x=>eq(x.requestId,p.id)&&eq(x.receiver,roles.investorB)&&(deposit?x.assetsIn===p.row.assets&&positive(x.sharesOut):eq(x.owner,roles.investorA)&&x.sharesIn===p.row.shares&&positive(x.assetsOut)));}
 function refund(cancel,claim,p,kind){const deposit=kind==='deposit',c=direct(at(cancel),binding.manager,deposit?'cancelDeposit':'cancelRedeem',roles.investorA),r=direct(at(claim),binding.manager,deposit?'claimCanceledDeposit':'claimCanceledRedeem',roles.investorA);assert(before(p.rc,c)&&before(c,r),'Refund/cancel order');event(c,binding.queue,'RequestCanceled',x=>eq(x.id,p.id));event(r,binding.manager,deposit?'DepositRefundClaimed':'RedeemSharesClaimed',x=>eq(x.requestId,p.id)&&eq(deposit?x.payer:x.owner,roles.investorA)&&(deposit?x.assetsRefunded===p.row.assets:x.sharesReturned===p.row.shares));}
 process('processDeposit',request('requestDeposit','deposit'),'deposit');process('processRedeem',request('requestRedeem','redeem'),'redeem');refund('cancelDeposit','refundDeposit',request('requestCancelDeposit','deposit'),'deposit');refund('cancelRedeem','refundRedeem',request('requestCancelRedeem','redeem'),'redeem');
 return {transactions:all.length,distinctRequests:requestIds,activationOperation:a.operationId,queuedOperation:q.operationId,depositAssets:d.assetsIn,redeemedAssets:r.assetsOut};
}
