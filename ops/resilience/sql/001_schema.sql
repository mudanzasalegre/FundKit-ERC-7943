-- Apply ONCE in a dedicated PostgreSQL 16+ database as its trusted schema owner.
-- No automatic migration or mainnet credentials. All functions use a fixed search_path.
BEGIN;
CREATE SCHEMA fundkit_ops;
REVOKE ALL ON SCHEMA fundkit_ops FROM PUBLIC;
CREATE TABLE fundkit_ops.funds (
  fund_key text PRIMARY KEY CHECK (fund_key ~ '^[1-9][0-9]{0,77}:0x[0-9a-f]{64}$'),
  binding text NOT NULL, binding_sha text NOT NULL CHECK (binding_sha ~ '^[0-9a-f]{64}$'),
  ledger_sha text NOT NULL CHECK (ledger_sha ~ '^[0-9a-f]{64}$'),
  revision bigint NOT NULL DEFAULT 0 CHECK (revision >= 0),
  generation bigint NOT NULL DEFAULT 0 CHECK (generation >= 0),
  lease uuid, lease_until timestamptz,
  report jsonb NOT NULL, updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK ((lease IS NULL) = (lease_until IS NULL)),
  CHECK (jsonb_typeof(binding::jsonb) = 'object'),
  CHECK (encode(sha256(convert_to(binding,'UTF8')),'hex') = binding_sha)
);
CREATE TABLE fundkit_ops.checkpoints (
  fund_key text NOT NULL REFERENCES fundkit_ops.funds(fund_key),
  seq integer NOT NULL CHECK (seq BETWEEN 0 AND 4095),
  from_block bigint NOT NULL CHECK (from_block >= 0),
  to_block bigint NOT NULL CHECK (to_block >= from_block AND to_block-from_block < 512),
  block_hash text NOT NULL CHECK (block_hash ~ '^0x[0-9a-f]{64}$'),
  chunk_sha text NOT NULL CHECK (chunk_sha ~ '^[0-9a-f]{64}$'),
  PRIMARY KEY(fund_key,seq), UNIQUE(fund_key,from_block), UNIQUE(fund_key,to_block)
);
CREATE TABLE fundkit_ops.events (
  fund_key text NOT NULL, seq integer NOT NULL,
  block_number bigint NOT NULL CHECK(block_number >= 0),
  log_index bigint NOT NULL CHECK(log_index >= 0),
  transaction_hash text NOT NULL CHECK(transaction_hash ~ '^0x[0-9a-f]{64}$'),
  emitter text NOT NULL CHECK(emitter ~ '^0x[0-9a-f]{40}$'),
  event_name text NOT NULL CHECK(length(event_name) BETWEEN 1 AND 64),
  payload text NOT NULL CHECK (jsonb_typeof(payload::jsonb) = 'object'),
  PRIMARY KEY(fund_key,block_number,log_index),
  FOREIGN KEY(fund_key,seq) REFERENCES fundkit_ops.checkpoints(fund_key,seq) ON DELETE CASCADE
);
CREATE INDEX events_chunk_order ON fundkit_ops.events(fund_key,seq,block_number,log_index);
CREATE INDEX events_transaction ON fundkit_ops.events(fund_key,transaction_hash);
CREATE INDEX events_name_block ON fundkit_ops.events(fund_key,event_name,block_number);
CREATE TABLE fundkit_ops.incidents (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  fund_key text NOT NULL REFERENCES fundkit_ops.funds(fund_key),
  generation bigint NOT NULL, code text NOT NULL CHECK(code ~ '^[A-Z][A-Z0-9_]{0,79}$'),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX incidents_fund_id ON fundkit_ops.incidents(fund_key,id);

CREATE FUNCTION fundkit_ops.not_ready(k text,c text) RETURNS jsonb
LANGUAGE sql VOLATILE SET search_path=pg_catalog,fundkit_ops AS $$
 SELECT jsonb_build_object('schemaVersion',1,'chainId',split_part(k,':',1),'fundId',split_part(k,':',2),
  'generatedAt',to_char(clock_timestamp() AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
  'complete',false,'ready',false,'status','critical','issues',jsonb_build_array(jsonb_build_object('severity','critical','code',c)))
$$;
CREATE FUNCTION fundkit_ops.validate_binding(k text,b text,s text) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog,fundkit_ops AS $$
BEGIN
 IF length(b)>65536 OR (b::jsonb->>'chainId')||':'||(b::jsonb->>'fundId') IS DISTINCT FROM k
    OR encode(sha256(convert_to(b,'UTF8')),'hex') IS DISTINCT FROM s THEN RAISE EXCEPTION 'Invalid binding'; END IF;
END $$;
-- Reconstruct canonical compact JSON from ordered rows. Recheck the full ledger digest in the database.
CREATE FUNCTION fundkit_ops.current_ledger_sha(k text) RETURNS text
LANGUAGE sql VOLATILE SET search_path=pg_catalog,fundkit_ops AS $$
 SELECT encode(sha256(convert_to('{"version":1,"binding":'||f.binding||',"chunks":['||
 COALESCE((SELECT string_agg('{"from":'||c.from_block||',"to":'||c.to_block||',"hash":"'||c.block_hash||'","events":['||
 COALESCE((SELECT string_agg(e.payload,',' ORDER BY e.block_number,e.log_index)
 FROM fundkit_ops.events e WHERE e.fund_key=c.fund_key AND e.seq=c.seq),'')||']}',',' ORDER BY c.seq)
 FROM fundkit_ops.checkpoints c WHERE c.fund_key=f.fund_key),'')||']}','UTF8')),'hex')
 FROM fundkit_ops.funds f WHERE f.fund_key=k
$$;
CREATE FUNCTION fundkit_ops.acquire(k text,b text,s text,blank_sha text,l uuid,ttl integer) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,fundkit_ops AS $$
DECLARE f fundkit_ops.funds%ROWTYPE;
BEGIN
 PERFORM fundkit_ops.validate_binding(k,b,s);
 IF ttl IS NULL OR ttl NOT BETWEEN 5 AND 3600 OR l IS NULL THEN RAISE EXCEPTION 'Invalid lease'; END IF;
 IF blank_sha IS DISTINCT FROM encode(sha256(convert_to('{"version":1,"binding":'||b||',"chunks":[]}','UTF8')),'hex') THEN RAISE EXCEPTION 'Invalid initial ledger digest'; END IF;
 INSERT INTO fundkit_ops.funds(fund_key,binding,binding_sha,ledger_sha,report)
 VALUES(k,b,s,blank_sha,fundkit_ops.not_ready(k,'NOT_INDEXED')) ON CONFLICT(fund_key) DO NOTHING;
 SELECT * INTO STRICT f FROM fundkit_ops.funds WHERE fund_key=k FOR UPDATE;
 IF f.binding_sha<>s OR f.binding<>b THEN RAISE EXCEPTION 'Binding conflict'; END IF;
 IF f.lease IS NOT NULL AND f.lease_until>clock_timestamp() THEN RAISE EXCEPTION 'Active lease'; END IF;
 IF f.lease IS NOT NULL THEN INSERT INTO fundkit_ops.incidents(fund_key,generation,code) VALUES(k,f.generation,'EXPIRED_LEASE'); END IF;
 UPDATE fundkit_ops.funds SET generation=generation+1,lease=l,lease_until=clock_timestamp()+make_interval(secs=>ttl),
 report=fundkit_ops.not_ready(k,'SYNC_IN_PROGRESS'),updated_at=clock_timestamp() WHERE fund_key=k RETURNING * INTO f;
 RETURN json_build_object('generation',f.generation::text,'revision',f.revision::text);
END $$;
CREATE FUNCTION fundkit_ops.renew(k text,g bigint,l uuid,ttl integer) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,fundkit_ops AS $$
BEGIN
 IF ttl IS NULL OR ttl NOT BETWEEN 5 AND 3600 THEN RAISE EXCEPTION 'Invalid lease duration'; END IF;
 UPDATE fundkit_ops.funds SET lease_until=clock_timestamp()+make_interval(secs=>ttl) WHERE fund_key=k AND generation=g AND lease=l AND lease_until>clock_timestamp();
 IF NOT FOUND THEN RAISE EXCEPTION 'Lost lease'; END IF;
 RETURN json_build_object('renewed',true);
END $$;
-- One statement snapshot; no JSONB reordering of event payload or binding, which are hash-bound text.
CREATE FUNCTION fundkit_ops.snapshot(k text) RETURNS json
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,fundkit_ops AS $$
 SELECT json_build_object('binding',f.binding::json,'ledgerSha',f.ledger_sha,'revision',f.revision::text,
 'entries',COALESCE((SELECT json_agg(json_build_object('sha256',c.chunk_sha,'chunk',json_build_object(
 'from',c.from_block,'to',c.to_block,'hash',c.block_hash,'events',COALESCE((SELECT json_agg(e.payload::json ORDER BY e.block_number,e.log_index)
 FROM fundkit_ops.events e WHERE e.fund_key=c.fund_key AND e.seq=c.seq),'[]'::json))) ORDER BY c.seq)
 FROM fundkit_ops.checkpoints c WHERE c.fund_key=f.fund_key),'[]'::json))
 FROM fundkit_ops.funds f WHERE f.fund_key=k
$$;
CREATE FUNCTION fundkit_ops.report(k text,s text) RETURNS json
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,fundkit_ops AS $$
 SELECT f.report::json FROM fundkit_ops.funds f WHERE f.fund_key=k AND f.binding_sha=s
$$;
-- Internal mutation; called only by fenced commit or create-only restore.
CREATE FUNCTION fundkit_ops.replace_suffix(k text,keep integer,suffix json) RETURNS bigint
LANGUAGE plpgsql SET search_path=pg_catalog,fundkit_ops AS $$
DECLARE n integer; expected bigint; entry json; c json; e json; lo bigint; hi bigint; idx bigint; bn bigint;
BEGIN
 IF keep IS NULL OR keep<0 OR keep>4096 OR json_typeof(suffix) IS DISTINCT FROM 'array' OR json_array_length(suffix)+keep>4096 THEN RAISE EXCEPTION 'Invalid suffix'; END IF;
 SELECT count(*) INTO n FROM fundkit_ops.checkpoints WHERE fund_key=k;
 IF keep>n THEN RAISE EXCEPTION 'Missing retained prefix'; END IF;
 DELETE FROM fundkit_ops.checkpoints WHERE fund_key=k AND seq>=keep;
 IF keep=0 THEN SELECT (binding::json->>'start')::bigint INTO STRICT expected FROM fundkit_ops.funds WHERE fund_key=k;
 ELSE SELECT to_block+1 INTO STRICT expected FROM fundkit_ops.checkpoints WHERE fund_key=k AND seq=keep-1; END IF;
 n=keep;
 FOR entry IN SELECT value FROM json_array_elements(suffix) LOOP
  c=entry->'chunk';lo=(c->>'from')::bigint;hi=(c->>'to')::bigint;
  IF encode(sha256(convert_to(c::text,'UTF8')),'hex') IS DISTINCT FROM entry->>'sha256' THEN RAISE EXCEPTION 'Chunk digest mismatch'; END IF;
  IF lo IS DISTINCT FROM expected OR hi IS NULL OR hi<lo OR hi-lo>=512 OR json_typeof(c->'events') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid chunk range'; END IF;
  INSERT INTO fundkit_ops.checkpoints(fund_key,seq,from_block,to_block,block_hash,chunk_sha) VALUES(k,n,lo,hi,c->>'hash',entry->>'sha256');
  FOR e IN SELECT value FROM json_array_elements(c->'events') LOOP
   bn=(e->>'block')::bigint;idx=(e->>'index')::bigint;
   IF bn IS NULL OR bn<lo OR bn>hi OR idx IS NULL THEN RAISE EXCEPTION 'Event outside chunk'; END IF;
   INSERT INTO fundkit_ops.events(fund_key,seq,block_number,log_index,transaction_hash,emitter,event_name,payload)
   VALUES(k,n,bn,idx,e->>'tx',e->>'source',e->>'name',e::text);
  END LOOP;
  expected=hi+1;n=n+1;
 END LOOP;
 IF (SELECT count(*) FROM fundkit_ops.events WHERE fund_key=k)>100000 THEN RAISE EXCEPTION 'Event capacity exceeded'; END IF;
 RETURN expected-1;
END $$;
CREATE FUNCTION fundkit_ops.commit_sync(k text,g bigint,l uuid,old_sha text,new_sha text,keep integer,suffix json,r jsonb) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,fundkit_ops AS $$
DECLARE f fundkit_ops.funds%ROWTYPE; last_block bigint;
BEGIN
 SELECT * INTO STRICT f FROM fundkit_ops.funds WHERE fund_key=k FOR UPDATE;
 IF f.generation IS DISTINCT FROM g OR f.lease IS DISTINCT FROM l OR f.lease_until IS NULL OR f.lease_until<=clock_timestamp() OR f.ledger_sha IS DISTINCT FROM old_sha THEN RAISE EXCEPTION 'Lost lease or stale revision'; END IF;
 IF r->>'chainId' IS DISTINCT FROM split_part(k,':',1) OR r->>'fundId' IS DISTINCT FROM split_part(k,':',2) OR r->>'schemaVersion' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'Report binding mismatch'; END IF;
 last_block=fundkit_ops.replace_suffix(k,keep,suffix);
 IF fundkit_ops.current_ledger_sha(k) IS DISTINCT FROM new_sha THEN RAISE EXCEPTION 'Ledger digest mismatch'; END IF;
 IF (r->>'indexedThrough')::bigint IS DISTINCT FROM last_block THEN RAISE EXCEPTION 'Report checkpoint mismatch'; END IF;
 IF r->>'ready'='true' AND (r->>'complete' IS DISTINCT FROM 'true' OR r->>'status' IS DISTINCT FROM 'ok' OR r->'issues' IS DISTINCT FROM '[]'::jsonb OR (r->'head'->>'number')::bigint IS DISTINCT FROM last_block) THEN RAISE EXCEPTION 'Invalid ready report'; END IF;
 IF r->>'ready'='true' AND (
   (r->'resilience'->>'configured')::int NOT BETWEEN 2 AND 3
   OR (r->'resilience'->>'required')::int IS DISTINCT FROM ((r->'resilience'->>'configured')::int/2+1)
   OR (r->'resilience'->>'available')::int < (r->'resilience'->>'required')::int
   OR (r->'resilience'->>'available')::int > (r->'resilience'->>'configured')::int
   OR (r->'resilience'->>'degraded')::boolean IS DISTINCT FROM ((r->'resilience'->>'available')::int < (r->'resilience'->>'configured')::int)
   OR r->'resilience'->>'policy' IS DISTINCT FROM 'fixed-session-majority-with-no-observed-dissent'
   OR NOT COALESCE(jsonb_typeof(r->'resilience'->'configured')='number' AND jsonb_typeof(r->'resilience'->'available')='number' AND jsonb_typeof(r->'resilience'->'required')='number',false)
 ) THEN RAISE EXCEPTION 'Invalid ready quorum evidence'; END IF;
 IF f.lease_until<=clock_timestamp() THEN RAISE EXCEPTION 'Lease expired during commit'; END IF;
 UPDATE fundkit_ops.funds SET revision=revision+1,ledger_sha=new_sha,report=r,lease=NULL,lease_until=NULL,updated_at=clock_timestamp() WHERE fund_key=k RETURNING * INTO f;
 IF r->>'ready' IS DISTINCT FROM 'true' THEN INSERT INTO fundkit_ops.incidents(fund_key,generation,code) VALUES(k,g,'RECONCILIATION_NOT_READY');
 ELSIF r->'resilience'->>'degraded'='true' THEN INSERT INTO fundkit_ops.incidents(fund_key,generation,code) VALUES(k,g,'RPC_DEGRADED'); END IF;
 RETURN json_build_object('revision',f.revision::text);
END $$;
CREATE FUNCTION fundkit_ops.fail_sync(k text,g bigint,l uuid,c text) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,fundkit_ops AS $$
BEGIN
 IF c NOT IN ('RPC_DISAGREEMENT','RPC_QUORUM_UNAVAILABLE','SYNC_OR_RECONCILIATION_FAILED','BACKUP_REVALIDATION_REQUIRED') THEN RAISE EXCEPTION 'Invalid failure code'; END IF;
 UPDATE fundkit_ops.funds SET report=fundkit_ops.not_ready(k,c),lease=NULL,lease_until=NULL,updated_at=clock_timestamp() WHERE fund_key=k AND generation=g AND lease=l;
 IF NOT FOUND THEN RETURN json_build_object('recorded',false); END IF;
 INSERT INTO fundkit_ops.incidents(fund_key,generation,code) VALUES(k,g,c);
 RETURN json_build_object('recorded',true);
END $$;
CREATE FUNCTION fundkit_ops.restore_new(k text,b text,s text,restored_sha text,suffix json) RETURNS json
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,fundkit_ops AS $$
BEGIN
 PERFORM fundkit_ops.validate_binding(k,b,s);
 -- No upsert. Never overwrite an existing ledger, even if it is empty.
 INSERT INTO fundkit_ops.funds(fund_key,binding,binding_sha,ledger_sha,revision,report) VALUES(k,b,s,restored_sha,1,fundkit_ops.not_ready(k,'RESTORED_REVALIDATION_REQUIRED'));
 PERFORM fundkit_ops.replace_suffix(k,0,suffix);
 IF fundkit_ops.current_ledger_sha(k) IS DISTINCT FROM restored_sha THEN RAISE EXCEPTION 'Restored ledger digest mismatch'; END IF;
 INSERT INTO fundkit_ops.incidents(fund_key,generation,code) VALUES(k,0,'RESTORED_REVALIDATION_REQUIRED');
 RETURN json_build_object('restored',true,'ready',false);
END $$;
CREATE FUNCTION fundkit_ops.incident_history(k text,s text,n integer) RETURNS json
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,fundkit_ops AS $$
 SELECT COALESCE(json_agg(json_build_object('id',i.id::text,'generation',i.generation::text,'code',i.code,'at',i.created_at) ORDER BY i.id DESC),'[]'::json)
 FROM (SELECT inc.* FROM fundkit_ops.incidents inc JOIN fundkit_ops.funds f ON f.fund_key=inc.fund_key WHERE inc.fund_key=k AND f.binding_sha=s ORDER BY inc.id DESC LIMIT GREATEST(1,LEAST(n,100))) i
$$;
REVOKE ALL ON ALL TABLES IN SCHEMA fundkit_ops FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA fundkit_ops FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA fundkit_ops FROM PUBLIC;
COMMIT;
