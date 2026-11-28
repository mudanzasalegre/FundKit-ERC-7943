import {normalizeEvent} from '../../ledger.js';
export const A=i=>'0x'+i.toString(16).padStart(40,'0'),H=i=>'0x'+i.toString(16).padStart(64,'0');
export const binding=(n=1)=>({chainId:'31337',fundId:H(n),start:10,startHash:H(10),share:A(1),manager:A(2),queue:A(3),registry:A(4)});
const ZERO=A(0),ALICE=A(5),BOB=A(6);
const e=(name,args,source,block,index,tx=block)=>normalizeEvent(name,args,{source,block,index,blockHash:H(block),tx:H(tx)});
export const events=b=>[e('Transfer',{from:ZERO,to:ALICE,value:'10'},b.share,10,0),e('DepositInstant',{assetsIn:'25',fee:'0',sharesOut:'10'},b.manager,10,1),e('RequestCreated',{id:'1',kind:'0',account:BOB,amount:'20',limit:'0',deadline:'0'},b.queue,11,0),e('DepositRequested',{requestId:'1',payer:ALICE,receiver:BOB,assets:'20',minSharesOut:'0',deadline:'0'},b.manager,11,1),e('RequestCanceled',{id:'1'},b.queue,12,0),e('DepositRefundClaimed',{requestId:'1',payer:ALICE,assetsRefunded:'20'},b.manager,13,0)];
export const ledger=(b,end=13)=>({version:1,binding:b,chunks:[{from:10,to:11,hash:H(11),events:events(b).filter(x=>x.block<=11)},...(end>=13?[{from:12,to:13,hash:H(13),events:events(b).filter(x=>x.block>=12)}]:[])]});
export function reader(b,{tip=13,down=false,wrong=false,omit=false,balanceWrong=false,headHash}={}){let ev=events(b);return{
 async assertBinding(){if(down)throw Object.assign(Error('offline'),{code:'NETWORK_ERROR'});if(wrong)throw Error('binding mismatch');},
 async block(tag){const n=typeof tag==='string'?tip:tag;return{number:n,hash:headHash&&n===tip?headHash:H(n),timestamp:1000+n};},
 async events(_b,from,to){return ev.filter(x=>x.block>=from&&x.block<=to&&(!omit||x.name!=='DepositInstant'));},
 async snapshot(){return{totalSupply:10n,escrowAssets:0n,escrowShares:0n,managerAssets:25n,managerShares:0n,treasuryAssets:25n,availableLiquidity:25n,treasury:b.manager,nextId:2n,topologyMatches:true,runtimeMatches:true,governanceMatches:true,paused:false,transferPaused:false,fundOpsPaused:false,oraclePaused:false,navUsable:true,custodyFresh:true,registryStatus:2,nav1e18:250n,navEpoch:1n,custodyAssets:25n,assetDecimals:6,shareDecimals:18};},
 async balance(_b,a){return a===ALICE?(balanceWrong?9n:10n):0n;},async request(){return{id:1n,kind:0n,account:BOB,amount:20n,limit:0n,deadline:0n,status:4n,escrowAssets:0n,escrowShares:0n,payer:ALICE,receiver:ZERO};}};}
export const options={tag:'latest',allowLocalLatest:true,chunkSize:2,maxChunks:8,now:1013};
