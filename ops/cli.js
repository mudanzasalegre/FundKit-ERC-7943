import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { createProvider } from '../sdk/src/index.js';
import { createBinding,EthereumReader } from './ethereum.js';
import { runOperations } from './run.js';
import { atomicJSON } from './store.js';
import { serveOperations } from './server.js';
const args=process.argv.slice(2), command=args[0];
const path=process.env.FUNDKIT_OPS_DIR??'operations-data';
const statePath=resolve(path,'ledger.json'),reportPath=resolve(path,'report.json');
const envInt=(k,d,min,max)=>{const s=process.env[k]??String(d);if(!/^[0-9]+$/.test(s))throw Error('Invalid '+k);const n=Number(s);if(!Number.isSafeInteger(n)||n<min||n>max)throw Error('Invalid '+k);return n;};
async function main(){
 if(command==='serve'){await serveOperations({reportPath,port:envInt('FUNDKIT_OPS_PORT',8787,1024,65535),token:process.env.FUNDKIT_OPS_TOKEN,maxAgeSeconds:envInt('FUNDKIT_OPS_REPORT_MAX_AGE',300,5,86400)});return;}
 if(!['sync','watch'].includes(command)||!args[1]||args.length!==2)throw Error('Usage: node ops/cli.js sync|watch MANIFEST.json, or serve');
 if(!process.env.FUNDKIT_RPC_URL)throw Error('FUNDKIT_RPC_URL is required');
 const binding=createBinding(JSON.parse(await readFile(args[1],'utf8')));if(!['31337','11155111','560048'].includes(binding.chainId))throw Error('Test-network candidate only');
 const provider=createProvider(process.env.FUNDKIT_RPC_URL,{timeoutMs:15000});const reader=new EthereumReader(provider,binding);
 const options={statePath,reportPath,tag:process.env.FUNDKIT_OPS_TAG??'finalized',allowLocalLatest:process.env.FUNDKIT_OPS_LOCAL_LATEST==='1',chunkSize:envInt('FUNDKIT_OPS_CHUNK',128,1,512),maxChunks:envInt('FUNDKIT_OPS_MAX_CHUNKS',32,1,128)};
 let stop=false;const stopNow=()=>{stop=true;};process.once('SIGINT',stopNow);process.once('SIGTERM',stopNow);
 try{do{try{const report=await runOperations(reader,binding,options);console.log(JSON.stringify(report));if(command==='sync')process.exitCode=report.ready?0:2;}catch(e){console.error('Operations sync failed; inspect private report and RPC configuration');if(command==='sync')throw e;}if(command==='watch'&&!stop)await delay(envInt('FUNDKIT_OPS_INTERVAL_SECONDS',30,5,3600)*1000);}while(command==='watch'&&!stop);}
 finally{provider.destroy();process.off('SIGINT',stopNow);process.off('SIGTERM',stopNow);}
}
main().catch(()=>{console.error('FundKit operations command failed (details suppressed to protect RPC credentials).');process.exitCode=1;});
