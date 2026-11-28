import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { createReadOnlyRpc,checkForkPricing } from '../scripts/check-glamsterdam-rpc.mjs';
import { createProvider } from '../sdk/src/index.js';
import { validateConfig } from '../scripts/deploy.js';
import { Contract } from 'ethers';
import { atomicJSON } from './store.js';
const CHAIN=11155111n,ACTIVATION=1791294816;
const quantity=x=>{if(typeof x!=='string'||!/^0x(?:0|[1-9a-f][0-9a-f]*)$/i.test(x)||x.length>66)throw Error('Invalid RPC quantity');return BigInt(x);};
export async function inspectSepolia(rpc,{now=Math.floor(Date.now()/1000),from,requirePricing=true}={}){
 if(quantity(await rpc('eth_chainId',[]))!==CHAIN)throw Error('Not Sepolia');const head=await rpc('eth_getBlockByNumber',['latest',false]),finalized=await rpc('eth_getBlockByNumber',['finalized',false]);
 for(const b of [head,finalized])if(!b||!/^0x[0-9a-f]{64}$/i.test(b.hash??'')||quantity(b.timestamp)<BigInt(ACTIVATION)||quantity(b.timestamp)>BigInt(now+60))throw Error('Invalid post-activation block');
 const lag=quantity(head.timestamp)-quantity(finalized.timestamp);if(lag<0n||lag>2400n||BigInt(now)-quantity(head.timestamp)>600n||quantity(finalized.number)>quantity(head.number))throw Error('Stale or inconsistent Sepolia finality');
 const canonical=await rpc('eth_getBlockByNumber',[finalized.number,false]);if(canonical?.hash!==finalized.hash)throw Error('Finalized block changed');
 let pricing=null;if(requirePricing)pricing=await checkForkPricing(rpc,{chainId:CHAIN.toString(),fork:'amsterdam',from});
 if(quantity(await rpc('eth_chainId',[]))!==CHAIN||(await rpc('eth_getBlockByNumber',[finalized.number,false]))?.hash!==finalized.hash)throw Error('RPC changed during preflight');
 return {network:'sepolia',chainId:CHAIN.toString(),activationTimestamp:ACTIVATION,head:{number:quantity(head.number).toString(),hash:head.hash,timestamp:quantity(head.timestamp).toString()},finalized:{number:quantity(finalized.number).toString(),hash:finalized.hash,timestamp:quantity(finalized.timestamp).toString()},finalityLagSeconds:lag.toString(),pricing,readOnly:true,broadcast:false,publicDeploymentVerified:false};
}
async function main(){const url=process.env.FUNDKIT_RPC_URL;if(!url)throw Error('Set FUNDKIT_RPC_URL');const raw=process.argv[2]?JSON.parse(await readFile(process.argv[2],'utf8')):null;const rpc=createReadOnlyRpc(url,{timeoutMs:20000});const report=await inspectSepolia(rpc,{from:process.env.FUNDKIT_PROBE_FROM,requirePricing:process.env.FUNDKIT_PREFLIGHT_FINALITY_ONLY!=='1'});
 if(raw){const {chainId,config,factory}=validateConfig(raw);if(chainId!==CHAIN)throw Error('Configuration is not Sepolia');const p=createProvider(url,{timeoutMs:20000});try{const block=Number(report.finalized.number);if((await p.getBlock(block))?.hash!==report.finalized.hash)throw Error('Preflight block changed');const addresses=[config.navSigner,config.custodySigner,config.identitySigner,config.feeRecipient,...config.guardians].map(a=>a.toLowerCase());if(new Set(addresses).size!==addresses.length)throw Error('Institutional testnet requires separate operator identities');if(await p.getCode(config.settlementAsset,block)==='0x')throw Error('No test settlement token at configured address');const decimals=await new Contract(config.settlementAsset,['function decimals() view returns (uint8)'],p).decimals({blockTag:block});if(decimals>18n)throw Error('Unsupported asset decimals');if(factory&&await p.getCode(factory,block)==='0x')throw Error('No configured factory runtime');if((await p.getBlock(block))?.hash!==report.finalized.hash||BigInt(await p.send('eth_chainId',[]))!==CHAIN)throw Error('Preflight context changed');report.configuration={validated:true,assetDecimals:Number(decimals),separateIdentities:true,factoryPresent:Boolean(factory),assetOwnershipVerified:false};}finally{p.destroy();}}
 if(process.env.FUNDKIT_PREFLIGHT_REPORT)await atomicJSON(process.env.FUNDKIT_PREFLIGHT_REPORT,report);console.log(JSON.stringify(report,null,2));}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href)main().catch(()=>{console.error('Sepolia preflight failed; check endpoint, finality, gas repricing and optional configuration. No transaction was sent.');process.exitCode=1;});
