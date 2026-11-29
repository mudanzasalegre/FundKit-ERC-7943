# FundKit 3.0.0-rc.7 — Deep Adversarial Audit & Economic Security

**Internal engineering review only.** No external auditor is engaged; no public chain transaction, deployment or production approval is part of this milestone. The rc.4/rc.5 deployment-dependent objectives remain deferred. The reference baseline is [rc.6 main d384551](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/d38455190ac68a0a5edef4e2b80a21bc29e68c5d), which passed all five CI workflows and its verified audit packet. All 44 production Solidity sources are preserved; neither the previous internal triage nor CI results automatically certify this new commit.

## Findings and design risks

| ID | Severity (provisional) | Observation and treatment |
| --- | --- | --- |
| FK-ECON-001 | Medium integration correctness | The SDK's queued redemption quote checked only net uint256 output. The contract computes a gross Math512 quotient first, which may overflow even if the fee-adjusted amount fits. Reject out-of-domain gross, nonpositive conversion/NAV and fee above 10000 before presenting a quote. Regression uses the full-width boundary and a valid adjacent case. This is not a demonstrated theft path. |
| FK-ECON-002 | Medium operational interpretation | The reconciler checked consistency, escrow and freshness but did not quantify the cash gap against NAV or pending redemptions. A green technical report could be misread as an economic solvency assurance. Add separate exact-integer economic diagnostics; retain existing technical readiness semantics. The output expressly disclaims independent solvency. |
| FK-ECON-003 | Documented economic risk | Fees round down per transaction: splitting transfers can reduce aggregate fees by rounding. In the six-decimal test asset, two 9,999-base-unit deposits at 1 bps each pay zero; one 19,998-base-unit deposit pays one base unit. This follows the existing published arithmetic, not a new fee policy. Decide minimum ticket sizes/fee terms outside this candidate; do not silently change investor economics. |
| FK-ECON-004 | Documented economic risk | Signed NAV is not automatically a real-time liquidation price. A price shock and concentrated redemptions can make cash insufficient; a prior eligible redeemer can consume cash before later requests. The manager is not a pro-rata liquidity scheduler or bank balance guarantee. Governance must manage pause, valuation, funding, ordering and offering terms. |
| FK-ECON-005 | External trust | Fresh custody assertions do not prove recoverable assets or independently establish their fair value. Custody reports use raw settlement units but may include the same cash; never add them to treasury balance. No automatic liquidation, independent valuation or capital requirement is inferred. |
| FK-ECON-006 | Scope boundary | Rewards notified with zero supply are assigned to first new supply by the documented accumulator policy; timing and eligibility must be reviewed against the product's legal distribution terms. Queued yield and continuously-open investor-level performance-fee equalization remain unsupported. |
| FK-ECON-007 | Scope boundary | Exact transfer accounting rejects unsupported fee-on-transfer tokens, not a malicious token that lies about its balances. Trusted roles can reconfigure permitted policy and oracle modules; economically honest valuation and signer separation remain external assumptions. |

## Seven adversarial scenarios on actual contracts

The test contract `EconomicAdversarialTest` deploys only isolated Foundry test instances: FundManager, SettlementQueue, NavOracle, CompliantFundShare, compliance and an adversarial six-decimal settlement asset.

| Test | Acceptance condition |
| --- | --- |
| Pending cash under NAV shock | An unrelated pending subscription cannot fund an existing redemption; failed processing leaves queue and both reserves intact; cancellation/refund while paused and an explicit cash top-up allow eventual settlement. |
| Locked fees and rollback | Change current subscription/redemption fees after both requests; reject outputs based on the new rates, process using the locked rates, preserve balances and exact fee totals. |
| Slippage under NAV shock | A request whose limit no longer clears cannot mint, consume reserve or finalize queue; refund returns the original amount. |
| Adversarial settlement token | A transfer tax introduced after escrow creation makes fee transfer fail; atomic rollback includes fee receiver, queue, escrow, supply and flow nonce. Removing the tax restores the valid settlement path. |
| Expiry boundary | Request remains pending at its exact deadline and becomes effectively expired one second later; paused direct refund works once and only once. |
| Fee fragmentation | Establish the actual floor convention and the base-unit fee difference with a concrete witness; do not claim partition-invariant fees. |
| Differential split round trip | Fuzz bounded six-decimal asset amount, price and separate fees; compute with independent native arithmetic, redeem in two pieces, verify actual fees, residual dust, supply and total asset conservation. |

The full fork suite executes these cases alongside the existing accounting, reward, custody, governance, oracle, differential and invariant campaigns on Cancun, Osaka and Amsterdam. The new tests are not a full economic proof for every uint256 value or every sequence of external conditions.

## Indicative economic diagnostics

For the pinned block, conversionScale = 10^(18 + shareDecimals - assetDecimals). With current usable NAV, gross aggregate exposure is floor(totalSupply * NAV / conversionScale), and pending cash exposure is the sum of each live queued redemption's individually rounded gross. Escrowed shares are already part of supply. Canceled/expired reserves are returnable shares, not currently executable cash requests; unexpected partial/processed reserves are separated as inconsistent states. Liquidity is the manager's existing availableLiquidity, not total escrowed deposits. An expired request is identified using the pinned block timestamp, not wall-clock time.

The report presents cash gap against all shares, pending gross and cash gap, separate fresh custody-reported coverage gap and overflowing quotient counts. Missing usable NAV or fresh custody yields null for the affected valuation. Arbitrary-precision diagnostic totals may exceed uint256; individual oversized quotients are explicitly counted rather than wrapped. These fields are not new on-chain limits and do not silently block an illiquid asset fund's technical readiness. Use them for human review and policy configuration. A zero gap is not evidence of off-chain assets, enforceable claims, executable liquidity or legal solvency.

## Targeted mutation campaign

The unchanged baseline must execute all seven designated tests successfully. Five deliberately invalid variants of FundManager are generated from uniquely matched source anchors in an isolated temporary copy populated only with manifest-checked tracked sources. They are never committed as production changes, signed or deployed. Each variant runs only its designated named deterministic regression. A kill requires an actual test failure with process exit 1, exactly one failing named test and no skipped tests. Compilation failure, timeout, unrelated failure, missing test or a surviving mutant blocks CI.

| Mutant | Control removed | Expected detecting test |
| --- | --- | --- |
| reserve-exclusion | Reserved deposit exclusion from spendable cash | test_economicPendingCashCannotFundRedemption |
| deposit-fee-lock | Locked subscription fee at processing | test_economicLockedFeesAndRollback |
| redeem-fee-lock | Locked redemption fee at processing | test_economicLockedFeesAndRollback |
| deposit-slippage | Enforced request minimum output | test_economicSlippageAtomicAcrossNavShock |
| exact-credit | Exact recipient credit check | test_economicSettlementFailureRollsBackQueueAndReserve |

The Cancun CI artifact contains mutation/summary.json and baseline and variant logs. The audit-packet verifier reconstructs every mutated source SHA-256 from the exact committed catalog, checks the original source, manifest, campaign, commit, tree, log digests and expected pass/fail identities. It does not treat CI runner output as cryptographic proof of execution or external audit certification. The eleven original ZIP artifact count is unchanged. Synthetic parser/packet negative controls are explicitly not EVM results. Five selected mutants do not establish complete mutation coverage.

### First CI diagnostic

On [the initial rc.7 run](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46179445343), the complete Cancun test suite passed (297 tests and 34 integration checks), and the isolated mutation baseline passed all seven economic tests. The first mutant compiled, but Foundry's name-only anchored selector matched zero tests. The mutation gate correctly rejected the missing test. The selector now accepts the full ABI signature; exact executed test identities remain mandatory in the log verifier. This diagnostic run is not a passing mutation campaign. On [the second run](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46179767250), the first mutant compiled and the designated test failed with the expected reserve-exclusion assertion (200000000 versus 100000000 raw units). Foundry repeated the same failure under its `Failing tests:` heading, which the strict parser rejected as a duplicate execution. The parser now distinguishes actual executed rows from that summary and requires the summary, when present, to match the executed failures exactly. The new parser has a positive repeated-summary fixture and negative inconsistent/duplicate fixtures. A fresh complete campaign is still required.

## Reproduction (no public deployment)

From a clean checkout of the exact reviewed main SHA, with pinned Foundry/Node/Python from README:

```bash
npm ci --ignore-scripts
npm run release:check
npm test
python3 -m unittest discover -s ci -p 'test_*.py'
FOUNDRY_PROFILE=ci forge test --match-contract '^EconomicAdversarialTest$' --fuzz-seed 7943272026
python3 ci/mutation_campaign.py reports/glamsterdam-runs/mutation
npm run test:glamsterdam
```

Run mutation into a new directory; npm run test:glamsterdam can recreate fork-specific folders but does not replace the standalone mutation output. The Cancun GitHub job runs the mutation campaign after the ordinary fork matrix and before publishing its artifact. All four exact-commit gates and the separate packet collector remain required. Do not treat a checked-in test or an earlier rc.6 result as rc.7 execution evidence.

## Governance mutation and liquidity stress extension

The verified rc.7 baseline [9d4548c](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/9d4548c198a2f6a938a7349d7393d5c12b893129) passed all five workflows, including [the verified packet](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46180119271), and killed all five economic mutants. This extension retains rc.7 because it extends the same internal audit scope, not an independently audited release.

The new gate requires four additional isolated governance mutants: omit the active signature veto, omit the preemptive signature veto, omit the guardian-rotation nonce advance, and omit the dual-control nonce advance. Each exact named baseline must pass; each mutant must compile and fail precisely the designated regression with the expected failure reason. The parser now checks suite identity and assertion reason for the economic campaign too. Missing, wrong-suite, unrelated-failure or substituted logs block packet acceptance. The governance summary binds the campaign, shared parser, source tree, manifest, baseline logs, altered bytes and failure witnesses. Both campaigns remain in the original Cancun archive, with eleven total raw CI archives. These are targeted negative controls, not comprehensive mutation scores.

Run locally with pinned Foundry: `python3 ci/governance_mutation.py reports/governance-mutation`. For the actual source, both campaigns require a fresh exact-commit CI pass; synthetic parser fixtures are not EVM executions.

The economic diagnostic now includes `redemptionBounds` and four hypothetical scenarios: NAV -50%, available cash -50%, NAV +50%, and NAV +100% combined with cash -50%. Values use integer floor arithmetic at the pinned checkpoint. An individual gross quotient of zero, above uint256, below the request minimum, or above available cash proves that request cannot execute under those assumed values. Counts overlap, but the combined blocked count counts each request once. Gross is an upper bound on net output after fees; passing these necessary constraints does not establish sufficient eligibility, actual net minimum, execution order, cash availability at inclusion, or fee-recipient behavior. The aggregate gross cash gap is indicative, not an exact schedule of payments. Stale NAV produces null scenario results; unrepresentable or zero hypothetical NAV is explicitly invalid. Existing technical readiness semantics are unchanged.

## External audit handoff and closure

Provide the exact commit and verified packet, both the governance and economic review documents, the threat/role and accounting assumptions, and residual risks to an independent reviewer. Review real bytecode, re-run proofs and adversarial sequences, analyze pricing and insolvency independently, test economic policy under stressed execution order and actual asset/custody assumptions, and document any new finding with severity, reproduction, patch, regression and independently accepted retest. Independent audit, public lifecycle, production infrastructure/legal readiness and explicit production approval remain false until independently evidenced. No stable tag or production release is issued.
