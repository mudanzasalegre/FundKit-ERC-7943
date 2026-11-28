import { createServer } from 'node:http';
import { createHash,timingSafeEqual } from 'node:crypto';
import { readBoundedJSON } from './store.js';
const sha=s=>createHash('sha256').update(s).digest();
export function createOperationsServer({reportPath,reportReader,incidentReader,token,maxAgeSeconds=300,clock=Date.now,maxActive=16}){
 if(typeof token!=='string'||token.length<32||token.length>256||!/^[\x21-\x7e]+$/.test(token))throw Error('Set a strong FUNDKIT_OPS_TOKEN (32–256 visible characters)');
 if(!Number.isSafeInteger(maxAgeSeconds)||maxAgeSeconds<1||!Number.isSafeInteger(maxActive)||maxActive<1||maxActive>64)throw Error('Invalid server bounds');
 if(reportReader!==undefined&&typeof reportReader!=='function')throw Error('Invalid report reader');
 if(incidentReader!==undefined&&typeof incidentReader!=='function')throw Error('Invalid incident reader');
 const readReport=reportReader??(()=>readBoundedJSON(reportPath));
 const expected=sha('Bearer '+token);let active=0;
 const server=createServer(async(req,res)=>{
  const send=(status,body,type='application/json; charset=utf-8')=>{res.writeHead(status,{'content-type':type,'cache-control':'no-store','x-content-type-options':'nosniff','content-security-policy':"default-src 'none'",'connection':'close'});res.end(type.startsWith('application/json')?JSON.stringify(body):body);};
  if(req.method!=='GET'||req.headers['transfer-encoding']||Number(req.headers['content-length']??0)>0)return send(405,{error:'read_only'});
  if(req.url==='/healthz')return send(200,{status:'alive'});
  if(typeof req.headers.authorization!=='string'||!timingSafeEqual(sha(req.headers.authorization),expected))return send(401,{error:'unauthorized'});
  if(!['/readyz','/v1/operations','/metrics',...(incidentReader?['/v1/incidents']:[])].includes(req.url))return send(404,{error:'not_found'});
  if(active>=maxActive)return send(503,{error:'busy'});active++;
  try{if(req.url==='/v1/incidents'){const incidents=await incidentReader();if(!Array.isArray(incidents)||incidents.length>100)throw Error('Invalid incidents');return send(200,{incidents});}
   let report;try{report=await readReport();if(!report||typeof report!=='object')throw Error('Missing report');}catch{return send(503,{ready:false,status:'unavailable'});}
   const age=(clock()-Date.parse(report.generatedAt))/1000;const fresh=Number.isFinite(age)&&age>=-5&&age<=maxAgeSeconds;const ready=report.schemaVersion===1&&report.ready===true&&report.complete===true&&report.status==='ok'&&Array.isArray(report.issues)&&report.issues.length===0&&fresh;
   if(req.url==='/readyz')return send(ready?200:503,{ready,status:fresh?report.status:'stale'});
   if(req.url==='/metrics'){const count=x=>Number.isSafeInteger(x)&&x>=0?x:0;return send(200,`# TYPE fundkit_ready gauge\nfundkit_ready ${ready?1:0}\n# TYPE fundkit_report_fresh gauge\nfundkit_report_fresh ${fresh?1:0}\n# TYPE fundkit_indexed_block gauge\nfundkit_indexed_block ${count(report.indexedThrough)}\n# TYPE fundkit_open_requests gauge\nfundkit_open_requests ${count(report.requests?.open)}\n# TYPE fundkit_pending_refunds gauge\nfundkit_pending_refunds ${count(report.requests?.canceledAwaitingRefund)+count(report.requests?.expiredAwaitingRefund)}\n# TYPE fundkit_rpc_configured gauge\nfundkit_rpc_configured ${count(report.resilience?.configured)}\n# TYPE fundkit_rpc_available gauge\nfundkit_rpc_available ${count(report.resilience?.available)}\n# TYPE fundkit_rpc_degraded gauge\nfundkit_rpc_degraded ${report.resilience?.degraded===true?1:0}\n`,'text/plain; version=0.0.4; charset=utf-8');}
   return send(ready?200:503,{...report,ready,fresh});
  }catch{return send(503,{ready:false,status:'unavailable'});}finally{active--;}
 });server.requestTimeout=10000;server.headersTimeout=5000;server.maxHeadersCount=32;server.maxConnections=64;return server;
}
export async function serveOperations({port,...options}){const server=createOperationsServer(options);await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(port,'127.0.0.1',resolve);});console.log(`Read-only FundKit operations API on http://127.0.0.1:${port}`);return server;}
