// Synthetic, deterministic institutional load/recovery drill. No public RPC or real fund writes.
import {performance} from 'node:perf_hooks';
import {mkdtemp,rm,mkdir,writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';
import assert from 'node:assert/strict';
import {normalizeEvent,digest} from '../ops/ledger.js';
import {QuorumReader} from '../ops/resilience/quorum.js';
import {PostgresLedgerStore} from '../ops/resilience/postgres.js';
import {createPsql} from '../ops/resilience/psql.js';
import {runResilient} from '../ops/resilience/runner.js';
import {backupLedger,restoreLedger} from '../ops/resilience/backup.js';

const A=i=>'0x'+i.toString(16).padStart(40,'0'),H=i=>'0x'+i.toString(16).padStart(64,'0');
export function workload(n){
 if(!Number.isSafeInteger(n)||n<1||n>2000)throw Error('Workload must be 1–2000 synthetic investors');
 const b={chainId:'31337',fundId:H(27000+n),start:10,startHash:H(10),share:A(1),manager:A(2),queue:A(3),registry:A(4)},events=[];
 const holder=i=>A(10000+i);
 for(let i=0;i<n;i++){
  const block=10+i,account=holder(i),requestId=String(i+1);
  const add=(name,args,source,index,tx)=>events.push(normalizeEvent(name,args,{source,block,index,blockHash:H(block),tx:H(100000+i*4+tx)}));
  add('Transfer',{from:A(0),to:account,value:'10'},b.share,0,0);
  add('DepositInstant',{assetsIn:'25',fee:'0',sharesOut:'10'},b.manager,1,0);
  add('RequestCreated',{id:requestId,kind:'0',account,amount:'20',limit:'0',deadline:'0'},b.queue,2,1);
  add('DepositRequested',{requestId,payer:account,receiver:account,assets:'20',minSharesOut:'0',deadline:'0'},b.manager,3,1);
  add('RequestCanceled',{id:requestId},b.queue,4,2);
  add('DepositRefundClaimed',{requestId,payer:account,assetsRefunded:'20'},b.manager,5,3);
 }
 const tip=9+n,now=100000+tip,holders=new Set(Array.from({length:n},(_,i)=>holder(i)));
 const reader=({dissent=false,down=false}={})=>({
  async assertBinding(v){if(down)throw Object.assign(Error('offline'),{code:'NETWORK_ERROR'});assert.equal(digest(v),digest(b));},
  async block(tag){const block=typeof tag==='string'?tip:tag;return {number:block,hash:H(block),timestamp:100000+block};},
  async events(_b,from,to){return events.filter(e=>e.block>=from&&e.block<=to);},
  async snapshot(){return {totalSupply:BigInt(n)*10n,escrowAssets:0n,escrowShares:0n,managerAssets:BigInt(n)*25n,managerShares:0n,treasuryAssets:BigInt(n)*25n,availableLiquidity:BigInt(n)*25n,treasury:b.manager,nextId:BigInt(n)+1n,topologyMatches:true,runtimeMatches:true,governanceMatches:true,paused:false,transferPaused:false,fundOpsPaused:false,oraclePaused:false,navUsable:true,custodyFresh:true,registryStatus:2,nav1e18:250n,navEpoch:1n,custodyAssets:BigInt(n)*25n,assetDecimals:6,shareDecimals:18};},
  async balance(_b,a){return holders.has(a)?dissent&&a===holder(0)?9n:10n:0n;},
  async request(_b,id){const i=Number(id)-1;assert(i>=0&&i<n);return {id:BigInt(id),kind:0n,account:holder(i),amount:20n,limit:0n,deadline:0n,status:4n,escrowAssets:0n,escrowShares:0n,payer:holder(i),receiver:A(0)};}
 });
 return {binding:b,events,reader,options:{tag:'latest',allowLocalLatest:true,chunkSize:128,maxChunks:32,now}};
}
function isolated(){
 if(process.env.FUNDKIT_RUN_PG_TESTS!=='1'||process.env.FUNDKIT_PG_LOCAL_TEST!=='1'||process.env.PGHOST!=='127.0.0.1'||process.env.PGDATABASE!=='fundkit_test'||process.env.FUNDKIT_TEST_PG_RESTORE_DB!=='fundkit_restore_test')throw Error('Load drill requires the two isolated local CI databases; never run on operational data');
}
const timed=async fn=>{const start=performance.now();return {value:await fn(),ms:Math.round((performance.now()-start)*1000)/1000};};
export async function runLoad(n){
 isolated();const w=workload(n),b=w.binding;
 const store=(role,db='fundkit_test')=>new PostgresLedgerStore(createPsql({env:{...process.env,PGUSER:role,PGDATABASE:db},timeoutMs:120000}),b,{ttl:600});
 const worker=store('fundkit_worker'),rd=store('fundkit_reader'),quorum=(...opts)=>new QuorumReader((opts.length?opts:[{},{}]).map(w.reader),{timeoutMs:120000});
 const t=await timed(()=>runResilient(worker,quorum(),w.options));assert(t.value.ready);assert.equal(t.value.counts.events,6*n);assert.equal(t.value.counts.accounts,n);assert.equal(t.value.counts.requests,n);assert.equal(t.value.financial.totalSupply,String(10*n));assert.equal(t.value.financial.availableLiquidity,String(25*n));
 const before=await worker.load();const incremental=await timed(()=>runResilient(worker,quorum(),w.options));assert(incremental.value.ready);assert.equal((await worker.load()).ledgerSha,before.ledgerSha);
 const dissent=await timed(async()=>{await assert.rejects(runResilient(worker,quorum({dissent:true},{},{}),w.options),/DISAGREEMENT/);assert.equal((await rd.readReport()).ready,false);assert.equal((await worker.load()).ledgerSha,before.ledgerSha);});
 const recovered=await timed(()=>runResilient(worker,quorum({down:true},{},{}),w.options));assert(recovered.value.ready&&recovered.value.resilience.degraded);
 const dir=await mkdtemp(join(tmpdir(),'fundkit-load-'));
 try{
  const file=join(dir,'ledger.json'),backup=await timed(()=>backupLedger(store('fundkit_backup'),file)),restore=await timed(()=>restoreLedger(store('fundkit_restore','fundkit_restore_test'),file,backup.value.sha256));
  assert.equal(restore.value.restored,true);const restoredRead=store('fundkit_reader','fundkit_restore_test'),restoredWorker=store('fundkit_worker','fundkit_restore_test');assert.equal((await restoredRead.readReport()).ready,false);
  const revalidation=await timed(()=>runResilient(restoredWorker,quorum(),w.options));assert(revalidation.value.ready);assert.equal((await restoredWorker.load()).ledgerSha,before.ledgerSha);
  return {investors:n,requests:n,events:6*n,checks:'passed',ledgerSha256:before.ledgerSha,backupBytes:backup.value.bytes,backupSha256:backup.value.sha256,timingsMs:{initial:t.ms,incremental:incremental.ms,dissent:dissent.ms,degradedRecovery:recovered.ms,backup:backup.ms,restore:restore.ms,revalidation:revalidation.ms},eventsPerSecond:Math.round(6*n/(t.ms/1000)),memoryRssBytes:process.memoryUsage().rss,syntheticRpc:true,realPostgres:true,productionSla:false};
 }finally{await rm(dir,{recursive:true,force:true});}
}
async function main(){isolated();const rows=[];for(const n of [250,1000]){const r=await runLoad(n);rows.push(r);console.log(JSON.stringify(r));}await mkdir('reports/institutional',{recursive:true});await writeFile('reports/institutional/load.json',JSON.stringify({schemaVersion:1,sourceCommit:process.env.GITHUB_SHA??null,scenario:'synthetic bounded load; actual PostgreSQL transactions and roles; no public RPC',cases:rows,productionApproved:false},null,2)+'\n');}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href)main().catch(e=>{console.error(e.message);process.exitCode=1;});
