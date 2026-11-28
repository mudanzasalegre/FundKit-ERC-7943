import assert from 'node:assert/strict';
import { mkdtemp,rm,writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createBinding,EthereumReader } from './ethereum.js';
import { runOperations } from './run.js';
import { createOperationsServer } from './server.js';
export async function operationsSmoke({provider,manifest,client,manager,asset,alice,aliceAddress,bobAddress,confirmed,check,reportDir}){
 const dir=await mkdtemp(join(tmpdir(),'fundkit-ops-'));let server;
 try{const binding=createBinding(manifest),reader=new EthereumReader(provider,binding);const opts={statePath:join(dir,'state.json'),reportPath:join(dir,'report.json'),tag:'latest',allowLocalLatest:true,chunkSize:64,maxChunks:128};
 const sync=async()=>runOperations(reader,binding,{...opts,now:(await provider.getBlock('latest')).timestamp});const report=await sync();check('Operations ledger reconstructs all shares, reserves and requests on actual contracts',report.complete&&report.ready&&Object.values(report.checks).every(Boolean)&&report.counts.requests>=4);
 const checkpoint=await provider.send('evm_snapshot',[]);const value=2000000n;
 const request=async()=>{await confirmed(asset.mint(aliceAddress,value));await confirmed(client.sendPrepared(alice,client.prepare('approveAsset',{sender:aliceAddress,amount:value})));const deadline=(BigInt((await provider.getBlock('latest')).timestamp)+3600n).toString();await confirmed(client.sendPrepared(alice,client.prepare('requestDeposit',{sender:aliceAddress,receiver:bobAddress,assets:value,minSharesOut:'0',deadline})));};
 await request();const pending=await sync();check('Operations monitor detects a new reserved request incrementally',pending.ready&&pending.financial.reservedAssets===value.toString()&&pending.requests.open===1);
 assert.equal(await provider.send('evm_revert',[checkpoint]),true);const rollback=await sync();check('Operations ledger rolls back a real local reorganization without duplicating reserves',rollback.complete&&rollback.rolledBack>0&&rollback.financial.reservedAssets==='0'&&rollback.counts.requests===report.counts.requests);
 await request();const next=await sync();const requestId=BigInt(next.counts.requests);await confirmed(client.sendPrepared(alice,client.prepare('cancelDeposit',{sender:aliceAddress,requestId})));const canceled=await sync();check('Canceled request remains reserved until original payer claims',canceled.requests.canceledAwaitingRefund===1&&canceled.financial.reservedAssets===value.toString()&&!canceled.ready&&canceled.issues.some(x=>x.code==='REFUNDS_PENDING'));
 await confirmed(client.sendPrepared(alice,client.prepare('claimCanceledDeposit',{sender:aliceAddress,requestId})));const refunded=await sync();check('Operational reconciliation verifies the released refund and exact aggregate reserves',refunded.ready&&refunded.financial.reservedAssets==='0'&&refunded.requests.canceledAwaitingRefund===0);
 const token='smoke-token-not-a-secret-01234567890123456789';server=createOperationsServer({reportPath:opts.reportPath,token,clock:()=>Date.parse(refunded.generatedAt)});await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));const base=`http://127.0.0.1:${server.address().port}`;const headers={Authorization:'Bearer '+token};const unauthorized=await fetch(base+'/v1/operations');const readiness=await fetch(base+'/readyz',{headers});const metrics=await (await fetch(base+'/metrics',{headers})).text();check('Operations HTTP requires authorization and exposes health and metrics without signing',unauthorized.status===401&&readiness.status===200&&metrics.includes('fundkit_ready 1'));
 await writeFile(join(reportDir,'operations.json'),JSON.stringify({initial:report,pending,rollback,canceled,refunded,publicDeployment:false},null,2)+'\n');
 }finally{if(server){server.closeAllConnections();await new Promise(resolve=>server.close(resolve));}await rm(dir,{recursive:true,force:true});}
}
