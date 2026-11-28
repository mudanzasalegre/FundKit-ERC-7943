-- Upgrade 2.5 -> 2.6. Apply once as trusted schema owner during an approved maintenance window.
-- Stops stale/malformed readiness from being published even by a buggy worker.
BEGIN;
LOCK TABLE fundkit_ops.funds IN ACCESS EXCLUSIVE MODE;
DO $$
BEGIN
 IF EXISTS(SELECT 1 FROM fundkit_ops.funds WHERE lease IS NOT NULL AND lease_until>clock_timestamp()) THEN
  RAISE EXCEPTION 'Stop workers and wait for live leases before migration';
 END IF;
END $$;
CREATE FUNCTION fundkit_ops.enforce_ready_report() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,fundkit_ops AS $$
DECLARE r jsonb := NEW.report; c fundkit_ops.checkpoints%ROWTYPE; n_events bigint; n_requests bigint;
BEGIN
 IF jsonb_typeof(r->'ready') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'Ready flag must be boolean'; END IF;
 IF r->'ready' = 'false'::jsonb THEN RETURN NEW; END IF;
 IF r->'complete' IS DISTINCT FROM 'true'::jsonb OR r->>'status' IS DISTINCT FROM 'ok'
    OR r->'issues' IS DISTINCT FROM '[]'::jsonb OR NEW.lease IS NOT NULL
    OR r->>'schemaVersion' IS DISTINCT FROM '1'
    OR r->>'chainId' IS DISTINCT FROM split_part(NEW.fund_key,':',1)
    OR r->>'fundId' IS DISTINCT FROM split_part(NEW.fund_key,':',2)
    OR NOT COALESCE(r->>'tag'='finalized' OR (split_part(NEW.fund_key,':',1)='31337' AND r->>'tag'='latest'),false)
    OR r->'checks' IS DISTINCT FROM '{
      "SUPPLY_MATCH":true,"ASSET_ESCROW_MATCH":true,"SHARE_ESCROW_MATCH":true,
      "ASSET_RESERVE_COVERED":true,"SHARE_RESERVE_COVERED":true,
      "AVAILABLE_LIQUIDITY_MATCH":true,"QUEUE_COUNT_MATCH":true,
      "TOPOLOGY_MATCH":true,"RUNTIME_MATCH":true,"GOVERNANCE_OWNER_MATCH":true,
      "HOLDER_BALANCES_MATCH":true,"REQUESTS_MATCH":true
    }'::jsonb THEN RAISE EXCEPTION 'Incomplete or inconsistent ready report'; END IF;
 SELECT * INTO STRICT c FROM fundkit_ops.checkpoints WHERE fund_key=NEW.fund_key ORDER BY seq DESC LIMIT 1;
 IF (r->>'indexedThrough')::bigint IS DISTINCT FROM c.to_block
    OR (r->'head'->>'number')::bigint IS DISTINCT FROM c.to_block
    OR r->'head'->>'hash' IS DISTINCT FROM c.block_hash THEN
  RAISE EXCEPTION 'Report canonical block mismatch';
 END IF;
 SELECT count(*) INTO n_events FROM fundkit_ops.events WHERE fund_key=NEW.fund_key;
 SELECT count(*) INTO n_requests FROM fundkit_ops.events WHERE fund_key=NEW.fund_key
   AND event_name IN ('DepositRequested','RedeemRequested');
 IF (r->'counts'->>'events')::bigint IS DISTINCT FROM n_events
    OR (r->'counts'->>'requests')::bigint IS DISTINCT FROM n_requests THEN
  RAISE EXCEPTION 'Report event/request count mismatch';
 END IF;
 RETURN NEW;
END $$;
REVOKE EXECUTE ON FUNCTION fundkit_ops.enforce_ready_report() FROM PUBLIC;
CREATE TRIGGER enforce_ready_report BEFORE INSERT OR UPDATE OF report ON fundkit_ops.funds
 FOR EACH ROW EXECUTE FUNCTION fundkit_ops.enforce_ready_report();
-- Old readiness is intentionally invalidated; ledger history and revision remain intact.
UPDATE fundkit_ops.funds SET generation=generation+1,lease=NULL,lease_until=NULL,
 report=fundkit_ops.not_ready(fund_key,'SCHEMA_REVALIDATION_REQUIRED'),updated_at=clock_timestamp();
INSERT INTO fundkit_ops.incidents(fund_key,generation,code)
 SELECT fund_key,generation,'SCHEMA_REVALIDATION_REQUIRED' FROM fundkit_ops.funds;
COMMIT;
