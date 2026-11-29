# FundKit 2.3.0-rc.1 — Security & Formal Verification

> This document records the verification architecture introduced in 2.3. The original rc.3 campaign had 36 SMT obligations. The current rc.8 candidate extends that baseline to 56 obligations and controls, plus independent stateful and bounded bytecode campaigns. See [PROTOCOL_INVARIANTS.md](PROTOCOL_INVARIANTS.md) for current scope. Current compositional bytecode requirements and exact-commit evidence policy are in [EVIDENCE_CLOSURE.md](EVIDENCE_CLOSURE.md). Older run results and security changes remain historical.

**Scope:** financial protocol verification candidate. No production or audit approval. FundKit is independent of uAgri. The last verified 2.2.0-rc.3 commit `623df6f0e8c38926df714b5d6f289cf25db63f60` passed 271 Solidity tests and 26 integration checks on each of Cancun, Osaka and Amsterdam (GitHub Actions run 46156732927). Its static review gate failed as intended. These are historical results, not proof of this revision.

## Verification layers

1. Z3 checks satisfiable assumptions and searches for a counterexample to each mathematical or abstract transition property. UNSAT is required for positive properties and SAT is required for deliberately faulty negative controls. UNKNOWN or a vacuous assumption set fails. SMT-LIB queries, source hashes, solver version and negative-control models are emitted in `reports/formal/`.
2. A separate Python arbitrary-precision generator produces 425 reproducible full-width `mulDiv` vectors. Foundry executes actual `Math512` assembly for 233 quotients and 192 expected reverts. This cross-check is not a formal equivalence proof for assembly.
3. Differential Foundry tests exercise real FundManager and YieldAccumulator entrypoints with independent bounded arithmetic, variable NAV, 6/18-decimal settlement assets, fees, immutable per-request rates, cancellation, escrow, actual balances and reward fractions. The bounded model's products fit uint256; the full-width vectors cover overflow cases separately.
4. Stateful fuzzing under all three runtime forks, plus a strict privilege campaign. The old privilege handler reverted on unexpected success while `fail_on_revert=false` could discard it. The new handler persists a violation, checks it in an invariant and uses a deliberately permissive mock to demonstrate that the monitor actually detects a violation. Strict-mode CI also rejects handler reverts.
5. Fresh Slither analysis and a review worklist. Historical classification is not automatically copied to changed source. A failing review gate is an intentional release blocker until every alert is assessed against the new source hashes.

## Property inventory and limitations

| IDs | Source correspondence | Assumptions and evidence |
|---|---|---|
| MATH-01..06 | `src/libraries/Math512.sol` | Limb reconstruction, overflow threshold, subtraction borrow, modular inverse seed and algebraic Newton step. Six iterations double precision from four to 256 bits. The factor-of-two removal and complete assembly equivalence are tested, not fully machine-proven. |
| FIN-01..04 | `src/fund/FundManager.sol`, `src/fees/FeeManager.sol` | Positive NAV and conversion scale; Euclidean division; basis points <= 10,000; fees use fixed request rates. Round-trip at constant NAV cannot create cash. No assumption of NAV accuracy or future solvency. |
| FIN-05..06 (added in 3.0.0-rc.3) | Fixed-rate `Math512` harness composition | Exact-integer identities for all `uint32` asset amounts: `floor(assets * 2500 / 10000) = floor(assets / 4)` and `floor(assets * 10000 / 10000) = assets`. The required bytecode-equivalence campaign is separate; both layers must succeed on the reviewed source. |
| ACC-01..10 | FundManager, SettlementQueue, CompliantFundShare | Model transitions for exact non-rebasing assets, internal treasury, external fee recipient, successful atomic operations, tracked shares, finite claim lifecycle. Equations do not themselves prove that the deployed code implements every transition. Status values are abstract rather than the ABI enum. |
| YIELD-01..06 | YieldAccumulator | Positive supply; bounded scaled residues; exact payouts; transfer at same index; funded liabilities. Proves arithmetic conservation and fraction bounds under these assumptions, not integration with arbitrary hooks. |
| SEC-01..05 | Manager, guardian, timelock, fees | Explicit guard specifications for owner, consumed approval, delay, HWM monotonicity and recipient availability. These are model checks, not cryptographic or source/bytecode authorization proofs. Actual contract regressions and strict stateful fuzzing exercise enforcement. |
| NEG-01..03 | Model mutation checks | Counterexamples must exist if reserve checks are removed, mint rounds up, or refund is duplicated. SAT here is expected, not a vulnerability claim in the actual contract. |

The model uses mathematical integers (not implicit EVM wraparound) except for the explicit inverse seed bitvector. Nonlinear solver results are bounded by a 15s timeout; any UNKNOWN fails. Some state-model obligations encode guards directly; their value is specification consistency, not proof that Solidity enforces the guard. Trusted dependencies: compiler, EVM, solver, governance, KYC/NAV/custody attestations, exact settlement/reward tokens and correct module wiring. No claim of full bytecode formal verification, liveness, proof of asset ownership, absence of all exploits or regulatory compliance. The previously documented queued-dividend exclusion and closed-period fee limitation remain.

## Historical security change introduced in 2.3

`setFeeRecipient(address(0))` now rejects while either aggregate escrow is nonzero even after current rates are set to zero. Pending requests may retain nonzero historical rates; clearing the recipient would otherwise prevent settlement until governance repairs the configuration. This is a conservative liveness protection, not a reported theft. A nonzero recipient can still be changed by governance; that routing decision is not fixed per request. Users retain cancellation/refund rights subject to the existing policy. Tests create outstanding deposit and redemption requests, reset current fees, reject clearing, process both and then allow clearing. A new deployment is required; no proxy migration is claimed.

## Replay

```bash
python3 -m pip install -r formal/requirements.txt
python3 formal/verify.py
python3 formal/vectors.py --check
FOUNDRY_PROFILE=ci forge test --match-path 'test/formal/*.t.sol' --fuzz-seed 7943232026
FOUNDRY_PROFILE=ci FOUNDRY_INVARIANT_FAIL_ON_REVERT=true forge test --match-contract '^NoPrivilegeEscalationInvariant$' --fuzz-seed 7943232026
npm run test:glamsterdam
```

The full fork matrix compiles portable Cancun bytecode and executes it under each runtime, including mined receipt fingerprints in Anvil. CI emits artifacts even when checks fail. Do not approve the release by changing tests, solver expectations or review classifications merely to achieve green CI. Before public testnet and independent audit, review every changed alert, verify generated ABI provenance and compare deployment artifacts. No mainnet signing or funds are required for this phase.
