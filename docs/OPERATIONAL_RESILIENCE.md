# FundKit 2.5.0-rc.1 — Operational Security & Resilience

Testnet candidate; no production approval. Contract sources are unchanged from 2.4. This is a separate operational service that **never signs, broadcasts, changes custody, compensates balances, or pauses contracts**. The historical Solidity static review is unresolved.

## Threat model and architecture

- Each fund uses the exact original reviewed creation manifest (chain ID, fund ID, creation receipt, runtime hashes). Two or three explicitly configured RPCs must agree on creation binding, common canonical head, ordered logs, snapshot, each holder and request. Finalized blocks only; latest is permitted solely on isolated local chain 31337 with explicit opt-in. No switch to a weaker finality.
- Majority required (2 of 3 or 2 of 2) at session start. Only recognized transport failures may remove a provider initially. Any observed valid contradictory response or semantic error aborts rather than being outvoted. Cohort fixed until next scan; a subsequent transport failure aborts. Different hostnames do not establish independence: use independent operators/clients. Agreement is not a cryptographic proof, and a colluding majority or shared upstream can deceive this service.
- PostgreSQL 16+ holds funds, ordered checkpoints, normalized event rows and append-only incident records. Primary keys prevent duplicate logs; indexes support transaction/event queries. Worker reads the complete bounded ledger, checks digests/replays accounting, and writes only changed suffix rows. One transaction validates the generation, lease expiry, prior digest, suffix, reconstructed canonical SHA-256 and report. A green report is invalidated before RPC reads. An expired worker cannot renew/commit or modify a successor. Database disconnect can leave outcome uncertain: inspect committed report/revision before retry.
- Roles are separate SQL capabilities (worker, reader, backup, restore); no direct table DML for these roles. SECURITY DEFINER functions use fixed search_path, public execution revoked. Roles are database-wide, not tenant ACLs: isolate unrelated institutions in separate databases. Trusted DBA and worker remain part of the trust boundary. Do not use the database owner as a runtime identity.
- PostgreSQL transport uses psql with fixed commands, text encoded as hex, no shell/connection string/secret arguments, finite statement/connect/lock timeouts. Use a protected PGPASSFILE or certificate authentication; remote TLS verify-full required. Loopback plaintext is allowed only for explicit isolated tests. No new npm dependencies.
- Read-only API requires bearer authentication except liveness. Readiness is 503 on DB failure, stale/pending/mismatched report. Prometheus emits RPC availability/degraded gauges. /v1/incidents gives last 50 incident codes for the configured binding. A degraded 2-of-3 valid session may be ready, but must alert on degraded status. No automatic on-chain actions.
- This is indexed persistence, not yet unbounded institutional throughput: prior limits remain (4096 chunks, 100000 events, 10000 addresses/requests, 64 MiB ledger). Full replay and per-address RPC reads can be expensive. Lease durations, query timeouts, storage size and recovery objectives must be measured with representative load; no SLA/RPO/RTO is claimed.

## Database setup (DBA, not automated on a live database)

Create a dedicated UTF-8 database and four LOGIN NOINHERIT roles named fundkit_worker, fundkit_reader, fundkit_backup, fundkit_restore. Use independent credentials and a separate trusted schema-owner role. Restrict database CONNECT and network access, and enable TLS with certificate validation. Run the migrations once as owner:

```bash
psql -X -w -v ON_ERROR_STOP=1 -f ops/resilience/sql/001_schema.sql
psql -X -w -v ON_ERROR_STOP=1 -f ops/resilience/sql/002_grants.sql
psql -X -w -v ON_ERROR_STOP=1 -f ops/resilience/sql/003_ready_guard.sql
```

Use PostgreSQL environment PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSFILE, PGSSLROOTCERT and PGSSLMODE=verify-full. Restrict passfile permissions (0600 POSIX), keep outside repo. Do not place credentials in arguments, Git, reports or shell history. The local JSON mode remains for legacy demo use; choose the new resilience CLI explicitly.

## Operate

Install Node 22+, PostgreSQL client, existing pinned Foundry. Install npm ci and compile the existing kit. Set FUNDKIT_RPC_URLS to a JSON array of 2 or 3 independent HTTPS RPC URLs, FUNDKIT_DB_LEASE_SECONDS (default 900), FUNDKIT_DB_TIMEOUT_MS (default 90000) and FUNDKIT_OPS_INTERVAL_SECONDS (default 30). Use a worker role for sync/watch and reader role for serve. Examples:

```bash
npm run test:resilience
npm run resilience:sync -- /private/deployment.json
npm run resilience:watch -- /private/deployment.json
npm run resilience:serve -- /private/deployment.json
```

Set FUNDKIT_OPS_TOKEN to a random 32+ character secret in the service's private environment. Serve listens on loopback only. Use separate service identities; deploy behind authenticated TLS if remote access is required. GET /healthz, /readyz, /v1/operations, /v1/incidents, /metrics. Monitor fundkit_ready=0, fundkit_rpc_degraded=1 and stale report. A sync exit 2 means a reconciled but not-ready report; exit 1 means an execution failure. Never use green status alone to authorize money movement.

## Recovery ceremony

1. Incident: record block/receipt hashes, deployment manifest, database revision, and incident codes; stop affected downstream automation. Escalate to authorized governance if pausing is appropriate. No auto-compensation.
2. For transport outage or dissent, compare independent providers, check chain and finality, do not change manifest to suppress a conflict. On finalized reorg, preserve evidence and perform separately approved re-onboarding/rebuild.
3. Backup with fundkit_backup identity: npm run resilience:backup -- /private/deployment.json /private/backups/ledger.json. Backup is create-only and prints SHA-256 and revision. Keep the trusted hash independently, encrypt backups at rest, restrict access, copy offsite; the JSON contains linkable addresses and is not signed.
4. Restore into a new empty database with all three current migrations (001, 002 and 003) applied and fundkit_restore identity. Set FUNDKIT_EXPECT_BACKUP_SHA256 to the independently recorded hash. npm run resilience:restore -- /private/deployment.json /private/backups/ledger.json. Restore verifies raw hash, original binding, replay and SQL digest, refuses existing fund, and **cannot restore readiness**.
5. Re-run worker reconciliation against independent RPCs. Inspect the restored report and compare the old ledger/receipts before traffic cutover. Run incident drills regularly. Logical ledger export excludes incident history, credentials and database metadata. For full disaster recovery DBA must separately maintain encrypted PostgreSQL backups (pg_dump/base backups and WAL/PITR), retention, offsite copies and tested recovery. Not a claim of automated HA database failover.

## Verification

npm run test:resilience is dependency-free unit/fault injection; npm run test:postgres requires the explicit isolated local test database pair and separate roles (see .github/workflows/resilience.yml). Never point it at a real database. The workflow tests database transactions and grants, exclusive/expired leases, failure recovery, backup/restore, and a real local Amsterdam FundKit lifecycle through PostgreSQL. Local Anvil smoke uses two readers of one node to test consistency plumbing, not independent-node deployment. The unchanged Solidity/SMT/fork matrix and mandatory static review remain separate checks. Public Sepolia preflight remains read-only. No funded public wallets, production deployment, independent security audit, or performance certification supplied.

## 2.6 migration

Apply 003 once to an existing 2.5 database as schema owner during an approved maintenance window. Stop workers and wait for active leases. Migration refuses active writers, fences expired generations and invalidates previous readiness while retaining ledger history/revision. Re-run reconciliation before restoring operational readiness. The trigger binds a ready report to the persisted head hash, all twelve true financial checks and actual event/request counts. This is defense in depth against inconsistent report construction; it cannot prove that a trusted worker or RPC is truthful.
