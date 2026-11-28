import {writeFile} from 'node:fs/promises';
import {join} from 'node:path';
import {createBinding,EthereumReader} from '../ethereum.js';
import {createPsql} from './psql.js';
import {PostgresLedgerStore} from './postgres.js';
import {QuorumReader} from './quorum.js';
import {runResilient} from './runner.js';
export async function postgresSmoke({provider,manifest,check,reportDir}){
 if(process.env.FUNDKIT_RUN_PG_TESTS!=='1'||process.env.FUNDKIT_PG_LOCAL_TEST!=='1'||process.env.PGHOST!=='127.0.0.1'||process.env.PGDATABASE!=='fundkit_test')throw Error('Isolated local PostgreSQL test required');
 const binding=createBinding(manifest);if(binding.chainId!=='31337')throw Error('Local Anvil only');
 const worker=new PostgresLedgerStore(createPsql(),binding,{ttl:300});
 const read=new PostgresLedgerStore(createPsql({env:{...process.env,PGUSER:'fundkit_reader'}}),binding);
 // These are two reader instances against the same isolated Anvil. NOT evidence of independent nodes.
 const readers=()=>new QuorumReader([new EthereumReader(provider,binding),new EthereumReader(provider,binding)]);
 const opts={tag:'latest',allowLocalLatest:true,chunkSize:64,maxChunks:128,now:(await provider.getBlock('latest')).timestamp};
 const report=await runResilient(worker,readers(),opts);
 check('PostgreSQL commits canonical real-contract ledger, cash and share reconciliation',report.ready&&Object.values(report.checks).every(Boolean)&&report.counts.requests>=4);
 const persisted=await worker.load(),storedReport=await read.readReport();
 check('Read-only PostgreSQL role reads exact committed report and complete indexed history',storedReport.ready&&persisted.ledger.chunks.length>0&&storedReport.financial.totalSupply===report.financial.totalSupply);
 const a=new EthereumReader(provider,binding),b=new EthereumReader(provider,binding);b.events=async(...args)=>{const logs=await a.events(...args);return logs.slice(1);};
 // An already synchronized ledger may have no new event reads; use a direct historical quorum query.
 const q=new QuorumReader([a,b]);await q.open(binding);let failed=false;
 try{await q.events(binding,binding.start,(await provider.getBlock('latest')).number);}catch(e){failed=e.code==='RPC_DISAGREEMENT';}
 check('Real historical log omission is detected by cross-reader comparison',failed);
 await writeFile(join(reportDir,'postgres-operations.json'),JSON.stringify({report,revision:persisted.revision,ledgerSha:persisted.ledgerSha,localAnvil:true,independentNodes:false},null,2)+'\n');
}
