-- DBA must create four separate LOGIN roles (NOINHERIT, no schema-owner privileges) first.
BEGIN;
GRANT USAGE ON SCHEMA fundkit_ops TO fundkit_worker,fundkit_reader,fundkit_backup,fundkit_restore;
GRANT EXECUTE ON FUNCTION fundkit_ops.acquire(text,text,text,text,uuid,integer),fundkit_ops.renew(text,bigint,uuid,integer),fundkit_ops.snapshot(text),fundkit_ops.commit_sync(text,bigint,uuid,text,text,integer,json,jsonb),fundkit_ops.fail_sync(text,bigint,uuid,text) TO fundkit_worker;
GRANT EXECUTE ON FUNCTION fundkit_ops.report(text,text),fundkit_ops.incident_history(text,text,integer) TO fundkit_reader;
GRANT EXECUTE ON FUNCTION fundkit_ops.snapshot(text) TO fundkit_backup;
GRANT EXECUTE ON FUNCTION fundkit_ops.restore_new(text,text,text,text,json) TO fundkit_restore;
COMMIT;
