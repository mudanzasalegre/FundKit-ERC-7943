import { readFile } from 'node:fs/promises';
import { setTimeout as delay } from 'node:timers/promises';
import { createProvider } from '../../sdk/src/index.js';
import { createBinding,EthereumReader } from '../ethereum.js';
import { serveOperations } from '../server.js';
import { createPsql } from './psql.js';
import { PostgresLedgerStore } from './postgres.js';
import { QuorumReader,validateRpcEndpoints } from './quorum.js';
import { runResilient } from './runner.js';
import { backupLedger,restoreLedger } from './backup.js';
const envInt=(k,d,min,max)=>{const s=process.env[k]??String(d);if(!/^[0-9]+$/.test(s))throw Error('Invalid '+k);const n=Number(s);if(!Number.isSafeInteger(n)||n<min||n>max)throw Error('Invalid '+k);return n;};
async function main(){
 const [command,manifestPath,file,...extra]=process.argv.slice(2);
 if(!['sync','watch','serve','backup','restore'].includes(command)||!manifestPath||extra.length||(['backup','restore'].includes(command)?!file:file!==undefined))throw Error('Usage: node ops/resilience/cli.js sync|watch|serve MANIFEST.json; backup|restore MANIFEST.json FILE');
 const binding=createBinding(JSON.parse(await readFile(manifestPath,'utf8')));if(!['31337','11155111','560048'].includes(binding.chainId))throw Error('Test-network candidate only');
 const query=createPsql({timeoutMs:envInt('FUNDKIT_DB_TIMEOUT_MS',90000,1000,300000)}),store=new PostgresLedgerStore(query,binding,{ttl:envInt('FUNDKIT_DB_LEASE_SECONDS',900,5,3600)});
 if(command==='serve'){await serveOperations({reportReader:()=>store.readReport(),incidentReader:()=>store.incidents(50),port:envInt('FUNDKIT_OPS_PORT',8787,1024,65535),token:process.env.FUNDKIT_OPS_TOKEN,maxAgeSeconds:envInt('FUNDKIT_OPS_REPORT_MAX_AGE',300,5,86400),maxActive:8});return;}
 if(command==='backup'){console.log(JSON.stringify(await backupLedger(store,file)));return;}
 if(command==='restore'){console.log(JSON.stringify(await restoreLedger(store,file,process.env.FUNDKIT_EXPECT_BACKUP_SHA256)));return;}
 const urls=validateRpcEndpoints(process.env.FUNDKIT_RPC_URLS,binding.chainId);
 const providers=urls.map(url=>createProvider(url,{timeoutMs:15000}));
 const options={tag:process.env.FUNDKIT_OPS_TAG??'finalized',allowLocalLatest:process.env.FUNDKIT_OPS_LOCAL_LATEST==='1',chunkSize:envInt('FUNDKIT_OPS_CHUNK',128,1,512),maxChunks:envInt('FUNDKIT_OPS_MAX_CHUNKS',32,1,128)};
 // PostgreSQL resilience mode is finalized-only except explicit isolated local testing.
 if(options.tag!=='finalized'&&!(binding.chainId==='31337'&&options.allowLocalLatest&&options.tag==='latest'))throw Error('Resilient mode requires finalized blocks');
 const policy={maxHeadSkew:envInt('FUNDKIT_RPC_MAX_HEAD_SKEW',128,0,1024)};
 let stop=false;const stopNow=()=>{stop=true;};process.once('SIGINT',stopNow);process.once('SIGTERM',stopNow);
 try{do{try{const reader=new QuorumReader(providers.map(p=>new EthereumReader(p,binding)),policy);const report=await runResilient(store,reader,options);console.log(JSON.stringify(report));if(command==='sync')process.exitCode=report.ready?0:2;}catch(e){console.error('Resilient sync failed; consult private database report and incident history.');if(command==='sync')throw e;}if(command==='watch'&&!stop)await delay(envInt('FUNDKIT_OPS_INTERVAL_SECONDS',30,5,3600)*1000);}while(command==='watch'&&!stop);}
 finally{for(const p of providers)p.destroy();process.off('SIGINT',stopNow);process.off('SIGTERM',stopNow);}
}
main().catch(()=>{console.error('FundKit resilience command failed (details suppressed to protect credentials).');process.exitCode=1;});
