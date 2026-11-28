# Glamsterdam readiness — 2.2.0-rc.2

This is a candidate, not an audited production release. The prior 2.1.0-rc.1 reports are historical. A source change invalidates the existing Slither review gate; do not regenerate a triage file merely to make CI pass.

## Protocol reference

- https://eips.ethereum.org/EIPS/eip-8037
- https://eips.ethereum.org/EIPS/eip-8038
- https://github.com/ethereum/glamsterdam-gas-invariants
- https://blog.ethereum.org/en/2026/11/06/glamsterdam-8037-8038

Keep Cancun bytecode as the portable target (Solidity 0.8.39, viaIR, 200 optimizer runs). Amsterdam compiler output is experimental. Test actual Amsterdam execution; selecting a compiler target is not evidence of new gas accounting.

## Eight-invariant review

1. Failed external calls must not authorize irreversible state changes. Both manager probes now fail closed. Governance execution and ERC-20 movement failures must revert the full operation.
2. Storage refunds must not be used as accounting inputs; transient locks must clear on successful return and be tested across clones.
3. Contract creation must return a valid address and initialized runtime; verify the registry and template code against the pinned build.
4. Distinguish execution gas (2^24) from total gas (2^32-1). Dynamic estimation must use the actual sender/payload and simulate the padded gas limit; a positive repricing fingerprint only permits budgeting, not full certification.
5. Do not use differences in gasleft() to charge funds or infer work. Fee accounting uses explicit asset/share values.
6. Failed processing must leave retryable requests or revert atomically. Re-test all settlement, guardian, and timelock paths with constrained gas.
7. Bounded static views fail closed; use configurable compliance/custody limits. Do not infer callee correctness from an execution reserve.
8. EIP-7702 authorization and blob transactions are not supported by the SDK transaction policy. Verify code and actual canonical receipts after deployment.

## Validation sequence

- `npm run test:glamsterdam:unit` — mocked RPC and bytecode tests.
- `npm ci`, `forge build`, `npm run build:abis`, `npm test`, `npm run test:types`.
- `npm run test:glamsterdam` — Forge tests per target, identical portable Cancun bytecode in the three isolated Anvil forks, read-only estimation fingerprint and mined receipt fingerprint before business operations. Unsupported execution engines fail rather than silently falling back.
- `python ci/run_static_analysis.py` and fresh human triage; then `python ci/check_slither.py reports/slither.json reports/slither-triage.json`.
- Sepolia with a verified RPC and independent review of security, custody, NAV, governance and deployment. No public-chain deployment has been made by this iteration.
- Only after the full checks pass and an independent audit is resolved may a production tag be considered.

Read-only probe:
```bash
FUNDKIT_RPC_URL=https://YOUR_RPC FUNDKIT_EXPECT_CHAIN_ID=11155111 FUNDKIT_EXPECT_FORK=amsterdam npm run rpc:glamsterdam
```
Use your own funded public sender if the RPC requires one, via FUNDKIT_PROBE_FROM. No key is needed, and this probe never sends a transaction.

## Scope

The finance engine, compliance, identity, settlement, yield, institutional modules, API and SDK originate from the exact prior archive. The importer applies strict source anchors, aborting before copying if an anchor is absent. It is not a substitute for a successful build. The CLI signing restriction is testnet-only; it does not make manually deployed contracts safe. Never reuse mainnet credentials on a local chain. The original accounting limitations (no queued redemption plus yield, no individual high-water-mark equalization for continuous open subscriptions) remain.
