# FundKit 2.4.0-rc.1 — Institutional Testnet & Operations

Testnet operating layer, not production approval. No new Solidity storage layout, no automatic signing, no real assets or offering. The 2.3 security triage is unresolved. Previous contract limitations remain.

## Architecture and financial evidence

- Start from a reviewed original single-fund deployment manifest, with fundCreation, creation receipt and runtime hashes. Verify chain ID, canonical creation block, successful factory receipt and matching registry event. Pin the registered share, manager, queue, oracle and governance addresses. Reject manager/queue migrations; re-onboarding requires separately reviewed history.
- Read finalized blocks by default. Safe is optional; latest is explicitly limited to local chain 31337. Scan bounded ranges, order events by block/log index, validate emitter and canonical hashes, reject duplicate/incomplete transitions, correlate mint/burn and manager operations by transaction. A finalized checkpoint conflict fails closed; safe/local replay removes orphaned chunks and reconstructs state. A single RPC cannot prove absence of selective log omission or dishonesty; use a trusted archive node and independent reconciliation before production.
- Reconcile share supply, observed holder balances, each queue ID, account, type, amount, deadline, status and reserve, aggregate escrow, actual manager cash/share balances, liquidity formula, code hashes and ownership. A canceled/expired request stays reserved until claimed. Event-derived financial totals are not a bank ledger or legal custody proof; NAV and custody values are attestations. Periodic fees and cash-flow totals use selected logs, not every settlement-asset movement.
- Persist a checksum-bound ledger in private local JSON using exclusive writer lock, fsync and atomic rename. Mark the previous report not-ready before scanning. Checksums detect accidental corruption, not malicious edits. Use a private local volume, one operator per state directory, no shared/network filesystem. Capacity: 4,096 chunks, 100,000 events, 10,000 addresses, 10,000 requests and 64 MiB files. This is deliberately bounded testnet storage, not a scalable production database.
- Expose an aggregate JSON report and Prometheus metrics through a separate read-only loopback HTTP service, bearer token required except liveness. Readiness fails for stale reports, mismatches, backlog, NAV/custody issues, pause, pending refunds, reorg and non-active registry status. No auto-pause or transactions. Treat private ledger addresses as linkable data; never publish the ledger, keystores or RPC URL.

## Sepolia ceremony (operator-controlled)

1. Review exact commit and CI, keep static-review gate visible. Use Sepolia-only wallets, separate NAV/custody/identity/guardian/fee roles, dedicated encrypted deployer keystore, faucet test ETH, and an explicitly test-only settlement asset. Verify code and decimals independently; no key or funded address is supplied.
2. Install Node 22+, pinned Foundry and Python. Run npm ci, forge build, npm run build:abis, npm test, npm run test:ops. Copy config/deployment.sepolia.example.json outside the repo and fill actual testnet addresses and unique salt. Placeholders are not deployment configuration.
3. Set FUNDKIT_RPC_URL to trusted Sepolia HTTPS RPC and run npm run ops:preflight -- /path/config.json. If estimation requires a funded sender, set FUNDKIT_PROBE_FROM to your testnet address; no key needed. FUNDKIT_PREFLIGHT_FINALITY_ONLY=1 explicitly omits gas verification and cannot be called full preflight.
4. Validate configuration using npm run deploy -- /path/config.json (no writes). Only after human approval, set FUNDKIT_KEYSTORE_PASSWORD privately and FUNDKIT_RECEIPT_FINALITY=finalized. Run npm run deploy -- /path/config.json --broadcast --keystore /private/testnet.keystore --out /private/deployment.json. Existing candidate CLI restricts signing to local/test chains. Fund is created paused. Interrupted deployment must be reconciled against receipts/checkpoints before retry; no blind retry.
5. Submit test NAV/custody/identity attestations with existing tools. Use independent guardian approvals and wait real timelock; no time travel on Sepolia. Confirm registration, then small test deposits/redemptions, queued settlement and refunds. Follow docs/SDK_API_DEPLOYMENT.md and config/activation.example.json. Independent audit and updated Slither triage remain mandatory before production.
6. Use a private FUNDKIT_OPS_DIR per original manifest. Run npm run ops:sync -- /private/deployment.json until caught up; exit 2 means report not-ready, exit 1 failure. Run npm run ops:watch -- /private/deployment.json in an operator-managed service, and npm run ops:serve with the same directory and a random 32+ character FUNDKIT_OPS_TOKEN. Default port 8787, loopback only. Query /readyz, /v1/operations, /metrics with bearer authorization. /healthz is process liveness only. Keep credentials out of history and logs. Do not expose this server directly to the internet.

## Incident runbook

| Signal | Operator action |
|---|---|
| SYNC_OR_RECONCILIATION_FAILED / stale report | Stop downstream processing; inspect node, chain and manifest; compare independent RPC. |
| SUPPLY_MATCH, HOLDER_BALANCES_MATCH, *_ESCROW_MATCH, REQUESTS_MATCH or reserve coverage mismatch | Preserve ledger, report, block hashes and receipts; independently reconcile. Escalate to authorized guardian for manual pause; never auto-compensate. |
| TOPOLOGY_MATCH, RUNTIME_MATCH, GOVERNANCE_OWNER_MATCH | Block operational approval, verify governance execution and bytecode, re-onboard reviewed history if needed. |
| NAV_UNUSABLE, CUSTODY_STALE | Suspend new operational processing and obtain fresh signed test reports. Never fabricate valuation. |
| REFUNDS_PENDING | Review canceled/expired requests, notify authorized operator; original payer/owner claims under existing rules. |
| Finalized reorg / conflicting manifest | Preserve evidence, compare independent clients, manual incident approval and history rebuild. Never discard finalized checkpoints silently. |
| Stale lock / corrupt file | Confirm no active writer, back up evidence, record incident. Remove lock only after confirming writer stopped. Rebuild in new directory from original manifest and compare before replacing. |

## Validation

The operations unit suite exercises replay, reserves, missing/duplicate events, reorg, corruption, locks, authentication, stale reports and mocked Sepolia. Three-fork smoke integrates actual Anvil operations, local reorg, canceled reserve/refund and HTTP checks. The separate Sepolia read-only workflow contacts public RPC without credentials or broadcasts. A successful network preflight is not a successful public fund deployment. Complete the public lifecycle only with operator-provided testnet keys/asset and actual transaction evidence. The static security gate remains open; no production certification is implied.
