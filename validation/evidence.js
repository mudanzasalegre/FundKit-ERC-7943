import {readFile} from 'node:fs/promises';
import {Contract,ContractFactory,Interface,AbiCoder,keccak256} from 'ethers';
import {abis,toJSON} from '../sdk/src/index.js';
import {loadArtifact,validateConfig} from '../scripts/deploy.js';
import {runtimeMatches} from '../scripts/runtime-code.js';
import {createBinding,EthereumReader} from '../ops/ethereum.js';
import {QuorumReader} from '../ops/resilience/quorum.js';
import {addr,hash,number,blankLedger,syncLedger,digest} from '../ops/ledger.js';
import {reconcile} from '../ops/reconcile.js';
import {assert,cloneRuntime,validateJournal,checkJourney} from './policy.js';
import {selectCheckpoint} from './checkpoint.js';
const MODULES={share:['share','CompliantFundShare'],manager:['manager','FundManager'],compliance:['compliance','ComplianceModule'],identity:['identity','IdentityAttestation'],navOracle:['nav','NavOracle'],custodyOracle:['custody','CustodyOracle'],queue:['queue','SettlementQueue'],freeze:['freeze','FreezeManager'],forced:['forced','ForcedTransferController'],roles:['roles','RoleManager'],guardian:['guardian','MultisigGuardian'],timelock:['timelock','TimelockController'],documents:['documents','DocumentRegistry'],proofs:['proofs','ProofRegistry']};
const TEST_SOURCE='test/validation/InstitutionalTestAsset.sol';
export async function loadTestAsset(){
 const artifact=JSON.parse(await readFile(new URL('../out/InstitutionalTestAsset.sol/InstitutionalTestAsset.json',import.meta.url),'utf8'));
 const meta=typeof artifact.metadata==='string'?JSON.parse(artifact.metadata):artifact.metadata;
 assert(meta?.compiler?.version?.startsWith('0.8.39+')&&meta.settings?.evmVersion==='cancun'&&meta.settings?.compilationTarget?.[TEST_SOURCE]==='InstitutionalTestAsset','Invalid test asset build');
 assert(meta.sources[TEST_SOURCE].keccak256===keccak256(await readFile(new URL('../'+TEST_SOURCE,import.meta.url))),'Stale test asset build');
 assert(/^0x[0-9a-f]+$/i.test(artifact.bytecode?.object??'')&&Array.isArray(artifact.abi),'Invalid test asset artifact');return artifact;
}
export async function verifyTestAsset(provider,asset,head,issuer){
 const art=await loadTestAsset(),at=addr(asset),tag={blockTag:head.number},token=new Contract(at,art.abi,provider),code=await provider.getCode(at,head.number);
 assert(runtimeMatches(art.deployedBytecode,code,{allowImmutables:true}),'Settlement asset is not the reviewed test fixture');
 const [actualIssuer,decimals,name,symbol,cap,supply]=await Promise.all([token.issuer(tag),token.decimals(tag),token.name(tag),token.symbol(tag),token.CAP(tag),token.totalSupply(tag)]);
 assert(addr(actualIssuer)===addr(issuer)&&decimals===6n&&name==='FundKit TEST ONLY - NO VALUE'&&symbol==='FKTESTUSD'&&cap===1000000000000000n&&supply<=cap,'Invalid test asset identity or cap');
 // The only immutable is issuer. Match its actual bytes, not only the getter.
 for(const r of Object.values(art.deployedBytecode.immutableReferences??{}).flat()){
  assert(r.length===32&&code.slice(2+r.start*2,2+(r.start+r.length)*2).toLowerCase()===addr(issuer).slice(2).padStart(64,'0'),'Test issuer immutable mismatch');
 }
 return {address:at,issuer:addr(issuer),runtimeHash:keccak256(code),cap:cap.toString(),supply:supply.toString()};
}
const abiValue=v=>typeof v==='bigint'?v.toString():Array.isArray(v)?Array.from(v,abiValue):typeof v==='string'&&/^0x[0-9a-f]+$/i.test(v)?v.toLowerCase():v;
function named(fragment,args){return Object.fromEntries(fragment.inputs.map((p,i)=>[p.name||String(i),abiValue(args[i])]));}
export class EvidenceReader extends EthereumReader{
 constructor(provider,binding,manifest){super(provider,binding);this.manifest=manifest;this.ifaces=new Map();for(const [key,[,name]] of Object.entries(MODULES))this.ifaces.set(binding[key],new Interface(abis[name]));this.ifaces.set(binding.factory,new Interface(abis.FundFactory));this.ifaces.set(binding.registry,new Interface(abis.FundRegistry));}
 async receipt(id,head){
  const [r,tx]=await Promise.all([this.provider.getTransactionReceipt(id),this.provider.getTransaction(id)]);
  assert(r&&tx&&hash(r.hash)===id&&hash(tx.hash)===id&&r.status===1&&number(r.blockNumber)<=head.number&&tx.blockNumber===r.blockNumber&&hash(tx.blockHash)===hash(r.blockHash)&&addr(tx.from)===addr(r.from)&&number(tx.index)===number(r.index),'Missing, failed or nonfinal receipt');
  const block=await this.block(r.blockNumber);assert(block.hash===hash(r.blockHash),'Receipt orphaned');
  assert((tx.to===null&&r.to===null)||(tx.to&&r.to&&addr(tx.to)===addr(r.to)),'Receipt target mismatch');
  assert(r.logs.length<=512,'Oversized receipt');
  const to=tx.to===null?null:addr(tx.to);let method=null;
  if(to&&this.ifaces.has(to)){const parsed=this.ifaces.get(to).parseTransaction({data:tx.data,value:tx.value});assert(parsed,'Unrecognized transaction selector');method=parsed.name;}
  const logs=[];for(const l of r.logs){assert(!l.removed&&hash(l.transactionHash)===id&&l.blockNumber===r.blockNumber&&hash(l.blockHash)===block.hash,'Receipt log binding mismatch');const source=addr(l.address),iface=this.ifaces.get(source);if(!iface)continue;const p=iface.parseLog(l);if(p)logs.push({address:source,name:p.name,args:named(p.fragment,p.args),index:number(l.index)});}
  return {hash:id,status:1,canonical:true,blockNumber:r.blockNumber,blockHash:block.hash,index:r.index,timestamp:block.timestamp,from:addr(tx.from),to,value:tx.value.toString(),method,dataHash:keccak256(tx.data),contractAddress:r.contractAddress?addr(r.contractAddress):null,gasUsed:r.gasUsed.toString(),logs};
 }
 async deployment(head,assetCreation,issuer){
  const b=this.binding,m=this.manifest,o={blockTag:head.number};await this.assertBinding(b);assert(b.start<=head.number,'Fund not finalized');
  const cfg=m.configuration,creation=await this.receipt(b.creationTx,head);assert(creation.method==='createFund'&&creation.to===b.factory&&creation.from===addr(m.deployer)&&creation.value==='0','Unexpected factory creation');
  const tx=await this.provider.getTransaction(b.creationTx),factoryArtifact=await loadArtifact('FundFactory'),iface=new Interface(factoryArtifact.abi),parsed=iface.parseTransaction({data:tx.data,value:tx.value});
  const validated=validateConfig({chainId:b.chainId,salt:parsed.args[0],fund:cfg});
  const expectedData=iface.encodeFunctionData('createFund',[validated.salt,validated.config]);assert(expectedData.toLowerCase()===tx.data.toLowerCase(),'Creation config differs from manifest');
  assert(keccak256(AbiCoder.defaultAbiCoder().encode(['uint256','address','bytes32'],[b.chainId,b.factory,validated.salt]))===b.fundId,'Incorrect deterministic fund id');
  const f=new Contract(b.factory,factoryArtifact.abi,this.provider),registryArtifact=await loadArtifact('FundRegistry'),r=new Contract(b.registry,registryArtifact.abi,this.provider),[factoryCode,registryCode,t]=await Promise.all([this.provider.getCode(b.factory,head.number),this.provider.getCode(b.registry,head.number),f.templates(o)]);
  assert(runtimeMatches(factoryArtifact.deployedBytecode,factoryCode,{allowImmutables:true})&&runtimeMatches(registryArtifact.deployedBytecode,registryCode,{allowImmutables:true}),'Factory/registry runtime mismatch');assert(addr(await f.registry(o))===b.registry&&addr(await f.creator(o))===addr(m.deployer)&&addr(await r.factory(o))===b.factory,'Factory immutable mismatch');
  const registered=await r.getFund(b.fundId,o);assert(addr(registered.settlementAsset)===b.asset,'Registry settlement asset differs');
  const guardian=new Contract(b.guardian,abis.MultisigGuardian,this.provider),tl=new Contract(b.timelock,abis.TimelockController,this.provider),identity=new Contract(b.identity,abis.IdentityAttestation,this.provider),manager=new Contract(b.manager,abis.FundManager,this.provider);
  const [signers,threshold,delay,navSigner,custodySigner,identitySigner,feeRecipient]=await Promise.all([guardian.getSigners(o),guardian.threshold(o),tl.getMinDelay(o),this.nav.navSigner(o),this.custody.custodySigner(o),identity.providerSigner(1,o),manager.feeRecipient(o)]);
  assert(JSON.stringify(Array.from(signers,addr).sort())===JSON.stringify(cfg.guardians.map(addr).sort())&&threshold===BigInt(cfg.threshold)&&delay>=BigInt(cfg.governanceDelay)&&addr(navSigner)===addr(cfg.navSigner)&&addr(custodySigner)===addr(cfg.custodySigner)&&addr(identitySigner)===addr(cfg.identitySigner)&&addr(feeRecipient)===addr(cfg.feeRecipient),'Governance or attester configuration drift');
  const contracts={};for(const [key,[template,name]] of Object.entries(MODULES)){
   const impl=addr(t[template]),art=await loadArtifact(name),[ic,cc]=await Promise.all([this.provider.getCode(impl,head.number),this.provider.getCode(b[key],head.number)]);
   assert(impl===addr(m.templates[template])&&addr(registered[key])===b[key]&&runtimeMatches(art.deployedBytecode,ic)&&cc.toLowerCase()===cloneRuntime(impl)&&keccak256(cc)===b.code[key],'Template or clone mismatch: '+key);contracts[key]={implementation:impl,implementationHash:keccak256(ic),clone:b[key],cloneHash:keccak256(cc)};
  }
  const assetReceipt=await this.receipt(assetCreation,head);assert(assetReceipt.contractAddress===b.asset&&assetReceipt.to===null&&assetReceipt.value==='0','Invalid asset creation receipt');
  const testArt=await loadTestAsset(),assetTx=await this.provider.getTransaction(assetCreation),expected=await new ContractFactory(testArt.abi,testArt.bytecode.object).getDeployTransaction(issuer);
  assert(assetTx.data.toLowerCase()===expected.data.toLowerCase(),'Test asset creation bytecode differs');const asset=await verifyTestAsset(this.provider,b.asset,head,issuer);
  return {fundCreation:creation,asset,contracts,factoryHash:keccak256(factoryCode),registryHash:keccak256(registryCode)};
 }
}
export function governanceCalls(binding,operator,activationReference){
 const manager=new Interface(abis.FundManager),registry=new Interface(abis.FundRegistry);const call=(method,args)=>({target:binding.manager,data:manager.encodeFunctionData(method,args)});
 return {activation:[call('setPaused',[false]),{target:binding.registry,data:registry.encodeFunctionData('setStatus',[binding.fundId,2,hash(activationReference)])}],queued:[call('setPaused',[true]),call('setMode',[1]),call('setOperator',[addr(operator),true]),call('setPaused',[false])]};
}
export async function verifyInstitutional({providers,manifest,journal,local=false,now,checkpoint,chunkSize=512,maxRounds=8}){
 const binding=createBinding(manifest),j=validateJournal(journal,binding);assert(j.roles.operator===addr(manifest.deployer),'Ceremony operator must be original deployer');assert(binding.chainId==='11155111'||local&&binding.chainId==='31337','Only Sepolia or explicitly isolated local execution');
 assert(local=== (binding.chainId==='31337'),'Local/public label mismatch');assert(Number.isInteger(maxRounds)&&maxRounds>=1&&maxRounds<=8,'Invalid scan rounds');
 const readers=providers.map(p=>new EvidenceReader(p,binding,manifest)),quorum=new QuorumReader(readers,{maxHeadSkew:128});await quorum.open(binding);assert(!quorum.evidence().degraded,'Full validation requires every configured RPC');
 assert(!local||checkpoint===undefined,'Historical replay is a public-only option');
 const tag=local?'latest':'finalized',selection=local?{head:await quorum.block(tag),at:now??Math.floor(Date.now()/1000),historical:false}:await selectCheckpoint(quorum,{checkpoint,start:binding.start,now});
 const {head}=selection,deployment=await quorum.equal('deployment',[head,j.txs.assetCreation,j.roles.issuer]);
 const receipts=[];for(const h of j.all)receipts.push(await quorum.equal('receipt',[h,head]));
 const journey=checkJourney(binding,manifest.configuration,journal,receipts,head,governanceCalls(binding,j.roles.operator,journal.activationReference));
 // Freeze the common head for the entire replay, then verify its canonical hash again.
 const pinned=Object.create(quorum);pinned.block=t=>typeof t==='string'?Promise.resolve(head):quorum.block(t);
 let old=blankLedger(binding),result;for(let i=0;i<maxRounds;i++){result=await syncLedger(pinned,old,{tag,allowLocalLatest:local,chunkSize,maxChunks:128});if(result.complete)break;old=result.ledger;}
 assert(result.complete,'Validation replay backlog exceeds bounded scan; re-run with a fresh test fund');const report=await reconcile(pinned,result,{now:selection.at});
 assert(report.ready&&report.financial.reservedAssets==='0'&&report.financial.reservedShares==='0'&&BigInt(report.financial.totalSupply)>0n,'Finalized reconciliation failed or reserves remain');
 for(const id of journey.distinctRequests)assert(result.state.requests.has(id)&&result.state.requests.get(id).reserved==='0','Journal request missing in ledger');
 // Every manager event in the demonstration must also exist in the replayed canonical history.
 const seen=new Set(result.ledger.chunks.flatMap(c=>c.events.map(e=>e.tx)));
 for(const key of ['deposit','redeem','requestDeposit','processDeposit','requestRedeem','processRedeem','requestCancelDeposit','cancelDeposit','refundDeposit','requestCancelRedeem','cancelRedeem','refundRedeem'])assert(seen.has(j.txs[key]),'Journal transaction omitted from event replay: '+key);
 assert((await quorum.block(head.number)).hash===head.hash,'Validation head changed');await quorum.assertBinding(binding);
 if(!local){const end=await quorum.block('finalized'),clock=now??Math.floor(Date.now()/1000);assert(end.number>=selection.finalized.number&&end.timestamp<=clock+60&&clock-end.timestamp<=2400&&(await quorum.block(selection.finalized.number)).hash===selection.finalized.hash&&(await quorum.block(head.number)).hash===head.hash,'Finality or checkpoint changed');if(!selection.historical)assert(clock-head.timestamp<=2400,'Selected readiness block became stale');}
 return toJSON({schemaVersion:1,scope:local?'isolated-local-anvil':'sepolia-finalized-test-asset',chainId:binding.chainId,fundId:binding.fundId,head,readinessAt:selection.historical?'historical-block':local?'local-head':'current-finalized-block',currentReadinessVerified:!local&&!selection.historical,finalizedAtReplay:selection.finalized??null,journey,deployment,receipts,reconciliation:report,ledgerSha256:digest(result.ledger),rpc:quorum.evidence(),independentOperatorsVerified:false,publicFundLifecycleVerified:!local,productionApproved:false});
}
