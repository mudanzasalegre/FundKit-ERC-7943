import { resolve } from 'node:path';
import { loadLedger, saveLedger, withLock, atomicJSON } from './store.js';
import { syncLedger } from './ledger.js';
import { reconcile } from './reconcile.js';
export async function runOperations(reader,binding,{statePath,reportPath,...options}){
 if(resolve(statePath)===resolve(reportPath))throw Error('State and report paths must differ');
 return withLock(statePath,async()=>{
  // Mark reports not-ready before beginning. A crash after writing state cannot preserve a green report.
  const failure=code=>({schemaVersion:1,chainId:binding.chainId,fundId:binding.fundId,generatedAt:new Date().toISOString(),complete:false,ready:false,status:'critical',issues:[{severity:'critical',code}]});
  await atomicJSON(reportPath,failure('SYNC_IN_PROGRESS'));
  try{const old=await loadLedger(statePath,binding);const result=await syncLedger(reader,old,options);const report=await reconcile(reader,result,options);await saveLedger(statePath,result.ledger);await atomicJSON(reportPath,report);return report;}
  catch(error){await atomicJSON(reportPath,failure('SYNC_OR_RECONCILIATION_FAILED'));throw error;}
 });
}
