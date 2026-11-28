# FundKit 3.0.0-rc.2 — Public Testnet & Audit Readiness

> Introduced in rc.2; the current engineering candidate is `3.0.0-rc.3` on `main`. Use the exact reviewed current commit and [EVIDENCE_CLOSURE.md](EVIDENCE_CLOSURE.md) for collection commands and the additional fixed-rate proof obligations. This guide retains the historical-checkpoint and wide-fee scope introduced in rc.2.

**Engineering candidate, not certified for production.** No production Solidity changes, no mainnet, no automatic signing. This release adds evidence verification, not an auditor opinion.

## Verify CI artifacts end to end

Check out the exact reviewed commit from `main`; use an older packet's exact `sourceCommit` only when reproducing that historical packet. Run npm ci --ignore-scripts, npm run test:candidate, npm run test:packet, npm run test:checkpoint and npm run release:check. Run npm run candidate:ci -- /private/ci-gates.json. It queries GitHub; only fresh successful exact-head push/dispatch runs with attempt 1 qualify. If any job is pending, missing or failed, stop and remediate; never substitute older runs.

Download the original ZIP bytes for each artifact ID (do not extract or rezip them). With GitHub CLI authenticated using read-only Actions access, for each ID from ci-gates.json use:

    gh api /repos/mudanzasalegre/FundKit-ERC-7943/actions/artifacts/ID/zip > /private/raw-artifacts/ID.zip

Then npm run candidate:packet -- /private/raw-artifacts /private/audit-packet.json. The verifier independently queries the live API again, checks compressed size and SHA-256, rejects unsafe/ambiguous paths, nonregular members, excessive expansion and duplicate JSON keys. It checks the nested candidate source ZIP byte-for-byte against the local tracked manifest, release provenance, build fingerprints, the exact-source recomputed SBOM and npm audit; the fork matrix source hashes; the SMT proof/query digests and byte-for-byte queries reconstructed from the exact committed definitions (including FIN-01); exact-source Slither review; the local institutional dossier's member hashes; symbolic summaries and Sepolia read-only preflight. All members are read and hashed; no ZIP extraction. It binds the result to the commit, tree and manifest, and rechecks the CI API and source before publishing create-only JSON. Selected semantic checks are not a full audit of every log or an attestation of CI runner integrity. External auditors must inspect and rerun tools independently.

## Reproduce public evidence at a stable historical block

Complete the real operator-owned test-only Sepolia ceremony in INSTITUTIONAL_VALIDATION.md. Keep the deployment manifest and journal private and review their SHA-256 as in PUBLIC_AUDIT_CANDIDATE.md. Rebuild pinned artifacts on an independent workstation. For live finality readiness use the original public-audit command. For a previously observed finalized checkpoint, additionally pass:

    npm run validation:public-audit -- /private/manifest.json /private/journal.json /private/replay.json --checkpoint NUMBER 0xHASH

Use the actual reviewed decimal height and canonical lowercase 32-byte hash. All configured archive RPCs must agree, the current common finalized head must be fresh and at or beyond that height, and the checkpoint must be at or after creation. All receipts, calls and financial reconciliation are at the selected block. Recheck the initial common finalized head and selected checkpoint against the final quorum at the end of replay. The reconciliation clock for historical replay is the block timestamp (not wall-clock time). This proves only the demonstrated historical lifecycle under RPC trust assumptions; currentReadinessVerified is false for historical replay. No claim of current oracle freshness or operational solvency is inferred. Recheck current state separately; archive RPC limitations may prevent replay. A recorded report is not a substitute for querying the chain.

## Compositional wide-fee verification

The monolithic MathSymbolicBroadFee.check_boundedFee is retained for exploratory reproduction. Previous attempts timed out; do not call them proofs. The mandatory broad job now verifies check_feeEquivalence on actual Math512 bytecode for all uint32 assets and uint16 bps restricted to 0..10000. It does not reduce that domain. The product fits within 48 bits; the independently required existing FIN-01-fee-bounded SMT obligation proves the upper bound and nonnegative net from integer Euclidean division. Both the bytecode equivalence and the mathematical obligation must pass; the audit packet requires both artifacts. A timeout or solver unknown is a failure. The two checks establish only the stated compositional property, not full EVM equivalence or all fees across every uint256 input. Concrete endpoint witnesses remain mandatory. No mathematical success is claimed by authoring the harness.

## External audit handoff

Review the actual packet, public checkpoint replay, remaining audit risks, operational/physical HA and PITR, legal custody and valuation, signer ceremony and separation, remediation and retests. Record independent audit identity and approval outside this kit. No component permits automatic production promotion. The public deployment remains pending until real receipts are verified; no placeholder receipt, local mock, CI run or self-issued JSON can close that gate.
