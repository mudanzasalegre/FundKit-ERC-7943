# FundKit 2.6.0-rc.1 — Audit & Release Engineering

**Integration candidate, not production-approved.** This release changes no production Solidity from commit `3feaf0960d810e53b39c761c63cbc62323f05f9b` (2.5). It addresses the internal audit backlog and makes source/analysis/build evidence reproducible. Independent audit and actual public testnet fund lifecycle remain mandatory.

## 1. Exact-source incremental audit

The 2.1 original archive contained the full Slither JSON, triage and source bytes. The 2.5 static artifact came from [run 46161905715](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46161905715), artifact 15269498864. The original and current 44 source SHA-256 values were independently checked against the corresponding bytes. Only seven source files changed; diffs were read and reviewed.

The full sets were matched first by exact detector ID (139) and then by a unique normalized signature for the 19 remaining old/new IDs: check, impact, confidence and description with only numeric #line references removed. No duplicate pairing, unmatched signature or severity change was accepted. All 158 current entries retain the original evidence/disposition and a new incremental assessment; the changed files are assessed in detail inside reports/slither-triage.json. This is not a new independent full manual audit. The raw analysis archive remains in GitHub artifacts and its SHA-256 is recorded.

| Change | Re-review focus |
|---|---|
| CompliantFundShare | transient guard, fail-closed manager/yield probes, bounded STATICCALL and canonical bool |
| CorporateActions, CustodyVault | transient guard retains exact-transfer and rollback boundaries |
| FundManager | fee recipient may not be cleared with outstanding escrow |
| MultisigGuardian, TimelockController | transient execution guard; consumption, delay, roles and atomic rollback |
| FundKitTypes | default view gas increases only |

Disposition: 85 intentional behaviors, 51 false positives, 22 documented limitations. Two High reentrancy-balance IDs in FundManager were rekeyed; exact debit/credit measurements are guarded and not reused as spendable balance. Read-only callback state, unsupported rebasing/dishonest tokens, trusted governance and external modules are residual risks. Time, batch and gas limits remain. No claim that absence of unmatched findings means absence of other vulnerabilities.

The new gate checks exact production source hashes, exact analysis configuration and pinned analyzer, fresh report digest, complete unique detector set, normalized signatures, confidence, files and evidence paths. Mutation tests verify that altered source, report or classification evidence fails. A successful gate means internal triage matches, not an approval of all risks. Never auto-accept a changed detector or source.

## 2. Symbolic tests

The Z3 mathematical/transition models and 425 differential vectors from 2.3 remain. A separate Halmos 0.3.3 campaign targets actual compiled Math512 through a Solidity harness (zero product, power-of-two exact scaling with full-width intermediate, fee floor at 2500 and 10000 basis points over all uint32 amounts, zero denominator). Normal paths assert successful return rather than ignoring reverts. A concrete Foundry witness tests nonempty domains, and a deliberately false assertion must yield a counterexample. The campaign fails on an absent expected test or inconclusive assertion result. This is a bounded symbolic analysis of selected arithmetic behavior, not proof of all EVM paths, governance, assembly or financial protocol safety. The initial run [46166832913](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46166832913) passed three properties but timed out at 60 seconds for the simultaneous uint32 amount/uint16 fee-rate domain; no counterexample was reported. That original property is retained in `MathSymbolicBroadFee`, explicitly outside the required bounded campaign. It can be explored with `halmos --contract MathSymbolicBroadFee --function check_ --solver-timeout-assertion 300000`. The general arithmetic model and differential vectors remain unchanged; the restricted bytecode checks do not prove the broader domain. Halmos is an isolated development tool; no AGPL code is copied into FundKit.

## 3. Operational review and fix

The 2.5 SQL commit gate already checked the indexed height, ledger digest, generation, lease and quorum. It did not independently require the report head hash or all financial checks to match the committed ledger. A buggy authorized worker could therefore publish inconsistent readiness. Migration 003 adds a database-level trigger binding ready reports to the actual last checkpoint hash, all 12 financial/control booleans, actual event/request counts and finalized tag (local latest exception only). Tests reject wrong hash, missing/false checks and wrong counts atomically and then accept valid reconciliation. Existing DBs must migrate under maintenance; no automatic schema changes. This guard does not validate honest external assets or defend against a malicious DBA.

## 4. Supply chain and release package

- Node 22.23.5 and PostgreSQL image digest are pinned to the observed successful 2.5 CI versions; existing actions are pinned to exact commits. npm uses lockfile integrity and no lifecycle scripts. Python analyzer dependencies are version constrained to the observed installation; Halmos direct version is fixed and actual installed transitive distributions are recorded. Python wheel hashes are not yet enforced, and GitHub runner image is not an immutable disk image.
- The release workflow checks the complete Git-tracked file set, SHA-256, regular paths, absence of credential/generated paths, dependency source/lock policy, and clean HEAD. It produces an unsigned deterministic source ZIP (fixed order, timestamp, storage compression), SHA256SUMS and CycloneDX 1.5 declared inventory (npm all-platform lock, vendored forge-std and pinned analysis/build tools). It is not an exhaustive installed-runtime dependency graph or license certification.
- Foundry distribution and Solidity Linux executable are compared to pinned SHA-256. Two clean compiler invocations compare production creation/runtime bytecode, ABI, immutable references, metadata and settings. Record actual versions and fingerprints; npm audit and installed tree are separate evidence. This is same-toolchain repeatability, not proof of compiler correctness or cross-platform reproducibility.
- Artifacts are tied to the Git commit and CI run; provenance is unsigned, not a signed SLSA attestation. No release tag, npm publication, mainnet transaction or independent auditor approval is generated automatically.

## 5. Operator commands

```bash
npm ci --ignore-scripts
npm run test:release
npm run release:check
npm run release:bundle
forge build
npm test
npm run test:glamsterdam
```

Use the dedicated workflows for symbolic, static analysis, PostgreSQL integration, repeated build and public read-only Sepolia preflight. Check the exact commit and every job conclusion; artifact existence alone does not mean tests passed. See SECURITY.md, INSTITUTIONAL_TESTNET.md and OPERATIONAL_RESILIENCE.md.

## 6. Remaining release gates

Fresh CI on the candidate, independent audit and remediation closure, real Sepolia lifecycle with operator-controlled test wallets and test-only asset, independent RPC and infrastructure review, representative database load and full disaster recovery rehearsal, legal/product suitability and explicit production governance approval. The SQL service remains bounded and the external attestation and legal asset risks remain. No user keys or money are required to reproduce the local release checks.
