import test from 'node:test';
import assert from 'node:assert/strict';
import {cloneRuntime,validateJournal,checkJourney,STEPS} from '../policy.js';
import {workload} from '../load.js';
import {blankLedger,syncLedger,replay} from '../../ops/ledger.js';
import {reconcile} from '../../ops/reconcile.js';
import {QuorumReader} from '../../ops/resilience/quorum.js';
const A=i=>'0x'+i.toString(16).padStart(40,'0'),H=i=>'0x'+i.toString(16).padStart(64,'0');
function fixture(){
 const b={chainId:'31337',fundId:H(1),creationTx:H(2),start:10,share:A(1),manager:A(2),queue:A(3),registry:A(4),navOracle:A(5),custodyOracle:A(6),identity:A(7),guardian:A(8),timelock:A(9),asset:A(10)};
 const cfg={navSigner:A(11),custodySigner:A(12),identitySigner:A(13),feeRecipient:A(14),guardians:[A(15),A(16)],threshold:'2',governanceDelay:'86400'};
 const roles={issuer:A(17),operator:A(17),investorA:A(18),investorB:A(19)},j={schemaVersion:1,chainId:b.chainId,fundId:b.fundId,roles,transactions:{},governance:{}},receipts=[];let id=100,block=8;
 const log=(address,name,args)=>({address,name,args,index:0});
 const r=(to,method,from,logs=[],gap=1)=>{block+=gap;const row={hash:H(id++),status:1,canonical:true,blockNumber:block,index:0,timestamp:block*86400,from,to,method,value:'0',logs};receipts.push(row);return row.hash;};
 j.assetCreation=r(null,null,roles.issuer);
 const add=(k,to,method,from,logs)=>j.transactions[k]=r(to,method,from,logs);
 add('nav',b.navOracle,'submitSignedNav',roles.operator,[log(b.navOracle,'NavUpdated',{nav1e18:'250'})]);
 add('custody',b.custodyOracle,'submitSignedCustody',roles.operator,[log(b.custodyOracle,'CustodyUpdated',{totalUnderlyingAssets:'100'})]);
 for(const [k,a] of [['identityA',roles.investorA],['identityB',roles.investorB]])add(k,b.identity,'register',roles.operator,[log(b.identity,'IdentityRegistered',{account:a,signer:cfg.identitySigner})]);
 const expectedCalls={activation:[{target:b.manager,data:'0x12345678'},{target:b.registry,data:'0x12345679'}],queued:[{target:b.manager,data:'0x12345680'}]};
 function gov(stage){
  const opHash=H(id+1000),opId=H(id+2000),calls=expectedCalls[stage];
  const approvals=cfg.guardians.map(s=>r(b.guardian,'approve',s,[log(b.guardian,'Approved',{opHash,signer:s})]));
  const schedule=r(b.guardian,'execute',roles.operator,[log(b.guardian,'Executed',{target:b.timelock,value:'0',opHash}),...calls.map((x,i)=>log(b.timelock,'CallScheduled',{...x,id:opId,index:String(i),value:'0',delay:'86400'}))]);
  const execute=r(b.timelock,'executeBatch',roles.operator,calls.map((x,i)=>log(b.timelock,'CallExecuted',{...x,id:opId,index:String(i),value:'0'})));j.governance[stage]={approvals,schedule,execute};
 }
 gov('activation');
 add('deposit',b.manager,'deposit',roles.investorA,[log(b.manager,'DepositInstant',{payer:roles.investorA,receiver:roles.investorA,assetsIn:'100',sharesOut:'40'})]);
 add('redeem',b.manager,'redeem',roles.investorA,[log(b.manager,'RedeemInstant',{owner:roles.investorA,receiver:roles.investorB,sharesIn:'10',assetsOut:'25'})]);gov('queued');
 for(const [idx,dep,cancel] of [[1,true,false],[2,false,false],[3,true,true],[4,false,true]]){
  const requestId=String(idx),kind=dep?'Deposit':'Redeem',suffix=dep?'deposit':'redeem',key=cancel?'requestCancel'+kind:'request'+kind,amount=dep?'20':'2';
  const req={requestId,[dep?'payer':'owner']:roles.investorA,receiver:roles.investorB,[dep?'assets':'shares']:amount};
  add(key,b.manager,'request'+kind,roles.investorA,[log(b.manager,kind+'Requested',req),log(b.queue,'RequestCreated',{id:requestId,kind:dep?'0':'1',amount,account:dep?roles.investorB:roles.investorA})]);
  if(cancel){add('cancel'+kind,b.manager,'cancel'+kind,roles.investorA,[log(b.queue,'RequestCanceled',{id:requestId})]);add('refund'+kind,b.manager,'claimCanceled'+kind,roles.investorA,[log(b.manager,dep?'DepositRefundClaimed':'RedeemSharesClaimed',{requestId,[dep?'payer':'owner']:roles.investorA,[dep?'assetsRefunded':'sharesReturned']:amount})]);}
  else add('process'+kind,b.manager,'process'+kind,roles.operator,[log(b.queue,'RequestProcessed',{id:requestId,fillAmount:amount,fullyProcessed:true}),log(b.manager,kind+'Processed',{requestId,receiver:roles.investorB,...(dep?{assetsIn:amount,sharesOut:'8'}:{owner:roles.investorA,sharesIn:amount,assetsOut:'5'})})]);
 }
 return {b,cfg,j,receipts,head:{number:block},expectedCalls};
}
function verify(x){return checkJourney(x.b,x.cfg,x.j,x.receipts,x.head,x.expectedCalls);}
function row(x,k){return x.receipts.find(r=>r.hash===x.j.transactions[k]);}
test('complete journal verifies four distinct financial requests and two governance batches',()=>{const x=fixture(),v=verify(x);assert.equal(v.distinctRequests.length,4);assert.equal(v.transactions,25);assert.equal(Object.keys(x.j.transactions).length,STEPS.length);});
test('duplicate or missing receipts, wrong chain and finality fail',()=>{for(const mutate of [x=>x.j.transactions.refundDeposit=x.j.transactions.deposit,x=>x.receipts.pop(),x=>x.j.chainId='1',x=>row(x,'deposit').canonical=false,x=>row(x,'deposit').status=0,x=>row(x,'deposit').blockNumber=x.head.number+1]){const x=fixture();mutate(x);assert.throws(()=>verify(x));}});
test('wrong emitter, sender, beneficiary, amount or request ID fail',()=>{for(const mutate of [x=>row(x,'deposit').logs[0].address=A(999),x=>row(x,'deposit').from=A(999),x=>row(x,'redeem').logs[0].args.receiver=A(999),x=>row(x,'refundDeposit').logs[0].args.assetsRefunded='19',x=>row(x,'processRedeem').logs[1].args.requestId='1']){const x=fixture();mutate(x);assert.throws(()=>verify(x));}});
test('insufficient approvals, altered operation, early execution and hidden governance calls fail',()=>{for(const mutate of [x=>x.j.governance.activation.approvals.pop(),x=>x.receipts.find(r=>r.hash===x.j.governance.activation.execute).timestamp-=1,x=>x.receipts.find(r=>r.hash===x.j.governance.queued.execute).logs[0].args.data='0xdeadbeef',x=>x.receipts.find(r=>r.hash===x.j.governance.queued.execute).logs.push({address:x.b.timelock,name:'CallExecuted',args:{index:'99'}})]){const x=fixture();mutate(x);assert.throws(()=>verify(x));}});
test('ERC1167 runtime encodes exact implementation',()=>{assert.equal(cloneRuntime(A(42)).length,92);assert(cloneRuntime(A(42)).includes(A(42).slice(2)));assert.throws(()=>cloneRuntime('0x1234'));});
test('synthetic deterministic replay with 250 investors, 1500 events and 250 requests',async()=>{const w=workload(250),q=new QuorumReader([w.reader(),w.reader()]);await q.open(w.binding);const r=await syncLedger(q,blankLedger(w.binding),w.options);const s=replay(r.ledger),report=await reconcile(q,r,w.options);assert.equal(s.events,1500);assert.equal(s.assets,0n);assert.equal(s.supply,2500n);assert(report.ready);assert.equal(report.counts.requests,250);});
test('load simulator bounds and per-investor dissent',async()=>{assert.throws(()=>workload(2001));const w=workload(1),q=new QuorumReader([w.reader(),w.reader({dissent:true})]);await q.open(w.binding);const r=await syncLedger(q,blankLedger(w.binding),w.options);await assert.rejects(reconcile(q,r,w.options),/DISAGREEMENT/);});
