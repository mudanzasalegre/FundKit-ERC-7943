// Assemble an explicitly local validation dossier; not a release approval.
import {readFile,writeFile,mkdir} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import {assert} from './policy.js';
const sha=b=>createHash('sha256').update(b).digest('hex');
async function load(path){const bytes=await readFile(path);assert(bytes.length<=64*1024*1024,'Evidence exceeds bound');return {path,sha256:sha(bytes),bytes:bytes.length,data:JSON.parse(bytes.toString('utf8'))};}
async function main(){
 const paths=['RELEASE_MANIFEST.json','reports/glamsterdam-runs/amsterdam/institutional-evidence.json','reports/glamsterdam-runs/amsterdam/institutional-journal.json','reports/glamsterdam-runs/amsterdam/results.json','reports/glamsterdam-runs/amsterdam/postgres-operations.json','reports/institutional/load.json'];
 const rows=await Promise.all(paths.map(load)),[manifest,institutional,journal,smoke,pg,loadReport]=rows.map(x=>x.data);
 assert(manifest.release==='3.0.0-rc.7'&&manifest.status==='candidate-not-production-approved','Unexpected release');
 assert(institutional.scope==='isolated-local-anvil'&&institutional.chainId==='31337'&&institutional.publicFundLifecycleVerified===false&&institutional.productionApproved===false&&institutional.reconciliation.ready&&institutional.journey.distinctRequests.length===4,'Missing local institutional validation');
 assert(journal.fundId.toLowerCase()===institutional.fundId&&journal.chainId==='31337','Journal mismatch');
 assert(smoke.hardfork==='amsterdam'&&smoke.passed>=37&&pg.localAnvil===true&&pg.independentNodes===false,'Missing local integration/SQL evidence');
 assert(loadReport.sourceCommit===(process.env.GITHUB_SHA??null)&&loadReport.cases.length===2&&[250,1000].every(n=>loadReport.cases.some(c=>c.investors===n&&c.events===n*6&&c.requests===n&&c.checks==='passed'&&c.realPostgres===true&&c.syntheticRpc===true)),'Incomplete load report');
 await mkdir('reports/institutional',{recursive:true});
 const report={schemaVersion:1,release:manifest.release,sourceCommit:process.env.GITHUB_SHA??null,ciRun:process.env.GITHUB_RUN_ID??null,scope:'local institutional testnet rehearsal; actual local contracts and PostgreSQL; synthetic RPC load',files:rows.map(({path,sha256,bytes})=>({path,sha256,bytes})),localLifecycleVerified:true,publicFundLifecycleVerified:false,independentAudit:false,productionApproved:false,openGates:['broad symbolic fee verification must be checked separately on the exact commit','operator-funded Sepolia lifecycle','independent audit and remediation','independent upstream and infrastructure/load/PITR validation','legal and governance approval','signed release']};
 await writeFile('reports/institutional/dossier.json',JSON.stringify(report,null,2)+'\n');console.log('Local institutional dossier assembled; public and production approval explicitly false.');
}
main().catch(e=>{console.error(e.message);process.exitCode=1;});
