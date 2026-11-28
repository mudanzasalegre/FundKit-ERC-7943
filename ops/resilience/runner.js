import { syncLedger } from '../ledger.js';
import { reconcile } from '../reconcile.js';
export async function runResilient(store,reader,{...options}={}){
 // Database marks the report not-ready BEFORE touching any RPC.
 const session=await store.acquire();
 try{await reader.open(store.binding);const old=await store.load();await store.renew(session);
 const result=await syncLedger(reader,old.ledger,options);await store.renew(session);
 const report=await reconcile(reader,result,options);report.resilience=reader.evidence();
 await store.commit(session,old,result.ledger,report);return report;
 }catch(error){const code=['RPC_DISAGREEMENT','RPC_QUORUM_UNAVAILABLE'].includes(error?.code)?error.code:'SYNC_OR_RECONCILIATION_FAILED';try{await store.fail(session,code);}catch{/* DB failure leaves the previously committed pending report; never claim success. */}throw error;}
}
