// Replay public Sepolia evidence from independently reviewed input hashes. Never signs or broadcasts.
import {readFile,writeFile,mkdir,lstat} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {dirname,resolve} from 'node:path';
import {fileURLToPath,pathToFileURL} from 'node:url';
import {createProvider} from '../sdk/src/index.js';
import {validateRpcEndpoints} from '../ops/resilience/quorum.js';
import {verifyInstitutional} from './evidence.js';
import {assert} from './policy.js';
import {parseCheckpoint} from './checkpoint.js';

const ROOT=fileURLToPath(new URL('../',import.meta.url));
const sha=b=>createHash('sha256').update(b).digest('hex');
const git=(...args)=>execFileSync('git',['-C',ROOT,...args],{encoding:'utf8'}).trim();
async function input(path){
 const stat=await lstat(path);assert(stat.isFile()&&!stat.isSymbolicLink()&&stat.size<=2*1024*1024,'Invalid input file');
 const bytes=await readFile(path);assert(bytes.length<=2*1024*1024,'Input too large');
 return {data:JSON.parse(bytes.toString('utf8')),sha256:sha(bytes)};
}
function requireHash(actual,expected,label){assert(/^[a-f0-9]{64}$/.test(expected??'')&&actual===expected,'Reviewed '+label+' SHA-256 mismatch');}
async function sourceIdentity(){
 execFileSync('python3',[resolve(ROOT,'ci/release_bundle.py'),'check'],{cwd:ROOT,stdio:'pipe'});
 const manifest=await input(resolve(ROOT,'RELEASE_MANIFEST.json'));
 assert(manifest.data.release==='3.0.0-rc.8'&&manifest.data.status==='candidate-not-production-approved','Unexpected release');
 return {release:manifest.data.release,sourceCommit:git('rev-parse','HEAD'),sourceTree:git('rev-parse','HEAD^{tree}'),releaseManifestSha256:manifest.sha256};
}
async function main(){
 const args=process.argv.slice(2);assert(args.length===3||args.length===6,'Usage: public-audit.js MANIFEST JOURNAL OUTPUT [--checkpoint NUMBER HASH]');
 const checkpoint=parseCheckpoint(args.slice(3));
 const [manifestPath,journalPath,output]=args,source=await sourceIdentity();
 const manifest=await input(manifestPath),journal=await input(journalPath);
 requireHash(manifest.sha256,process.env.FUNDKIT_EXPECT_MANIFEST_SHA256,'deployment manifest');
 requireHash(journal.sha256,process.env.FUNDKIT_EXPECT_JOURNAL_SHA256,'journal');
 const urls=validateRpcEndpoints(process.env.FUNDKIT_RPC_URLS,'11155111');
 const providers=urls.map(url=>createProvider(url,{timeoutMs:15000}));
 try{
  const report=await verifyInstitutional({providers,manifest:manifest.data,journal:journal.data,checkpoint});
  assert(report.chainId==='11155111'&&report.scope==='sepolia-finalized-test-asset'&&report.publicFundLifecycleVerified===true&&report.productionApproved===false&&report.rpc.degraded===false&&report.rpc.configured===urls.length&&report.rpc.available===urls.length,'Public lifecycle incomplete');
  assert(JSON.stringify(await sourceIdentity())===JSON.stringify(source),'Source changed during verification');
  await mkdir(dirname(resolve(output)),{recursive:true,mode:0o700});
  await writeFile(output,JSON.stringify({schemaVersion:1,...source,verifiedAt:new Date().toISOString(),manifestSha256:manifest.sha256,journalSha256:journal.sha256,publicLifecycle:report,historicalReplay:checkpoint!==undefined,currentReadinessVerified:report.currentReadinessVerified,independentAudit:false,productionApproved:false},null,2)+'\n',{flag:'wx',mode:0o600});
  console.log('Sepolia evidence replayed; no production approval.');
 }finally{providers.forEach(p=>p.destroy());}
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href)main().catch(()=>{console.error('Public audit verification failed; no transaction sent or approval issued. Review local inputs, artifacts and RPC availability.');process.exitCode=1;});
