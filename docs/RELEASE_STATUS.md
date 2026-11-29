# FundKit release status

## Current main: 3.0.0-rc.9 — Cross-Module Security & Fault Injection (internal)

**Engineering candidate; production approval remains false.** `main` is the canonical development branch. The deployment-dependent rc.4 and rc.5 milestones are deferred, not completed. The verified rc.6 baseline is the exact main commit d38455190ac68a0a5edef4e2b80a21bc29e68c5d; its five workflows passed. rc.7 preserves all production Solidity and adds economic stress tests, indicative reconciliation diagnostics, SDK quotient validation and a source-bound targeted mutation campaign. The verified rc.7 baseline is 9d4548c198a2f6a938a7349d7393d5c12b893129 ([packet run](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46180119271)). The subsequent extension adds governance mutation witnesses, stricter economic log validation and indicative redemption stress bounds without changing production Solidity. The final rc.7 baseline 560e415599d3fa57973caf227e7e1264bb397f45 passed all five workflows ([verified packet](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46205022473)) and all nine targeted mutants. rc.8 adds the independent stateful ledger, governance sequences, 20 additional SMT obligations/controls, three symbolic families and two mutation witnesses. The verified rc.8 baseline is bd439ad14e975414f81f78fe8c35a0d8db06f28f ([verified packet](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46208284469)), with all five workflows passed. rc.9 adds external-treasury cross-module fault injection, eight additional model obligations/controls, two bounded bytecode families and four targeted mutation witnesses. See [CROSS_MODULE_SECURITY.md](CROSS_MODULE_SECURITY.md). The new commit requires its own complete CI and verified packet. See [PROTOCOL_INVARIANTS.md](PROTOCOL_INVARIANTS.md). See [ECONOMIC_SECURITY_REVIEW.md](ECONOMIC_SECURITY_REVIEW.md). See [FINAL_SECURITY_HARDENING.md](FINAL_SECURITY_HARDENING.md). No external auditor is engaged and no public chain transaction is required by this iteration.

Every source commit must pass the four required exact-commit `push` or `workflow_dispatch` workflows and the separate collection workflow. The collector publishes eleven original artifact archives and `audit-packet.json` only after live metadata, original ZIP digests, exact source and selected evidence semantics agree. A packet for an older commit cannot qualify a newer checkout, including a documentation or deployment-metadata update. See [EVIDENCE_CLOSURE.md](EVIDENCE_CLOSURE.md).

Public deployment receipts and replay, independent audit, operational/legal readiness and explicit production authorization remain open prerequisites. No self-issued packet closes them.

## Verified pre-consolidation baseline

The following successful attempt-1 `push` runs belong to **`2bf0930b2f160517e80d556c8b372de5faf0a5b5`**, recorded on 2026-11-28. They establish the verified rc.3 baseline before the main-branch documentation and metadata consolidation. They are not a claim that a later `main` commit has passed CI.

| Workflow | Exact-source run | Observed conclusion |
| --- | --- | --- |
| Verification | [46173748771](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46173748771) | Success |
| Operational resilience | [46173748535](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46173748535) | Success |
| Audit and release engineering | [46173748477](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46173748477) | Success |
| Sepolia read-only preflight | [46173748445](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46173748445) | Success |
| Verified audit packet | [46173748425](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46173748425) | Success |

For the current checkout, inspect its own workflow conclusions and collect or recheck its packet. The exact commit, tree, release manifest digest and run/artifact identities are authoritative; a static status paragraph or a moving branch name is insufficient.

## Historical milestone notes

The entries below preserve the status and open issues documented when each milestone was introduced. Statements about unresolved triage, solver timeouts or pending CI describe those milestones. Current requirements and the verified baseline above supersede their operational status; historical results are not rewritten as approvals.

### Historical milestone: FundKit 3.0.0-rc.2 — Public Testnet & Audit Readiness

Candidate, **not production-approved**. The audit packet checks original artifact archives against GitHub API metadata and exact-source evidence. The compositional wide-fee gate requires actual bytecode equivalence plus FIN-01. Neither is claimed passed before fresh CI. Public replay requires operator-owned Sepolia receipts, independent endpoints and fresh finality; historical replay does not imply current readiness. Independent audit, legal/infrastructure readiness and production authorization remain separate. See AUDIT_READINESS.md.

### Historical milestone: FundKit 3.0.0-rc.1 — Public Validation & Audit Candidate

**Not production-approved.** The candidate gate requires fresh exact-commit CI, including the broad symbolic fee campaign; the latter is not proven until its own run succeeds. Public validation must be replayed against operator-provided Sepolia manifests and receipts. Neither a local report nor successful CI proves independent audit or legal custody. See PUBLIC_AUDIT_CANDIDATE.md.

### Historical milestone: FundKit 2.7.0-rc.1 — Institutional Validation & Deployment

Candidate, **not production-approved**. Production Solidity sources remain unchanged. A successful local lifecycle evidence report is not a public testnet deployment; public receipt and canonical finalized reconciliation evidence must be supplied by an operator. The initial and second 2.6 Halmos campaigns timed out on fee properties; keep these unresolved and the full symbolic gate enabled. See INSTITUTIONAL_VALIDATION.md for the staged ceremony, scope and load/recovery limits.

### Historical milestone: FundKit 2.6.0-rc.1 — Audit & Release Engineering

Candidate, **not production-approved**. The updated Slither triage is an incremental internal engineering review of exact source deltas, not an independent audit. Passing the fresh gate requires a matching analyzer/configuration/source and individual dispositions. No Solidity production source changes from 2.5. The SQL migration requires an approved maintenance window and new reconciliation. Candidate artifacts are unsigned. Public testnet fund deployment and independent audit remain outstanding. See AUDIT_RELEASE_ENGINEERING.md and exact-commit CI.

### Historical milestone: FundKit 2.5.0-rc.1 — Operational Security & Resilience

Candidate, **not production-approved**. No Solidity source changes from 2.4. The PostgreSQL/RPC operating layer is additive; historical JSON mode remains for local testing. CI evidence belongs to the exact commit. No public fund deployment or independent audit is claimed. The mandatory Slither review gate remains unresolved. See OPERATIONAL_RESILIENCE.md.

### Historical milestone: FundKit 2.4.0-rc.1 — Institutional Testnet & Operations

Candidate, **not production-approved**. No contract source changes from 2.3.0-rc.1. Financial reconciliation is bounded and relies on a trusted RPC, not a proof of legal custody or NAV. Public Sepolia preflight is read-only, distinct from a public-chain fund deployment. The previous static review remains unresolved. CI evidence must be checked against the exact commit; see INSTITUTIONAL_TESTNET.md.

### Historical milestone: FundKit 2.3.0-rc.1 — Security & Formal Verification

**Not production-approved.** See [formal verification scope](FORMAL_VERIFICATION.md). Previous CI evidence is historical. New source, test and analysis results must be checked on the exact commit. The historical Slither triage remains intentionally invalid until renewed. No mainnet deployment.

### Historical milestone: FundKit 2.2.0-rc.3 — Full integration candidate

Status: **not production-approved**. FundKit is independent of uAgri. The full source is recovered from rc.2, itself based on the validated 2.1.0-rc.1 archive. Source changes invalidate the old security review and prior test results. The existing reports are historical, not evidence for rc.3.

Portable build target: Cancun, Solidity 0.8.39, Foundry 1.10.1. The Amsterdam compiler profile is experimental. Use actual fork execution and receipt fingerprints, not names or chain IDs. EIP-8037/8038 may still be revised; re-test any new final specification. See https://blog.ethereum.org/en/2026/11/06/glamsterdam-8037-8038 and https://eips.ethereum.org/EIPS/eip-8037.

Release gates:

- source integrity, clean build, regenerated ABI, SDK/API and TypeScript tests;
- Cancun/Osaka/Amsterdam full Solidity suites and portable-bytecode integration;
- fresh static-analysis report and explicit review of all findings against exact source hashes;
- public testnet integration with an authorized funded test wallet, followed by independent review and an operational custody/valuation plan.

No credentials, no mainnet transaction, no automatic production tag. A successful standalone test run or a positive RPC probe is not full fork compatibility. Previous accounting scope limits (queued redemption + yield disabled; performance fees only for supported closed periods) remain.

#### Historical CI correction

The initial portable build and 65 SDK/API tests passed in GitHub Actions. The first Amsterdam job failed at solc's experimental compiler gate. The full fork matrix now compiles Cancun bytecode and selects the runtime hardfork separately via `forge test --hardfork`; the optional Amsterdam compiler profile explicitly enables experimental mode. Results must be measured on the new commit. No change to production Solidity or audited classifications in this fix.
