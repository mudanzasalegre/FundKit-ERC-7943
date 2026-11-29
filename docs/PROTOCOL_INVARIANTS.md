# FundKit rc.8 — Advanced Formal Verification & Protocol Invariants

Internal engineering candidate; not an independent audit, public lifecycle, or production approval. The verified rc.7 baseline is [560e415](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/560e415599d3fa57973caf227e7e1264bb397f45), whose [five-workflow packet](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46205022473) contains five economic and four governance mutation witnesses. rc.8 changes no production Solidity, but all evidence must be regenerated for the new exact source identity.

## Actual-contract differential state machine

`ProtocolStatefulHandler` in `test/invariant/ProtocolStateful.t.sol` maintains a closed reference ledger independent of on-chain balances and quote helpers. Four investors start with fixed balances of an exact six-decimal mock asset; shares use 18 decimals. The handler owns the test modules, not public deployments. NAV is varied between 0.5 and 2.0 units, fees between 0 and 1000 bps, fee destination is the external receiver or the internal treasury, and up to 32 historical requests are modeled. Positive arithmetic is deliberately bounded to native non-overflowing integer products. The handler's only targeted selector is `act`.

| Action classes | Model and comparison |
| --- | --- |
| Instant deposit and redeem | Per-investor cash/shares, external or retained fee, net/gross conversion, supply and flow nonce |
| Deposit/redeem requests | Payer and beneficiary separation, locked fees, minimum output, deadline, kind, monotonic request ID, individual and aggregate reserves |
| Process/cancel/refund | Pending state only for processing, min output, gross liquidity, expiry boundary, paused refunds and original-owner/payer routing; compare terminal state, reserve and remaining amount |
| Share transfer and donation | Conservation across all tracked holders and treasury |
| Mode, rates, recipient, NAV, time and pause | Independently modeled configuration; only permit mode change with no reservations |
| Unauthorized configuration, wrong payer cancellation, mode change with reserves | Expected rejection selector and unchanged ledger |

Each model assertion compares all investor balances, supply, manager share balance, treasury, external fee balance, available liquidity, flow nonce, current configuration, and every request's fields and reserve mappings. It also verifies total cash and share conservation. `test_protocolAllActionClassesReachable` deterministically reaches all 18 action classes, both settlement/refund kinds and expired refund. `test_protocolModeChangeWithReserveRejected` is a separate mutation witness. This reachability test measures action-class coverage, not statement/branch coverage of the entire protocol. The strict campaign requires 512 sequences of depth 128, 65,536 handler invocations and zero unexpected reverts per fork. Invocations can be guard-rejected no-ops, not 65,536 successful financial transactions.

The separate `MultisigLifecycleTest.testFuzz_statefulApprovalEpochs` checks 24 transitions per fuzz input, across three real test signers, direct approval, preemptive/active revocation, one-signature EIP-712 relay, generic call execution and threshold/epoch changes. Its independent bitmask model verifies votes, status, threshold, epoch and actual successful probe calls. The existing lifecycle and strict privilege suites remain mandatory; this is not exhaustive adversarial signer or configuration coverage.

## Mathematical and bytecode layers

`formal/protocol.py` registers 12 global transition lemmas (asset conservation, reserve isolation, share conservation and interleaved deposits/refunds), two integer floor partition identities, three 3-bit voting-model properties and three deliberately false controls. The combined Z3 suite contains 56 obligations: 50 positive and six negative. Positive obligations require satisfiable assumptions and an unsatisfiable negation. Negative controls require satisfiable counterexamples. The model uses mathematical integers; nonnegative/range assumptions and exact token transfers are explicit. It does not prove arbitrary Solidity executions refine these transitions.

Halmos adds `check_fullWidthIdentity` over uint256, `check_highLimbFloor` and `check_highLimbOverflow` over x = 2^255 + a uint64 tail, exercising actual Math512 via STATICCALL. There are eight required positive checks in the main symbolic job plus its concrete negative control, and the separate existing broad-fee equivalence. The other fixed-rate proof composition and recorded exploratory timeouts remain unchanged. The result is bounded and compositional, not a proof of every EVM path.

## Mutation and evidence requirements

The Cancun job retains the five economic and four governance mutants and adds two: omit the mode-change reserve guard and omit the exhausted deposit-refund guard. Each baseline must pass and the isolated altered contract must compile and fail exactly its named regression at the designated security assertion. No mutant is included in production Solidity. Eleven selected mutants are not an exhaustive mutation score.

Each fork job runs the strict ledger campaign with `FOUNDRY_PROFILE=ci` and `FOUNDRY_INVARIANT_FAIL_ON_REVERT=true`, captures its raw log, and validates the exact suite, three required test identities, 512 runs, 65,536 calls, zero unexpected reverts and suite totals. The packet verifier repeats these checks on the original fork archives, verifies both mutation catalogs, all exact SMT scripts and all required symbolic names. Synthetic parser fixtures test the fail-closed evidence gate; they are not solver or EVM results. The packet retains the same eleven original CI ZIPs. Every result is scoped to the exact commit, and GitHub runner trust remains explicit.

## Reproduction

From a clean checkout of the reviewed commit using pinned tools in README:

```bash
npm ci --ignore-scripts
npm run release:check
python3 -m unittest discover -s ci -p 'test_*.py'
python3 formal/verify.py
FOUNDRY_PROFILE=ci FOUNDRY_INVARIANT_FAIL_ON_REVERT=true forge test --match-contract '^ProtocolStatefulInvariantTest$' --fuzz-seed 7943282026
FOUNDRY_PROFILE=ci forge test --match-test '^testFuzz_statefulApprovalEpochs' --fuzz-seed 7943282026
python3 ci/check_symbolic.py /path/to/halmos
python3 ci/mutation_campaign.py reports/glamsterdam-runs/mutation
python3 ci/governance_mutation.py reports/glamsterdam-runs/governance-mutation
```

No command above requires a public wallet or transaction. Generated reports do not approve production. The actual tool versions and execution results belong to each CI run.

## Residual assumptions and independent review

This closed-world ledger excludes arbitrary token behavior, external custody, real KYC rules, distribution modules, arbitrary operator compromise, arbitrary precision of deployed ERC-20s and legal ownership. The proof does not assert NAV solvency or enough liquidity to redeem all shares. It covers one bounded internal-treasury model; other existing suites cover different module domains. Further independent source and bytecode audit, broader composition/asset models, external custody and financial review, public lifecycle evidence, infrastructure validation and explicit production approval remain separate prerequisites. No stable tag or production deployment is issued.
