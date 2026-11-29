# Evidence files and historical provenance

## Current evidence policy

The current engineering candidate is `3.0.0-rc.9`, maintained on `main`. Current acceptance depends on fresh successful exact-commit workflow runs and the verified audit packet, not the presence of committed report files. Use [EVIDENCE_CLOSURE.md](../docs/EVIDENCE_CLOSURE.md) for collection and rechecking, and [RELEASE_STATUS.md](../docs/RELEASE_STATUS.md) for the verified pre-consolidation baseline.

The `verified-fundkit-3.0-rc9-audit-packet` artifact contains `audit-packet.json` plus the eleven original ZIP archives under `raw/`. Check its source commit, tree, release manifest hash, run identities and archive digests against the checkout under review. A successful packet from an older commit does not qualify a newer `main` commit. The Cancun archive includes fifteen targeted mutation witnesses and summaries checked against the exact catalogs; all three fork archives contain a strict independent-ledger campaign log and exact cross-module fault-injection log. Generated evidence remains scoped to its run and may expire from GitHub; retained bytes do not extend live artifact availability.

The packet does not establish a public fund lifecycle, independent audit or production approval. This engineering collector always records those flags as false; separate external evidence and approval records must establish any later completion.

## Committed files and their scope

| Files | Provenance and interpretation |
| --- | --- |
| `verification.json`, `foundry-summary.json`, `coverage-summary.json`, `contract-sizes.json`, `gas-optimization.json`, `static-source-provenance.json` | Historical results or source provenance from the original 2.1.0-rc.1 verification. Preserve their versions, source hashes and measurements; do not relabel them as current test results. Raw historical logs remain in the original archive. |
| `slither-triage.json`, `audit-delta-2.6.json` | Incremental internal review introduced in 2.6 and refreshed for rc.6, with recorded baseline hashes, individual dispositions and changed-source assessments. The original 2.6 delta is historical; see [FINAL_SECURITY_HARDENING.md](../docs/FINAL_SECURITY_HARDENING.md) for the current review scope. Current CI independently checks this review against fresh analysis and the exact current source/configuration; the committed review alone is not a passing analysis or independent audit. |
| `ci-action-pins.json`, `dependency-provenance.json`, `toolchain-provenance.json` | Recorded dependency/toolchain provenance used by the release policy. These are inputs to verification, not evidence that a current build or dependency audit succeeded. |
| `glamsterdam/rc3-policy-tests.txt` | An earlier policy-unit-test log retained for provenance. The `rc3` filename does not identify the current package release or prove the status of the current source. |

Locally generated reports and CI artifact contents must retain their actual source/run identities. Do not overwrite historical measurements to make them appear current. The legacy `ci/summarize_verification.py` utility summarizes the original report layout; it is not the current candidate gate or artifact collector.
