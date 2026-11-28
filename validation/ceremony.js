// Explicitly approved single testnet transactions. No unattended deployment or secrets in CI.
import {readFile,writeFile,mkdir,open} from 'node:fs/promises';
import {dirname,resolve} from 'node:path';
import {createHash} from 'node:crypto';
import {Contract,ContractFactory,Interface} from 'ethers';
import {createProvider,FundKitClient,abis,toJSON,address,uint,bytes32} from '../sdk/src/index.js';
import {connectSigner,deployFundKit,validateConfig} from '../scripts/deploy.js';
import {deployEstimated,sendEstimated,confirmEstimated} from '../scripts/tx-policy.js';
import {simulateBudgetedTransaction,gasPolicyFromEnvironment} from '../sdk/src/gas-policy.js';
import {createBinding} from '../ops/ethereum.js';
import {validateRpcEndpoints} from '../ops/resilience/quorum.js';
import {atomicJSON} from '../ops/store.js';
import {loadTestAsset,verifyTestAsset,EvidenceReader,verifyInstitutional,governanceCalls} from './evidence.js';
import {verifyGovernancePlan} from '../scripts/operate.js';
import {assert} from './policy.js';
const sha=b=>createHash('sha256').update(b).digest('hex');
const read=async path=>{const b=await readFile(path);assert(b.length<=2*1024*1024,'Input too large');return {data:JSON.parse(b.toString('utf8')),sha256:sha(b)};};
const same=(a,b)=>String(a).toLowerCase()===String(b).toLowerCase();
const approved=(actual,env)=>assert(actual===process.env[env],'Explicit approval hash required: '+env+'='+actual);
async function saveNew(path,data){await mkdir(dirname(resolve(path)),{recursive:true,mode:0o700});await writeFile(path,JSON.stringify(toJSON(data),null,2)+'\n',{flag:'wx',mode:0o600});}
async function finalized(provider){assert(BigInt(await provider.send('eth_chainId',[]))===11155111n,'Only Sepolia is accepted by this CLI');const block=await provider.getBlock('finalized');assert(block?.hash&&block.timestamp>=Math.floor(Date.now()/1000)-2400,'Stale finalized Sepolia head');return {number:block.number,hash:block.hash,timestamp:block.timestamp};}
function signingPolicy(){assert(process.env.FUNDKIT_RECEIPT_FINALITY==='finalized','Set FUNDKIT_RECEIPT_FINALITY=finalized');assert(process.env.FUNDKIT_GAS_MODE==='amsterdam','Set FUNDKIT_GAS_MODE=amsterdam');}
function roleCheck(cfg,roles,deployer){const vals=[cfg.navSigner,cfg.custodySigner,cfg.identitySigner,cfg.feeRecipient,...cfg.guardians,roles.investorA,roles.investorB].map(a=>address(a));assert(new Set(vals).size===vals.length&&!vals.includes(address(deployer))&&!vals.includes(address(roles.issuer))&&!vals.includes(address(roles.operator)),'Separated guardian, investor, issuer and operator identities required');assert(address(roles.operator)===address(deployer),'This ceremony uses deployer as queue operator');}
export async function makeStep(client,manifest,roles,step){
 const sender=address(step.sender),fund=manifest.funds[0],action=step.action,args=step.args??{};
 const mk=(to,abi,method,params)=>({chainId:11155111n,from:sender,to,data:new Interface(abi).encodeFunctionData(method,params),value:0n});
 if(action==='governance'){
  const {plan,stage,operation,activationReference}=args,b=createBinding(manifest);
  assert(['activation','queued'].includes(stage)&&['approve','schedule','execute'].includes(operation),'Invalid governance stage');
  assert(plan.chainId==='11155111'&&same(plan.fundId,b.fundId)&&same(plan.timelock,b.timelock)&&same(plan.guardian,b.guardian),'Governance plan binding mismatch');
  const calls=governanceCalls(b,roles.operator,activationReference)[stage];
  assert(plan.targets.length===calls.length&&calls.every((x,i)=>same(x.target,plan.targets[i])&&same(x.data,plan.datas[i])&&BigInt(plan.values[i])===0n),'Unexpected governance batch');
  assert(BigInt(plan.delay)>=BigInt(manifest.configuration.governanceDelay),'Insufficient governance delay');
  const {tl,guardian}=await verifyGovernancePlan(client.provider,plan);
  if(operation==='approve'){assert(manifest.configuration.guardians.some(a=>same(a,sender)),'Wrong guardian signer');return {...await guardian.approve.populateTransaction(plan.guardianHash),chainId:11155111n,from:sender,value:0n};}
  assert(same(sender,roles.operator),'Wrong governance operator');
  const tx=operation==='schedule'?await guardian.execute.populateTransaction(plan.timelock,0,plan.scheduleData,plan.validUntil,plan.salt):await tl.executeBatch.populateTransaction(plan.targets,plan.values,plan.datas,plan.predecessor,plan.salt);
  return {...tx,chainId:11155111n,from:sender,value:0n};
 }
 if(action==='mintTestAsset'){assert(same(sender,roles.issuer)&&[roles.investorA,roles.investorB].some(a=>same(a,args.receiver)),'Invalid test mint role');const v=uint(args.amount);assert(v>0n&&v<=1_000_000_000_000n,'Per-step mint cap');return mk(fund.settlementAsset,['function mint(address,uint256)'],'mint',[address(args.receiver),v]);}
 if(['submitNav','submitCustody','submitIdentity'].includes(action)){
  assert(same(sender,roles.operator),'Only designated operator submits attestations');const signed=args.signed;assert(signed&&signed.fundId.toLowerCase()===fund.id.toLowerCase(),'Attestation belongs to another fund');
  if(action==='submitIdentity'){assert(signed.kind==='identity'&&[roles.investorA,roles.investorB].some(a=>same(a,signed.register.account)),'Invalid identity recipient');const r=signed.register;return mk(fund.identity,abis.IdentityAttestation,'register',[address(r.account),r.payload,uint(r.deadline),r.signature]);}
  const nav=action==='submitNav';assert(signed.kind===(nav?'nav':'custody'),'Attestation kind mismatch');return mk(nav?fund.navOracle:fund.custodyOracle,abis[nav?'NavOracle':'CustodyOracle'],nav?'submitSignedNav':'submitSignedCustody',[signed.encoded,bytes32(args.reference)]);
 }
 const investor=['approveAsset','approveShares','deposit','redeem','redeemWithPermit','requestDeposit','requestRedeem','requestRedeemWithPermit','cancelDeposit','cancelRedeem','claimCanceledDeposit','claimCanceledRedeem','transfer'];
 if(investor.includes(action)){assert(same(sender,roles.investorA),'Wrong investor');if(args.receiver)assert([roles.investorA,roles.investorB].some(a=>same(a,args.receiver)),'Receiver outside ceremony');}
 else assert(['processDeposit','processRedeem'].includes(action)&&same(sender,roles.operator),'Unsupported step/operator');
 return client.prepare(action,{...args,sender});
}
async function main(){
 const [command,inputPath,output,...flags]=process.argv.slice(2);assert(['asset','deploy','step','verify'].includes(command)&&inputPath&&output,'Usage: ceremony.js asset|deploy|step|verify INPUT OUTPUT [--broadcast --keystore FILE]');
 const input=await read(inputPath),broadcast=flags.includes('--broadcast');assert(command!=='verify'||!broadcast,'Verification is read-only');
 if(command==='verify'){
  const manifest=await read(input.data.manifest),journal=await read(input.data.journal);approved(manifest.sha256,'FUNDKIT_EXPECT_MANIFEST_SHA256');
  const providers=validateRpcEndpoints(process.env.FUNDKIT_RPC_URLS,'11155111').map(u=>createProvider(u,{timeoutMs:15000}));
  try{const report=await verifyInstitutional({providers,manifest:manifest.data,journal:journal.data});await saveNew(output,{...report,manifestSha256:manifest.sha256,journalSha256:journal.sha256});console.log('Finalized testnet lifecycle evidence saved; not production approval.');}finally{providers.forEach(p=>p.destroy());}return;
 }
 const p=createProvider(process.env.FUNDKIT_RPC_URL,{timeoutMs:30000});try{
  const head=await finalized(p);let signer;if(broadcast){signingPolicy();approved(input.sha256,'FUNDKIT_EXPECT_ACTION_SHA256');assert(flags.length===3&&flags[0]==='--broadcast'&&flags[1]==='--keystore'&&flags[2],'Require explicit encrypted testnet keystore');signer=await connectSigner(p,flags);}
  else assert(flags.length===0,'Unexpected flags');
  if(command==='asset'){
   assert(input.data.chainId==='11155111','Asset plan must target Sepolia');const issuer=address(input.data.issuer),deployer=address(input.data.deployer),art=await loadTestAsset(),factory=new ContractFactory(art.abi,art.bytecode.object);
   const tx={...await factory.getDeployTransaction(issuer),from:deployer,chainId:11155111n};const {budget}=await simulateBudgetedTransaction(p,tx,gasPolicyFromEnvironment());
   if(!broadcast){await saveNew(output,{actionSha256:input.sha256,chainId:'11155111',issuer,deployer,gasLimit:budget.gasLimit,broadcast:false});return;}
   assert(same(await signer.getAddress(),deployer),'Wrong deployer');await saveNew(output,{actionSha256:input.sha256,status:'started',chainId:'11155111'});
   const asset=await deployEstimated(factory,signer,[issuer]);await atomicJSON(output,{actionSha256:input.sha256,status:'pending',chainId:'11155111',transactionHash:asset.deploymentTransaction().hash});const receipt=await confirmEstimated(p,asset.deploymentTransaction());const check=await verifyTestAsset(p,await asset.getAddress(),{number:receipt.blockNumber},issuer);await atomicJSON(output,{...check,status:'finalized',transactionHash:receipt.hash,blockNumber:receipt.blockNumber,blockHash:receipt.blockHash,chainId:'11155111'});return;
  }
  if(command==='deploy'){
   const {configuration,roles,deployer}=input.data,config=validateConfig(configuration);assert(config.chainId===11155111n&&!config.factory&&config.config.mode===0n,'Use a fresh instant-mode Sepolia fund');roleCheck(config.config,roles,deployer);await verifyTestAsset(p,config.config.settlementAsset,head,roles.issuer);
   if(!broadcast){await saveNew(output,{actionSha256:input.sha256,chainId:'11155111',configValidated:true,testAssetVerified:true,broadcast:false});return;}
   assert(same(await signer.getAddress(),deployer),'Wrong deployer');await saveNew(output,{status:'started',actionSha256:input.sha256,chainId:'11155111'});await deployFundKit({signer,input:configuration,checkpoint:x=>atomicJSON(output,{...x,ceremonyActionSha256:input.sha256})});return;
  }
  const manifest=await read(input.data.manifest);approved(manifest.sha256,'FUNDKIT_EXPECT_MANIFEST_SHA256');assert(input.data.manifestSha256===manifest.sha256,'Step manifest hash mismatch');const m=manifest.data,b=createBinding(m),roles=input.data.roles;assert(b.chainId==='11155111','Step targets non-Sepolia');roleCheck(m.configuration,roles,m.deployer);
  await new EvidenceReader(p,b,m).deployment(head,bytes32(input.data.assetCreation),roles.issuer);
  const client=new FundKitClient({provider:p,chainId:'11155111',fund:m.funds[0],gasPolicy:gasPolicyFromEnvironment()}),tx=await makeStep(client,m,roles,input.data);
  const {budget}=await simulateBudgetedTransaction(p,tx,gasPolicyFromEnvironment());
  if(!broadcast){await saveNew(output,{actionSha256:input.sha256,manifestSha256:manifest.sha256,transaction:tx,gasLimit:budget.gasLimit,broadcast:false});return;}
  assert(same(await signer.getAddress(),tx.from),'Wrong step signer');await saveNew(output,{status:'started',actionSha256:input.sha256,manifestSha256:manifest.sha256});const sent=await sendEstimated(signer,tx);await atomicJSON(output,{status:'pending',actionSha256:input.sha256,transactionHash:sent.hash});const receipt=await confirmEstimated(p,sent);await atomicJSON(output,{status:'finalized',actionSha256:input.sha256,manifestSha256:manifest.sha256,transactionHash:receipt.hash,blockHash:receipt.blockHash,blockNumber:receipt.blockNumber,gasUsed:receipt.gasUsed.toString()});
 }finally{p.destroy();}
}
import {pathToFileURL} from 'node:url';
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href)main().catch(e=>{console.error(String(e.message).replace(/https?:\/\/\S+/g,'[RPC]'));process.exitCode=1;});
