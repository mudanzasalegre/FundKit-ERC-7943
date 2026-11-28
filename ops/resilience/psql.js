import { spawn } from 'node:child_process';
// Fixed SQL grammar, no shell, no SQL identifiers or raw SQL supplied by users.
export const textSQL = value => {
  if (typeof value !== 'string' || Buffer.byteLength(value) > 68*1024*1024 || value.includes('\0')) throw Error('Invalid SQL text argument');
  return `convert_from(decode('${Buffer.from(value,'utf8').toString('hex')}','hex'),'UTF8')`;
};
export const intSQL = value => {
  const s = String(value);
  if (!/^(0|[1-9][0-9]{0,18})$/.test(s) || BigInt(s)>9223372036854775807n) throw Error('Invalid SQL integer');
  return s;
};
const MAX = 160*1024*1024;
export function createPsql({env=process.env,spawnProcess=spawn,timeoutMs=90000}={}) {
  if (!Number.isSafeInteger(timeoutMs)||timeoutMs<1000||timeoutMs>300000) throw Error('Invalid database timeout');
  const host=env.PGHOST;
  if (typeof host!=='string'||!host||host.includes(',')||host.includes('\n')||host.includes('\r')) throw Error('One explicit PGHOST required');
  const local=host==='127.0.0.1'||host==='localhost'||host==='::1'||host.startsWith('/');
  if(host.startsWith('/')&&env.FUNDKIT_PG_LOCAL_TEST!=='1')throw Error('Use verified TCP TLS outside isolated local testing');
  const ssl=env.PGSSLMODE??'verify-full';
  if (ssl!=='verify-full'&&!(local&&env.FUNDKIT_PG_LOCAL_TEST==='1'&&ssl==='disable')) throw Error('Database TLS verify-full required (isolated local test exception)');
  if (!env.PGUSER||!env.PGDATABASE) throw Error('PGUSER and PGDATABASE required');
  // Prevent libpq interpreting a database name as a connection string with overridden TLS.
  for (const k of ['PGUSER','PGDATABASE']) if(!/^[A-Za-z0-9_][A-Za-z0-9_.-]{0,62}$/.test(env[k])) throw Error('Invalid database identity');
  if (env.PGPORT!==undefined&&(!/^[0-9]{1,5}$/.test(env.PGPORT)||Number(env.PGPORT)<1||Number(env.PGPORT)>65535)) throw Error('Invalid PGPORT');
  if(env.PGPASSWORD||env.PGSERVICE||env.PGOPTIONS||env.PGHOSTADDR) throw Error('Use PGPASSFILE, explicit host and fixed session options');
  const childEnv={PATH:env.PATH??'',LANG:'C.UTF-8',PGHOST:host,PGUSER:env.PGUSER,PGDATABASE:env.PGDATABASE,PGSSLMODE:ssl,PGCONNECT_TIMEOUT:'8',PGCLIENTENCODING:'UTF8',PGOPTIONS:`-c statement_timeout=${Math.max(500,timeoutMs-500)} -c lock_timeout=5000 -c search_path=pg_catalog`,PGAPPNAME:'fundkit-ops'};
  for(const k of ['HOME','SYSTEMROOT','PGPORT','PGPASSFILE','PGSSLROOTCERT','PGSSLCERT','PGSSLKEY']) if(env[k])childEnv[k]=env[k];
  return async function query(sql){
    if(typeof sql!=='string'||Buffer.byteLength(sql)>MAX||!sql.startsWith('SELECT fundkit_ops.'))throw Error('Invalid database command');
    return new Promise((resolve,reject)=>{
      const p=spawnProcess('psql',['-X','-w','-qAt','-v','ON_ERROR_STOP=1'],{env:childEnv,shell:false,windowsHide:true,stdio:['pipe','pipe','pipe']});
      const out=[];let bytes=0,finished=false;
      const done=(err,value)=>{if(finished)return;finished=true;clearTimeout(timer);err?reject(err):resolve(value);};
      const abort=()=>{p.kill('SIGKILL');done(Error('DB_QUERY_FAILED'));};
      const timer=setTimeout(abort,timeoutMs);p.stdout.on('data',chunk=>{bytes+=chunk.length;if(bytes>MAX)return abort();out.push(chunk);});
      p.stderr.resume();p.stdin.on('error',()=>{});p.on('error',()=>done(Error('DB_QUERY_FAILED')));
      p.on('close',code=>{if(code!==0)return done(Error('DB_QUERY_FAILED'));try{const raw=Buffer.concat(out).toString('utf8').trim();done(null,raw===''?null:JSON.parse(raw));}catch{done(Error('DB_INVALID_RESPONSE'));}});
      p.stdin.end(sql+';\n');
    });
  };
}
