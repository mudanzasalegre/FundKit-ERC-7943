# FundKit 3.0.0-rc.6 — Internal adversarial review and independent-audit handoff

## Decision and provenance

Source baseline: [8abf4d91e4fcab8c57a6935cfaa21c4ac15b978a](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/8abf4d91e4fcab8c57a6935cfaa21c4ac15b978a).
The five rc.3 workflows passed on that commit; those results cannot approve changed sources. The operator requested security-first engineering without public deployment; rc.4 (public lifecycle) and rc.5 (production infrastructure) are deferred, not completed. This is targeted internal source review and remediation, not an independent audit or assurance of bug absence. No transactions are sent to public chains.

## Findings and remediation

Severity is provisional and based on a valid signer/authorized enforcer threat model, not an assertion about a deployed fund.

| ID | Severity | Finding | Remediation status |
| --- | --- | --- | --- |
| FK-SEC-001 | High | A previously issued approval signature can restore a revoked vote in the same configuration epoch; a signer cannot preemptively revoke an unsubmitted signature. | Patched; eight-regression baseline passed, fresh internal review recorded; exact-commit rerun and external review required. |
| FK-SEC-002 | Medium | Pending forced-transfer approvals can become usable again after guardian round-trip rotation or dual-control policy toggling, without fresh consent for the new configuration. Requires an authorized forced-transfer caller and earlier approval. | Patched; cross-module baseline passed, fresh internal review recorded; exact-commit rerun and external review required. |
| FK-RISK-003 | Design/trust | Multisig and timelock may collectively change their thresholds, delay and roles; the factory's initial minimum is not a permanent protocol constraint. | External governance review needed. |
| FK-RISK-004 | Design/trust | NAV, custody, KYC assertions depend on attesting authorities; exact-transfer accounting assumes truthful balances and supported token behavior. | Existing safeguards; external economic and integration review needed. |
| FK-RISK-005 | Functional boundary | Queued redemption and yield modules are incompatible; continuous fund fee equalization, custody integration and cross-chain bridges remain out of scope. | Scope frozen; no new financial modules. |
| FK-RISK-006 | Operational | RPC consensus, CI runners and database administrators are trust dependencies; synthetic load and logical restore do not prove physical HA/PITR or production SLA. | Deferred deployment/infra validation. |

### FK-SEC-001

A private bitmap scoped by the existing operation key (operation hash and configuration epoch) records signature vetoes. First revocation is permitted even when the signer has not yet voted. An active vote is removed and the veto recorded; repeated revocation without an active vote reverts. A vetoed signature causes the entire bundle to revert, including previously processed votes. Direct approval by that signer remains permitted. Changing configuration invalidates the old epoch, and newly signed operations under the new epoch follow the new state. Consumed operations stay consumed within the epoch. Signature domain/types and public ABI are unchanged. For a fresh off-chain vote after revocation, use a fresh operation identity or configuration epoch; changing the deadline is insufficient. Relayers must omit vetoed signatures.

### FK-SEC-002

The existing nonce advances on actual guardian or dual-control configuration changes, not on no-op assignments. A stale approval may still be present in guardian bookkeeping, but it is no longer the hash of the current controller operation. Call operationHash again after real configuration changes; do not infer the nonce from the number of transfers. The token remains the authority for balances; a failed transfer rolls back nonce and state. Public ABI is unchanged. This does not remove trust in authorized governance. New deployments only; no in-place upgrade or storage migration is authorized.

## Adversarial test matrix

| Threat | Test location | Evidence sought |
| --- | --- | --- |
| Revoked relayed signature | test/security/GovernanceLifecycle.t.sol | Threshold stays below approval, execution fails, direct reapproval works |
| Unsubmitted signature and bundle rollback | same | Preemptive veto, atomic bundle rejection and repeated revoke behavior |
| Cross-operation and cross-epoch isolation | same | No collateral veto of other operations; old epoch signatures invalid |
| Deadline fuzz | same | Changing deadline cannot undo a veto |
| Guardian round trip and policy toggle | test/security/FinalHardening.t.sol | Real token/guardian/controller; stale approval rejected, new approval works |
| No-op config and unprivileged caller | same | No-op preserves nonce; unauthorized changes fail |
| Amount fuzz / balance conservation | same | Failed transfer atomic; supply unchanged; valid approval consumed |
| Bounded reference state machine | ci/test_governance_model.py | Exhaustive reachable 3-signer states for thresholds 1, 2, 3; not EVM proof |
| Financial conservation, unsupported settlement tokens, slippage, escrow | test/security/FundAccountingSecurity.t.sol; test/formal/AccountingDifferential.t.sol; test/invariant/FundAccounting.t.sol | Existing suite, fresh rerun required |
| Yield conservation and settlement boundaries | test/security/FundYieldSecurity.t.sol; test/formal/YieldDifferential.t.sol; test/institutional/InstitutionalBoundaries.t.sol | Existing suite, fresh rerun required |
| Privilege escalation, malformed modules, signatures, reentrancy | test/invariant/NoPrivilegeEscalation.t.sol; test/security/CoreSecurity.t.sol; test/security/GovernanceLifecycle.t.sol | Existing strict stateful and deterministic campaigns, fresh rerun required |
| Bounded arithmetic equivalence and negative controls | test/audit/MathSymbolic.t.sol; formal/verify.py | Existing Halmos/Z3 gates, unchanged domains; fresh source evidence required |

## Reproduction, without broadcast

From a clean checkout of the reviewed main SHA with the README's pinned toolchain:

```bash
npm ci --ignore-scripts
npm run release:check
python3 -m unittest discover -s ci -p 'test_*.py'
FOUNDRY_PROFILE=ci forge test --match-path 'test/security/GovernanceLifecycle.t.sol' --fuzz-seed 7943262026
FOUNDRY_PROFILE=ci forge test --match-path 'test/security/FinalHardening.t.sol' --fuzz-seed 7943262026
npm run test:glamsterdam
```

The strict-privileges job explicitly runs the new campaigns alongside the differential and invariant tests. The full fork matrix also includes them. The reference model was executed locally: three tests passed; 65 states per threshold and 12 action/signer pairs per state. Its SHA-256 is 0b2fcf17657ad23263f159e6ec88571c98201a67f7997a8ba841f8fb22c0ecba. This is not evidence that the Solidity regression tests compiled or ran.

All original CI gates remain mandatory. The static analyzer must produce a fresh source-bound report; review_delta.py creates a worklist. Old classifications cannot be copied to changed source hashes without fresh inspection. A red audit gate is correct until dispositions and evidence are updated. The candidate packet must fail closed. Do not modify the verifier merely to get a green badge.

## Recorded rc.6 evidence and static review

The first hardening source commit [25a35f8](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/25a35f849a14c85dd37daba6770897acdc2b3391) passed all eight newly added Solidity regressions, the two 2,048-input fuzz campaigns, 34 governance lifecycle tests, four forced-transfer tests, five formal differential tests and the strict privilege invariant job. The three runtime fork jobs, SDK, formal solver, resilience, release engineering and Sepolia read-only jobs also passed. The static gate correctly failed on the changed production source, so that commit did not qualify for a verified candidate packet.

The original [analysis run](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46178230945) produced artifact 15275808814 (SHA-256 de01eb4cca32fbbf872e3ff0752cfd007f8d1865be5e3c82c9782019f5e7163c). Its original ZIP and report digest were checked against the CI metadata; its 44 production-source hashes and four analyzer-configuration hashes matched the reproducible source archive. All 157 fresh alert identities and normalized descriptions, severities, confidence and implicated source sets were reconciled: 149 exact IDs, eight unique semantic matches with changed IDs, one retired detector. The nine current alerts implicating changed source were individually reassessed. The retired missing-zero-check detector is not evidence of remediation: the zero guardian must fail closed when dual approval is required. A ninth Solidity regression now covers that boundary. The other 148 dispositions are carried forward only for identical implicated source hashes and matched analyzer semantics. The updated `reports/slither-triage.json` retains traceability to the prior review; the historical file remains in Git. Current counts: 84 intentional behaviors, 51 false positives, 22 documented limitations; these are internal classifications, not an external audit verdict.

Re-run the entire exact-commit CI and candidate-packet gate for the review update. The ninth regression is new to this commit. No source or dependency is changed by the review update. A green gate must not be interpreted as a production approval or independent auditor sign-off.

## Independent audit and remediation (rc.7 entry criteria, not completed)

1. Pin a reviewed full commit SHA, release manifest, compiler settings, dependencies and exact-source artifacts. Supply source and the new Slither worklist, retaining the previous source-bound review as historical context.
2. Independently reproduce Solidity regression, fuzz/invariant, differential, solver and operational suites; review actual bytecode, not just a mathematical model. Run extra adversarial sequences for approval lifecycle, role rotation, stale oracle evidence, settlement, insolvency, rounding, fee policy, reentrant tokens, pause and recovery.
3. Review every changed-source analyzer alert, changed/missing identities, and all relevant alerts and trust assumptions; record reviewer, severity, rationale, evidence, accepted residual risk and exact source hashes. No automatic approval.
4. For each independently raised finding, reproduce, patch, add regression, re-run the complete gate and obtain independent retest. Freeze a new source identity for the report. Do not silently close findings from a previous commit.
5. Require actual auditor identity, authenticated external report and independent acceptance. Public lifecycle, physical infrastructure, legal/custody readiness and production authorization remain separate and deferred. No stable tag, deployment, certification or production approval is issued.

The previous source-bound review is preserved in Git history. The updated internal triage covers this production-source snapshot; a fresh exact-commit CI report remains mandatory. The package remains an engineering candidate.
