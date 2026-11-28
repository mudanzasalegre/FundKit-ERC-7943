# Public Validation & Audit Candidate

**Current source: `main`, package version `3.0.0-rc.3`.** This guide originated in rc.1. Follow [EVIDENCE_CLOSURE.md](EVIDENCE_CLOSURE.md) for the current artifact collector and compositional proof requirements. Historical proof behavior is labeled below; it is not the current CI verdict.

No mainnet, no production approval, no automatic broadcast. Production contracts are unchanged from 2.7. The new engineering controls deliberately distinguish a candidate source tree, successful CI, public testnet evidence and independent audit.

## 1. Exact-source CI evidence

Fetch `main` and check out the exact reviewed 40-character commit. Record `git rev-parse HEAD` and compare it with the packet's `sourceCommit`; use that commit directly when reproducing earlier evidence. Run npm run test:candidate, then npm run candidate:ci -- /private/ci-gates.json. The destination must not exist. A read-only GH_TOKEN may be required for a private repository or rate limits. The checker runs the existing release manifest and dependency policy before and after querying GitHub. It checks the newest push or workflow_dispatch run for each required workflow (not pull_request, whose default checkout may be a synthetic merge commit), exact commit/repository, required job set, completed success and nonexpired artifact IDs/digests. The attempt-specific job endpoint is authoritative even when individual job objects omit run_attempt. Reruns are conservatively rejected because run-scoped artifacts do not establish attempt provenance; dispatch a fresh run. The resulting report is not signed and proves neither artifact contents nor independent authorship. An auditor must download the reported artifacts from GitHub, verify their digests, inspect the actual logs and reproduce the tests. A failed, skipped, pending or missing run is not accepted.

## 2. Public read-only replay

Complete the staged test-asset ceremony in INSTITUTIONAL_VALIDATION.md with funded, operator-owned Sepolia wallets and real timelock delays. Independently review the final deployment manifest and journal. Set FUNDKIT_EXPECT_MANIFEST_SHA256 and FUNDKIT_EXPECT_JOURNAL_SHA256 to their exact lowercase SHA-256 values; set FUNDKIT_RPC_URLS to two or three distinct HTTPS Sepolia endpoints. Never commit API credentials, keystores, signed attestations or private operator evidence. Rebuild using the pinned toolchain: npm ci --ignore-scripts; forge build --force; npm run build:abis. Ensure tracked files remain unchanged. Run npm run validation:public-audit -- /private/manifest.json /private/journal.json /private/public-evidence.json.

The command is read-only. It verifies the fourteen templates/clones, test asset, required receipts, distinct guardian approvals, timelock batches and complete financial reconciliation using all configured RPCs. It binds the replay to the source commit/tree and release manifest hash and the reviewed deployment manifest/journal hashes. It will not overwrite a previous report. Availability, freshness, artifact integrity and journal content must all hold. Run `npm run ops:preflight` separately for the observed Sepolia gas-pricing fingerprint; neither command establishes full fork certification. Re-run on an auditor-controlled clean machine with independently rebuilt artifacts. The report cannot establish independent physical RPC operators, legal custody, independent audit or production readiness. A public lifecycle still requires actual public receipts; never synthesize them.

## 3. Historical rc.1 formal campaign

The following describes the rc.1 campaign before the rc.2 and rc.3 compositional changes. Current required bytecode properties and integer lemmas are defined in [EVIDENCE_CLOSURE.md](EVIDENCE_CLOSURE.md). Preserve historical timeouts as inconclusive results.

At rc.1, the existing required bounded symbolic harness and negative control remained unchanged. The previously timed-out wider fee case gained an additional, mandatory separate CI job, with a 600-second assertion budget and 900-second process limit. The exact domain is uint32 assets and uint16 bps constrained to 0–10000. Unknown, timeout, missing results and failure block the job; the historical differential vectors and SMT obligations are separate. Even a successful bounded proof is not a proof of the entire Solidity protocol.

## 4. Audit handoff and unresolved risk

Supply the exact release ZIP/SBOM/build fingerprints, GitHub run evidence, actual public manifest/journal/replay evidence, formal logs (including failures), Slither review, independent RPC and infrastructure recovery evidence, custody/valuation documentation and governance key-management policy. Record findings, remediation commits, retests, auditor identity and an explicit scope of review outside this repository. Do not treat a hash, CI success or an operator-created report as an independent audit opinion. Legal, production custody, HA/PITR, key governance and an independently signed production authorization remain separate prerequisites. The kit does not authorize promotion to mainnet.

## 5. Release checklist

- [ ] Exact commit candidate gate succeeds.
- [ ] Broad fee symbolic job succeeds; documented limitations reviewed.
- [ ] Operator-owned Sepolia test lifecycle reverified by an independent reader.
- [ ] Audit and remediation reviewed by independent auditors.
- [ ] Target infrastructure, legal custody, and governance validated.
- [ ] Separate signed production authorization.

Evaluate these items for each exact source commit and deployment under review. An earlier successful CI run or local rehearsal does not close a new review automatically.
