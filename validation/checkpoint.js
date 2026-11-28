// Independent checkpoint selection: no state writes, no historical readiness claim.
const validHash=h=>typeof h==='string'&&/^0x[0-9a-f]{64}$/.test(h);
const validNumber=n=>Number.isSafeInteger(n)&&n>=0;
const require=(ok,message)=>{if(!ok)throw Error(message);};
export function parseCheckpoint(args){
 if(args.length===0)return undefined;
 require(args.length===3&&args[0]==='--checkpoint'&&/^(0|[1-9][0-9]*)$/.test(args[1]),'Expected --checkpoint NUMBER HASH');
 const number=Number(args[1]),hash=args[2];
 require(validNumber(number)&&validHash(hash),'Invalid checkpoint');
 return {number,hash};
}
export async function selectCheckpoint(quorum,{checkpoint,start,now=Math.floor(Date.now()/1000)}){
 require(validNumber(now)&&validNumber(start),'Invalid checkpoint context');
 const finalized=await quorum.block('finalized');
 require(validNumber(finalized.number)&&validHash(finalized.hash)&&validNumber(finalized.timestamp)&&finalized.timestamp<=now+60&&now-finalized.timestamp<=2400&&finalized.number>=start,'Invalid or stale current finalized block');
 if(checkpoint===undefined)return {head:finalized,finalized,at:now,historical:false};
 require(validNumber(checkpoint.number)&&validHash(checkpoint.hash)&&checkpoint.number>=start&&checkpoint.number<=finalized.number,'Checkpoint outside finalized fund history');
 const head=await quorum.block(checkpoint.number);
 require(head.number===checkpoint.number&&head.hash===checkpoint.hash&&validNumber(head.timestamp)&&head.timestamp<=finalized.timestamp,'Checkpoint hash or timestamp mismatch');
 return {head,finalized,at:head.timestamp,historical:true};
}
