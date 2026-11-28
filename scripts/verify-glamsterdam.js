import { spawnSync } from 'node:child_process';
import { mkdirSync, writeFileSync, rmSync, readFileSync, readdirSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const forks = ['cancun','osaka','amsterdam'];
const args = process.argv.slice(2);
if (args.length > 1 || (args.length && !forks.includes(args[0]))) throw new Error('Usage: npm run test:glamsterdam -- [cancun|osaka|amsterdam]');
const selected = args.length ? args : forks;
const reportDir = resolve(root,'reports/glamsterdam-runs');
mkdirSync(reportDir,{recursive:true});
const walk = dir => readdirSync(resolve(root,dir),{withFileTypes:true}).flatMap(e=>e.isDirectory()?walk(`${dir}/${e.name}`):[`${dir}/${e.name}`]);
const files = [...['src','test','sdk/src','sdk/test','api','ops','validation','scripts','script','lib/forge-std/src'].flatMap(walk),'foundry.toml','package.json','package-lock.json'];
const hashes = Object.fromEntries(files.sort().map(f=>[f,createHash('sha256').update(readFileSync(resolve(root,f))).digest('hex')]));
const summary={release:'2.7.0-rc.1',portableCompilerTarget:'cancun',selected,sourceSha256:hashes,started:new Date().toISOString(),status:'running',steps:[]};
const summaryPath=resolve(reportDir,`matrix-${selected.join('-')}.json`);
const save=()=>writeFileSync(summaryPath,JSON.stringify(summary,null,2)+'\n');
const run=(label,command,argv,extraEnv={})=>{
  const row={label,command,args:argv,status:'running'};summary.steps.push(row);save();
  console.log(`\n== ${label} ==`);
  const r=spawnSync(command,argv,{cwd:root,stdio:'inherit',env:{...process.env,...extraEnv},timeout:45*60*1000});
  row.exitCode=r.status;row.status=r.status===0&&!r.error?'passed':'failed';
  if(r.error)row.error=r.error.code??r.error.name;
  save();if(row.status!=='passed')throw new Error(`${label} failed; no readiness claim`);
};
try {
  // Require actual tools and rebuild portable artifacts. All local transactions use isolated Anvil.
  run('Foundry version','forge',['--version']);
  run('Portable Cancun build','forge',['build','--sizes'],{FOUNDRY_PROFILE:'default'});
  run('Regenerate portable ABIs',process.execPath,['scripts/export-abis.js']);
  for(const fork of selected){
    const dir=resolve(reportDir,fork);rmSync(dir,{recursive:true,force:true});
    // Compile portable bytecode; select the execution hardfork independently of solc.
    // Amsterdam compilation is experimental and is not required for compatible bytecode.
    run(`Solidity tests (${fork})`,'forge',['test','--evm-version','cancun','--hardfork',fork,'--out',`out-fork-${fork}`,'--cache-path',`cache-fork-${fork}`,'--fuzz-seed','7943212026'],{FOUNDRY_PROFILE:'ci'});
    run(`Portable bytecode integration (${fork})`,process.execPath,['scripts/smoke-local.js'],{FUNDKIT_TEST_HARDFORK:fork,FUNDKIT_GAS_MODE:fork==='amsterdam'?'amsterdam':'portable',FUNDKIT_GAS_MARGIN_BPS:'2000',FUNDKIT_RECEIPT_FINALITY:'confirmations',FUNDKIT_CONFIRMATIONS:'1'});
    const evidence=JSON.parse(readFileSync(resolve(dir,'results.json'),'utf8'));
    const probe=JSON.parse(readFileSync(resolve(dir,'fork-pricing.json'),'utf8'));
    if(evidence.hardfork!==fork||evidence.passed<34||probe.expectedFork!==fork||!probe.pricingFingerprint||probe.broadcast!==false||!probe.baselineTx||!probe.writeTx)throw new Error(`Incomplete integration evidence for ${fork}`);
  }
  // Source changes during the run invalidate the evidence, except the explicitly regenerated ABI.
  for(const [file,digest] of Object.entries(hashes)) if(file!=='sdk/src/abi.generated.js'&&createHash('sha256').update(readFileSync(resolve(root,file))).digest('hex')!==digest)throw new Error(`Source changed during verification: ${file}`);
  summary.status='passed_selected_forks';
}catch(error){summary.status='failed';summary.error=String(error.message);process.exitCode=1;console.error(summary.error);}
finally{summary.finished=new Date().toISOString();save();}
