# FundKit 3.0.0-rc.9 — Cross-Module Security & Fault Injection

Internal engineering candidate, not an independent audit or production approval. Source baseline: [bd439ad](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/bd439ad14e975414f81f78fe8c35a0d8db06f28f); all five rc.8 workflows passed, including [the verified audit packet](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46208284469). This iteration preserves all 44 production Solidity files and the pinned toolchain and dependencies. The public deployment and infrastructure milestones remain deferred.

## Actual-contract cross-module fixture

The new test suite wires FundManager, CompliantFundShare, SettlementQueue, NavOracle, CustodyOracle, ComplianceModule, FreezeManager and CustodyVault around the existing exact six-decimal adversarial asset. Shares have 18 decimals. Pending subscriptions are held in the manager while the vault is the external treasury. The manager allowance is configured through the vault's paused governance path. Investors and the manager have explicit eligibility; the vault and custody oracle are distinct components.

A rejected settlement or refund is compared against a pre-operation financial checkpoint: request fields and kind, queue ID, individual and aggregate reserves, locked fees and payer/beneficiary mappings, flow and supply nonces, supply timestamp, share and asset balances and supplies, liquidity, selected allowances and frozen balances. This checks observed state atomicity for the modeled actors, not every EVM storage slot. Fault configuration itself is applied before the checkpoint; recovery changes it explicitly afterward.

| Scenario | Required witness |
| --- | --- |
| Custody oracle pause | Settlement rejects; resume and complete the original request |
| NAV oracle pause | Settlement rejects; resume without duplicate issuance |
| Payer revoked after request | Eligible beneficiary does not bypass payer recheck; restore and settle |
| Holding cap changed after request | Late compliance mint hook rejects; cash, fee, queue, shares and nonces roll back |
| Freeze escrow | Owner cannot freeze manager-held queued shares; settle normally |
| External treasury illiquidity and allowance revocation | Pending deposits cannot finance redemption; liquidity top-up and allowance recovery permit the same request, with failed burn/queue rollback |
| Refund under combined pause and identity revocation | Cash refund to original payer remains available; share refund is blocked by compliance until eligibility returns |
| Deterministic fault matrix and oracle age boundary | Queue process revert, late mint-hook revert, tax introduced after reservation, malformed custody response; then stale custody and NAV recover separately |
| Fuzz fault recovery | Four fault branches with positive six-decimal amounts bounded to 1–100 asset units; 2,048 inputs per fork, exact recovery |

The deterministic matrix reaches all four injected fault branches. This is targeted scenario and branch reachability, not a global line/branch-coverage percentage. Mocked external calls are test-only; all normal calls use actual contracts. The tax is removed before retry; this does not make taxed or deceptive assets supported. The two oracle freshness windows are configured to 60 seconds. Cash shortfalls and recovery are artificial test amounts; no real collateral, solvency, legal claim or price assurance is inferred.

## Mathematical and symbolic extensions

`formal/composition.py` registers six positive obligations for external treasury reserve, deposit settlement, redemption, refund, frozen-balance bounds and the conjunctive settlement gates. Two negative controls test treating pending cash as vault liquidity and ignoring the frozen balance. Together with rc.8, Z3 must return 64/64 expected results (56 positive, eight counterexamples). The external-treasury equations assume exact asset transfers, nonnegative balances, supported fee routing and successful transitions; the gate lemma is a specification, not independent EVM equivalence.

The main Halmos job additionally checks the actual Math512 high-limb exact division by three and non-exact floor division by three, over x = 2^255 + uint8 tail. Expected results are computed independently (the floor identity uses 2^256 = 3 * (MAX / 3) + 1). All ten required positive checks, the negative control and the separate broad fee campaign must pass. The domain is bounded and no solver timeout qualifies as a proof.

## Mutation and exact evidence

Four isolated mutations omit respectively the custody freshness guard, NAV pause guard, queued deposit payer eligibility recheck and manager escrow freeze guard. Every designated baseline must pass, and every mutant must compile and fail exactly the same named regression at the expected missing-revert condition. These extend the existing six governance/protocol and five economic mutations to fifteen. No altered code enters production. Each fork emits a dedicated nine-test log; the packet verifier checks its exact suite, test names, 2,048 fuzz inputs, and zero failed/skipped tests, in addition to the strict rc.8 stateful log, source, artifact, model and mutation checks. Synthetic evidence negative controls are not EVM results. Eleven original CI archives remain mandatory.

## Reproduction (no broadcast)

```bash
npm ci --ignore-scripts
npm run release:check
python3 -m unittest discover -s ci -p 'test_*.py'
python3 formal/verify.py
FOUNDRY_PROFILE=ci forge test --match-contract '^CrossModuleFaultTest$' --fuzz-seed 7943292026
python3 ci/governance_mutation.py reports/governance-mutation
npm run test:glamsterdam
```

The dedicated cross-module CI step runs on Cancun, Osaka and Amsterdam, using portable Cancun compilation. Only fresh results for the exact commit satisfy the gate. The mutation campaign is targeted, not complete. Existing tests cover other bounded yield, fee and governance paths; this fixture does not combine every optional module, arbitrary malicious tokens, external signer compromise or real off-chain custody. Independent audit, public lifecycle, infrastructure/legal readiness and explicit production approval remain open. No stable tag or public deployment is issued.
