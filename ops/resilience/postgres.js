import { randomUUID } from 'node:crypto';
import { LIMITS, digest, hash, blankLedger, replay, amount } from '../ledger.js';
import { textSQL as t,intSQL as i } from './psql.js';
const assert=(ok,msg)=>{if(!ok)throw Error(msg);};
const checkSha=s=>{assert(typeof s==='string'&&/^[0-9a-f]{64}$/.test(s),'Invalid SHA-256');return s;};
const json=value=>{const s=JSON.stringify(value);assert(typeof s==='string'&&Buffer.byteLength(s)<=LIMITS.bytes,'Ledger capacity exceeded');return s;};
export function fundKey(binding){assert(typeof binding.chainId==='string'&&amount(binding.chainId)>0n,'Invalid chain ID');return `${binding.chainId}:${hash(binding.fundId)}`;}
export function verifySnapshot(snapshot,binding){
  assert(snapshot&&Array.isArray(snapshot.entries)&&snapshot.entries.length<=LIMITS.chunks,'Invalid database snapshot');
  assert(digest(snapshot.binding)===digest(binding),'Database manifest binding changed');
  const ledger={version:1,binding:snapshot.binding,chunks:snapshot.entries.map(e=>{assert(checkSha(e.sha256)===digest(e.chunk),'Checkpoint checksum mismatch');return e.chunk;})};
  assert(checkSha(snapshot.ledgerSha)===digest(ledger),'Ledger checksum mismatch');i(snapshot.revision);json(ledger);replay(ledger);return {ledger,ledgerSha:snapshot.ledgerSha,revision:String(snapshot.revision)};
}
export function calculateSuffix(old,next){
  replay(old);replay(next);assert(digest(old.binding)===digest(next.binding),'Changed binding');json(next);
  let keep=0;while(keep<old.chunks.length&&keep<next.chunks.length&&digest(old.chunks[keep])===digest(next.chunks[keep]))keep++;
  return {keep,entries:next.chunks.slice(keep).map(chunk=>({sha256:digest(chunk),chunk}))};
}
export class PostgresLedgerStore {
  constructor(query,binding,{ttl=900}={}){if(typeof query!=='function'||!Number.isSafeInteger(ttl)||ttl<5||ttl>3600)throw Error('Invalid database policy');this.query=query;this.binding=structuredClone(binding);this.key=fundKey(binding);this.ttl=ttl;}
  call(fn,args){return this.query(`SELECT fundkit_ops.${fn}(${args.join(',')})`);}
  async acquire(){const l=randomUUID(),b=json(this.binding);const r=await this.call('acquire',[t(this.key),t(b),t(digest(this.binding)),t(digest(blankLedger(this.binding))),`${t(l)}::uuid`,i(this.ttl)]);i(r.generation);i(r.revision);return{lease:l,generation:r.generation,revision:r.revision};}
  async renew(s){return this.call('renew',[t(this.key),i(s.generation),`${t(s.lease)}::uuid`,i(this.ttl)]);}
  async load(){return verifySnapshot(await this.call('snapshot',[t(this.key)]),this.binding);}
  async commit(s,old,next,report){assert(old.revision===s.revision,'Stale snapshot');assert(old.ledgerSha===digest(old.ledger),'Stale ledger digest');assert(report.chainId===this.binding.chainId&&report.fundId===this.binding.fundId,'Wrong report binding');const {keep,entries}=calculateSuffix(old.ledger,next);const r=await this.call('commit_sync',[t(this.key),i(s.generation),`${t(s.lease)}::uuid`,t(old.ledgerSha),t(digest(next)),i(keep),`${t(json(entries))}::json`,`${t(json(report))}::jsonb`]);i(r.revision);return r;}
  async fail(s,code){return this.call('fail_sync',[t(this.key),i(s.generation),`${t(s.lease)}::uuid`,t(code)]);}
  async readReport(){return this.call('report',[t(this.key),t(digest(this.binding))]);}
  async incidents(limit=30){return this.call('incident_history',[t(this.key),t(digest(this.binding)),i(limit)]);}
  async restore(ledger){assert(digest(ledger.binding)===digest(this.binding),'Backup manifest mismatch');const {entries}=calculateSuffix(blankLedger(this.binding),ledger);return this.call('restore_new',[t(this.key),t(json(this.binding)),t(digest(this.binding)),t(digest(ledger)),`${t(json(entries))}::json`]);}
}
