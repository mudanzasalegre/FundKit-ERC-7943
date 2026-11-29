# FundKit 3.0 — Evidence Closure & Audit Handoff

This milestone makes the CI evidence pipeline reproducible from the reviewed commit through the original artifact bytes to a verified report. It does not authorize production or assert that a public fund has been deployed.

## Acceptance and evidence

The required gate still comprises four workflows: `verify.yml`, `resilience.yml`, `release-candidate.yml` and `sepolia-readonly.yml`. All expected jobs must succeed. Only exact-head `push` or `workflow_dispatch` runs at attempt 1 qualify; pull-request merge runs and rerun artifacts do not establish the required provenance. A newer failed run blocks an older success.

The separate `candidate-packet.yml` workflow starts on push/dispatch, waits up to 55 minutes for pending required workflows, and stops immediately on a known failed gate. It is deliberately outside the required set to avoid waiting on its own completion. It downloads all eleven original artifact ZIPs by immutable artifact ID using Actions read permission, then invokes the same verifier used by an external reviewer.

The output artifact `verified-fundkit-3.0-rc9-audit-packet` contains:

| Path | Meaning |
| --- | --- |
| `raw/ARTIFACT_ID.zip` | Original GitHub artifact bytes, checked against live API size and SHA-256 |
| `audit-packet.json` | Commit, tree, manifest hash, workflow/run/artifact identities, member hashes and verification scope |

The report is published last and serves as the completion marker. It is never written for a failed collection. Existing output directories are not overwritten. The collector checks the live gate again before publication; a changed source or run set rejects the result. The verifier reads all ZIP members without general extraction and performs selected semantic checks, including source archive equality, dependency inventory, SMT queries, Slither review, fork matrix source hashes, local lifecycle evidence and symbolic controls.

The Cancun artifact additionally binds the economic mutation baseline, five expected failing test logs, original and mutated source hashes, and exact commit/tree/manifest/campaign hashes. The verifier reconstructs those hashes and validates the designated outcomes. The packet verifies collected engineering evidence under trust in GitHub and the CI runners. It is not an independent rerun of every solver or log, a signature, or an auditor's opinion. `publicFundLifecycleVerified`, `independentAudit` and `productionApproved` remain false.

## Reproduce from WSL2 or Linux

Use `main` as the canonical source branch, then pin the exact reviewed commit in a clean checkout. A branch name or package version is not an evidence identity. Use the pinned toolchain when rebuilding contracts and a GitHub token with read-only Actions access for the repository. Keep credentials in the process environment or your credential manager; never commit them or put them into command arguments.

```bash
git fetch origin main
git switch --detach origin/main
git rev-parse HEAD
npm ci --ignore-scripts
python3 -m unittest discover -s ci -p 'test_*.py'
npm run test:validation
npm run release:check
npm run candidate:collect -- /private/fundkit-rc9-packet --wait-seconds 3300
```

Before accepting a packet, compare the full 40-character commit printed above with its `sourceCommit`. To reproduce an earlier packet, check out that exact commit with `git switch --detach` instead of the moving `origin/main` reference. The pre-consolidation rc.3 baseline and its run links are recorded in [RELEASE_STATUS.md](RELEASE_STATUS.md); those results do not qualify a later `main` commit.

`GH_TOKEN` or `GITHUB_TOKEN` is read by the collector. Download authentication is sent only to the fixed GitHub API endpoint. Signed HTTPS storage redirects are validated against GitHub's documented artifact storage host families and requested without the API token. Archive sizes, expansion and member counts are bounded. Any digest mismatch, expired/missing artifact, failed required job or unknown evidence schema rejects the packet; network availability does not weaken these checks.

An independently downloaded packet can be checked again on the same source checkout:

```bash
npm run candidate:packet -- /private/fundkit-rc9-packet/raw /private/fundkit-rc9-rechecked.json
```

The output report must not already exist. Review `sourceCommit`, `sourceTree`, `releaseManifestSha256`, artifact digests and their run IDs. Rechecking needs live GitHub metadata and unexpired artifacts; retaining a packet preserves the bytes but does not extend their availability in GitHub.

## Fixed-rate proof closure

The original direct symbolic claims that a 2500-basis-point fee equals `floor(assets / 4)` and a 10000-basis-point fee equals `assets` exhausted the assertion solver budget in rc.2. They are retained as exploratory checks; a timeout is never interpreted as proof.

The required campaign now proves actual `Math512` bytecode equivalence to the explicit product-and-division expression for those fixed rates, with every `uint32` asset value still included. The exact-integer SMT obligations `FIN-05-fee-quarter` and `FIN-06-fee-full-rate` establish the quarter and full-rate identities. The product is below 2^46 for this domain, so the composition does not rely on overflowing arithmetic. The artifact verifier requires both the bytecode results and the named integer lemmas; neither alone closes the claim. The wide variable-rate campaign continues to require bytecode equivalence plus `FIN-01-fee-bounded` over `uint32 assets` and `0 <= bps <= 10000`.

The rc.3 baseline contained 36 SMT obligations and controls. The rc.8 campaign adds 20 obligations and controls. rc.9 adds eight more; all eight deliberately false controls must produce satisfiable counterexamples. See [CROSS_MODULE_SECURITY.md](CROSS_MODULE_SECURITY.md). See [PROTOCOL_INVARIANTS.md](PROTOCOL_INVARIANTS.md). Concrete witness tests exercise endpoints and rounding. Production arithmetic was unchanged during that rc.3 proof milestone; the proof remains scoped to these domains and stated mathematical/state-model assumptions.

## Sepolia failure handling

CI explicitly configures PublicNode and Tenderly. All configured RPCs must provide consistent canonical finalized data. Distinct operators/hostnames do not prove independent upstream infrastructure; `independentUpstreamVerified` remains false. The preflight does not replace an unavailable provider or vote away a dissenting answer. Transient transport failures receive bounded retries on the same endpoint; malformed quantities, inconsistent state, stale finality and semantic disagreement fail closed.

Failure diagnostics record only bounded categories, phase, method, provider index and HTTP status where available. URLs, query tokens, upstream bodies and raw exception messages are excluded. A failure diagnostic is not a successful quorum artifact. A successful read-only preflight confirms the observed RPC/finality/pricing conditions, not a fund lifecycle.

## Public lifecycle and external review

Complete the operator-owned Sepolia ceremony in [INSTITUTIONAL_VALIDATION.md](INSTITUTIONAL_VALIDATION.md), with real testnet receipts and the required governance delays. Review the private deployment manifest and journal hashes. The current public replay verifier requires their hashes and independent RPC endpoints. The historical checkpoint option described in [AUDIT_READINESS.md](AUDIT_READINESS.md) remains available, with `currentReadinessVerified: false` for historical replay. Use the current exact checkout and manifest when applying those instructions.

No operator receipts, public replay or independent auditor identity can be inferred from CI. External reviewers should independently rebuild/rerun the tools, inspect findings and domain limits, replay the real public evidence, and assess custody, valuation, signer separation, incident recovery and deployment controls. Merge, production signing and mainnet authorization remain separate decisions.

## Baseline failure references

- [rc.2 verification](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46170684705): successful exact-source push.
- [rc.2 resilience](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46170684644): successful exact-source push.
- [rc.2 release engineering](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46170684648): fixed-rate symbolic timeouts; reproducible build and wide-fee equivalence succeeded.
- [rc.2 Sepolia](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/runs/46170684720): single-provider preflight succeeded; independent-endpoint job failed without a detailed diagnostic.
- [GitHub artifact API](https://docs.github.com/en/rest/actions/artifacts): artifact digest, metadata and temporary download redirect.
- [GitHub runner network reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners): documented artifact storage host families.

- [Tenderly Sepolia endpoint example](https://tenderly.co/blog/how-to-run-safe-simulations-on-tenderly/): official documentation of the public URL used in CI.
