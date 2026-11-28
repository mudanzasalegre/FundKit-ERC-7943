import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {setTimeout as delay} from 'node:timers/promises';
import {mkdtemp,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {binding,reader,ledger,options} from './fixtures.js';
import {QuorumReader} from '../quorum.js';
import {PostgresLedgerStore} from '../postgres.js';
import {createPsql} from '../psql.js';
import {runResilient} from '../runner.js';
import {backupLedger,restoreLedger} from '../backup.js';
import {digest} from '../../ledger.js';

if(process.env.FUNDKIT_RUN_PG_TESTS!=='1'||process.env.FUNDKIT_PG_LOCAL_TEST!=='1'||process.env.PGHOST!=='127.0.0.1'||process.env.PGDATABASE!=='fundkit_test'||process.env.FUNDKIT_TEST_PG_RESTORE_DB!=='fundkit_restore_test') throw Error('Only run destructive integration on the two explicit isolated local test databases');
const env=(role,db='fundkit_test')=>({...process.env,PGUSER:role,PGDATABASE:db});
const store=(b,role='fundkit_worker',db='fundkit_test',ttl=60)=>new PostgresLedgerStore(createPsql({env:env(role,db)}),b,{ttl});
const quorum=(b,...patches)=>new QuorumReader((patches.length?patches:[{},{}]).map(p=>reader(b,p)),{timeoutMs:1000,maxHeadSkew:3});
const sql=(role,query,db='fundkit_test')=>spawnSync('psql',['-X','-w','-qAt','-v','ON_ERROR_STOP=1'],{env:env(role,db),input:query+';\n',encoding:'utf8',timeout:10000});
const now=options.now;
test('PostgreSQL end-to-end: commit, rollback, fencing, role separation, outage, backup and restore',async t=>{
 const b=binding(101),worker=store(b),read=store(b,'fundkit_reader');
 await t.test('two readers, real SQL transaction, canonical hashes and normalized rows',async()=>{
   const result=await runResilient(worker,quorum(b),options);
   assert.equal(result.ready,true);
   const stored=await worker.load();
   assert.equal(stored.ledgerSha,digest(ledger(b)));
   assert.equal(stored.revision,'1');
   assert.equal((await read.readReport()).ready,true);
   assert.equal(sql('postgres',"SELECT count(*) FROM fundkit_ops.events").status,0);
   assert.equal(sql('postgres',"SELECT count(*) FROM fundkit_ops.events").stdout.trim(),'6');
 });
 await t.test('exclusive lease invalidates green report; invalid report rolls back all rows',async()=>{
   const original=await worker.load();
   const result=await Promise.allSettled([worker.acquire(),worker.acquire()]);
   assert.equal(result.filter(x=>x.status==='fulfilled').length,1);
   const lease=result.find(x=>x.status==='fulfilled').value;
   assert.equal((await read.readReport()).ready,false);
   const next=ledger(b,11);
   const bad={schemaVersion:1,chainId:b.chainId,fundId:b.fundId,indexedThrough:999,complete:false,ready:false,status:'attention',issues:[],generatedAt:new Date(now*1000).toISOString()};
   await assert.rejects(worker.commit(lease,original,next,bad),/DB_QUERY_FAILED/);
   assert.equal((await worker.load()).ledgerSha,original.ledgerSha);
   assert.equal((await worker.load()).revision,original.revision);
   await worker.fail(lease,'SYNC_OR_RECONCILIATION_FAILED');
   assert.equal((await read.readReport()).ready,false);
 });
 await t.test('expired writer cannot commit or change a successor report',async()=>{
   const short=store(b,'fundkit_worker','fundkit_test',5),lease=await short.acquire(),old=await short.load();
   await delay(5400);
   const successor=await worker.acquire();
   assert.equal((await short.fail(lease,'RPC_DISAGREEMENT')).recorded,false);
   await assert.rejects(short.renew(lease),/DB_QUERY_FAILED/);
   await assert.rejects(short.commit(lease,old,old.ledger,{chainId:b.chainId,fundId:b.fundId}),/DB_QUERY_FAILED/);
   await worker.fail(successor,'SYNC_OR_RECONCILIATION_FAILED');
   assert((await read.incidents()).some(x=>x.code==='EXPIRED_LEASE'));
 });
 await t.test('real DB role denies direct table access and writer/restore capability to reader',async()=>{
   assert.notEqual(sql('fundkit_reader',"SELECT * FROM fundkit_ops.events").status,0);
   assert.notEqual(sql('fundkit_worker',"DELETE FROM fundkit_ops.events").status,0);
   await assert.rejects(read.acquire(),/DB_QUERY_FAILED/);
   await assert.rejects(read.load(),/DB_QUERY_FAILED/);
   await assert.rejects(worker.restore(ledger(binding(999))),/manifest/);
   assert.equal(await store({...b,share:'0x'+'9'.repeat(40)},'fundkit_reader').readReport(),null);
 });
 await t.test('observed RPC disagreement fails closed; a healthy majority recovers',async()=>{
   await assert.rejects(runResilient(worker,quorum(b,{balanceWrong:true},{},{}),options),/DISAGREEMENT/);
   assert.equal((await read.readReport()).issues[0].code,'RPC_DISAGREEMENT');
   assert.equal((await worker.load()).ledgerSha,digest(ledger(b)));
   const report=await runResilient(worker,quorum(b,{down:true},{},{}),options);
   assert.equal(report.ready,true);assert.equal(report.resilience.degraded,true);
   assert((await read.incidents()).some(x=>x.code==='RPC_DEGRADED'));
 });
 await t.test('SQL readiness guard rejects wrong canonical hash and missing financial checks atomically',async()=>{
   const prior=await worker.load(),report=await read.readReport();
   assert.equal(report.ready,true);
   const lease=await worker.acquire();
   for(const malformed of [
     {...report,head:{...report.head,hash:'0x'+'f'.repeat(64)}},
     {...report,checks:{...report.checks,SUPPLY_MATCH:false}},
     {...report,checks:{}},
     {...report,counts:{...report.counts,events:report.counts.events+1}}
   ]){
     await assert.rejects(worker.commit(lease,prior,prior.ledger,malformed),/DB_QUERY_FAILED/);
     assert.equal((await worker.load()).revision,prior.revision);
     assert.equal((await worker.load()).ledgerSha,prior.ledgerSha);
     assert.equal((await read.readReport()).ready,false);
   }
   await worker.commit(lease,prior,prior.ledger,report);
   assert.equal((await read.readReport()).ready,true);
 });
 await t.test('backup restores only into a new database and cannot inherit readiness',async()=>{
   const dir=await mkdtemp(join(tmpdir(),'fundkit-pg-recovery-'));
   try{
    const file=join(dir,'ledger.json'),backup=store(b,'fundkit_backup'),meta=await backupLedger(backup,file);
    const restore=store(b,'fundkit_restore','fundkit_restore_test'),restoredWorker=store(b,'fundkit_worker','fundkit_restore_test'),restoredRead=store(b,'fundkit_reader','fundkit_restore_test');
    assert.equal((await restoreLedger(restore,file,meta.sha256)).restored,true);
    assert.equal((await restoredRead.readReport()).ready,false);
    assert.equal((await restoredRead.readReport()).issues[0].code,'RESTORED_REVALIDATION_REQUIRED');
    assert.equal((await restoredWorker.load()).ledgerSha,(await worker.load()).ledgerSha);
    await assert.rejects(restoreLedger(restore,file,meta.sha256),/DB_QUERY_FAILED/);
    const reconciled=await runResilient(restoredWorker,quorum(b),options);
    assert.equal(reconciled.ready,true);
    assert.equal((await restoredRead.readReport()).ready,true);
   }finally{await rm(dir,{recursive:true,force:true});}
 });
});
