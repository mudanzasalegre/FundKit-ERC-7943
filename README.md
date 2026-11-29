# FundKit 3.0

[![Verification](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/verify.yml/badge.svg?branch=main&event=push)](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/verify.yml?query=branch%3Amain)
[![Operational resilience](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/resilience.yml/badge.svg?branch=main&event=push)](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/resilience.yml?query=branch%3Amain)
[![Audit and release engineering](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/release-candidate.yml/badge.svg?branch=main&event=push)](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/release-candidate.yml?query=branch%3Amain)
[![Sepolia read-only preflight](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/sepolia-readonly.yml/badge.svg?branch=main&event=push)](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/sepolia-readonly.yml?query=branch%3Amain)
[![Verified audit packet](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/candidate-packet.yml/badge.svg?branch=main&event=push)](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions/workflows/candidate-packet.yml?query=branch%3Amain)

FundKit is a modular Solidity toolkit for issuing and operating permissioned fund shares and other tokenized financial assets. It combines ERC-20/ERC-7943 share contracts, subscriptions and redemptions, signed valuation and custody reports, governance, a JavaScript SDK with TypeScript declarations, HTTP interfaces, financial reconciliation, and reproducible verification evidence.

**Current package version: `3.0.0-rc.9` (Cross-Module Security & Fault Injection, internal engineering candidate). See [cross-module security review](docs/CROSS_MODULE_SECURITY.md).** See [the protocol invariant and proof scope](docs/PROTOCOL_INVARIANTS.md). See [economic security review and mutation campaign](docs/ECONOMIC_SECURITY_REVIEW.md). This is preparation for independent audit, not an independently audited release. The deployment-dependent rc.4/rc.5 milestones are deferred, not passed. Review the [internal security findings and audit handoff](docs/FINAL_SECURITY_HARDENING.md). Production Solidity changed after rc.3; a fresh internal review of 157 static-analysis alerts and a dedicated adversarial campaign are recorded in the hardening handoff. The exact-commit CI and verified packet remain mandatory. No production Solidity has changed since the rc.6 source review; rc.7 adds cross-contract stress tests, an SDK arithmetic boundary correction, separate indicative NAV/cash/custody exposure diagnostics, and an artifact-bound Solidity mutation campaign. rc.8 adds a four-investor stateful ledger, three-signer EIP-712 sequence model and extended formal and mutation campaigns. rc.9 preserves production Solidity and adds actual-contract external-treasury fault injection and recovery, eight additional SMT obligations/controls, two bounded symbolic high-limb division families and four targeted cross-module mutants. `main` is the maintained integration branch for the consolidated project. This remains an **unaudited engineering candidate**: integrating the development history into `main` does not create a stable `3.0.0` release, approve production, or certify a public fund deployment. The current engineering evidence is the workflow results and verified artifact packet for the **exact commit being reviewed**. See [release status](docs/RELEASE_STATUS.md), [evidence closure](docs/EVIDENCE_CLOSURE.md), and the [security policy](SECURITY.md).

## Contents

- [Capabilities and architecture](#capabilities-and-architecture)
- [Repository map](#repository-map)
- [Toolchain](#toolchain)
- [Quick start](#quick-start)
- [SDK](#sdk)
- [HTTP API](#http-api)
- [Deployment and governance](#deployment-and-governance)
- [Operational reconciliation and PostgreSQL](#operational-reconciliation-and-postgresql)
- [Verification and CI](#verification-and-ci)
- [Collecting an exact-commit audit packet](#collecting-an-exact-commit-audit-packet)
- [Public testnet evidence](#public-testnet-evidence)
- [Security assumptions and functional limits](#security-assumptions-and-functional-limits)
- [Documentation](#documentation)

## Capabilities and architecture

A permitted investor supplies the fund's configured ERC-20 settlement asset and receives shares at an accepted signed net asset value, or NAV. Share transfers pass through identity, policy, freezing, and pause checks. Redemptions burn shares and pay available settlement assets. In request/process mode, pending assets and shares remain reserved until settlement or a valid refund claim.

| Layer | Components | Responsibility |
| --- | --- | --- |
| Shares and fund accounting | `CompliantFundShare`, `FundManager`, `Math512` | ERC-20/ERC-7943 behavior, EIP-2612 permits, subscriptions, redemptions, exact base-unit conversion, fees, and reserve accounting |
| Identity and transfer policy | `IdentityAttestation`, `ComplianceModule`, `RoleManager`, `FreezeManager`, `ForcedTransferController` | Signed identity attestations, permission checks, frozen balances, and governed forced transfers |
| Valuation and records | `NavOracle`, `CustodyOracle`, `DocumentRegistry`, `ProofRegistry` | EIP-712 attestations, freshness and replay checks, document references, and evidence hashes |
| Settlement | `SettlementQueue` | Requests, escrow, cancellation, processing, and claimable refunds |
| Governance and creation | `FundFactory`, `FundRegistry`, `MultisigGuardian`, `TimelockController` | Atomic fund creation, lifecycle registration, collective approvals, and delayed administration |
| Optional financial modules | `YieldAccumulator`, `SnapshotModule`, `FeeManager`, `CustodyVault`, `CorporateActions` | Funded distributions, period-close rewards, supported periodic fees, custody movements, and corporate-action execution |
| Optional policy and operations | `JurisdictionProfiles`, `FundLens`, `EmergencyPause` | Versioned policy parameters, aggregate reads, and delegated emergency stopping |
| Integration | SDK, HTTP API, deployment and governance CLIs | Validated reads, unsigned transaction preparation, simulation, and explicit wallet or operator signing |
| Evidence and operations | Local ledger, PostgreSQL service, public replay, CI packet tools | Canonical event replay, reconciliation, recovery, and verification of exact-source evidence |

The factory creates and initializes **14 isolated EIP-1167 clones** in one transaction, then transfers their administrative ownership to the fund's timelock and removes its bootstrap privileges. The implementations are fixed; this is a new-deployment architecture with no in-place proxy upgrade path. `FundRegistry` tracks `Configuring → Active → WindDown → Closed`; enforcement still resides in the fund and token contracts.

Optional modules must be wired under their documented conditions. For example, yield modules must be connected before the first share issuance, and queued redemptions cannot be combined with the current yield modules. See [architecture](docs/ARCHITECTURE.md) and [migration boundaries](docs/MIGRATION.md).

## Repository map

| Path | Contents |
| --- | --- |
| [`src/`](src/) | Production contracts, interfaces, and arithmetic library |
| [`sdk/`](sdk/) | ESM client, TypeScript declarations, typed-data helpers, gas/finality policies, and generated ABI |
| [`api/`](api/) | HTTP server for reads and unsigned transaction preparation; OpenAPI contract |
| [`ops/`](ops/) | Canonical replay, financial reconciliation, local JSON ledger, read-only status API, and metrics |
| [`ops/resilience/`](ops/resilience/) | PostgreSQL persistence, fixed-session RPC quorum, leases, incident records, backup, and restore |
| [`scripts/`](scripts/) and [`script/`](script/) | Deployment, governance, attestation, ABI export, local lifecycle, and fork verification tools |
| [`validation/`](validation/) | Institutional testnet ceremony, receipt journal validation, finalized checkpoint replay, and load rehearsal |
| [`test/`](test/) and [`formal/`](formal/) | Solidity regression/fuzz/invariant tests, differential models, deterministic vectors, and SMT obligations |
| [`ci/`](ci/) and [`.github/workflows/`](.github/workflows/) | Source integrity, dependency policy, analyzer gates, symbolic verification, reproducible builds, and artifact collection |
| [`config/`](config/) | Example deployment, activation, module, and validation inputs; replace all placeholders |
| [`docs/`](docs/) | Architecture, integration, accounting, security, operations, and milestone guides |
| [`reports/`](reports/) | Reviewed source/configuration records and historical evidence; generated evidence is also published by CI |
| [`RELEASE_MANIFEST.json`](RELEASE_MANIFEST.json) | Exact tracked-file sizes and SHA-256 hashes, excluding the manifest's own entry |

## Toolchain

The portable build configuration is pinned in [`foundry.toml`](foundry.toml) and the workflows. CI uses the following versions:

| Tool or setting | Version / policy |
| --- | --- |
| Solidity | **0.8.39**; automatic compiler selection disabled |
| Foundry | **v1.10.1** |
| `forge-std` | **v1.17.0**, vendored under `lib/` with its license |
| Compiler target | **Cancun**, optimizer enabled with **200 runs**, `via_ir = true` |
| Runtime fork matrix | **Cancun, Osaka, Amsterdam**, executing the portable Cancun build |
| Node.js | **22.23.5** in CI; package engine requires Node.js **22 or later** |
| JavaScript dependencies | `ethers` **6.17.0**, TypeScript **7.0.2**, exact npm lockfile |
| Formal solver | `z3-solver` **4.13.4.0** |
| Symbolic EVM tool | Halmos **0.3.3** |
| Static analyzer | `slither-analyzer` **0.11.6**, with analysis constraints |
| Database | PostgreSQL **16** in CI, pinned container digest; `psql` for the operating service |

Python 3 with `venv` and Git are required for source checks and evidence tooling. Linux and WSL2/Ubuntu are the reference command environments. The optional `amsterdam` compiler profile is experimental; it is separate from the portable build and runtime matrix.

Tool and dependency records are in [`reports/toolchain-provenance.json`](reports/toolchain-provenance.json), [`reports/dependency-provenance.json`](reports/dependency-provenance.json), and [`reports/ci-action-pins.json`](reports/ci-action-pins.json). Some original provenance fields describe historical environments. The current workflows and each candidate's emitted `toolchain.txt` identify the actual execution environment.

## Quick start

Run these commands from a fresh checkout, with Node.js, Python, Git, and Foundry installed:

```bash
git clone https://github.com/mudanzasalegre/FundKit-ERC-7943.git
cd FundKit-ERC-7943
git switch main
foundryup --install v1.10.1

npm ci --ignore-scripts
npm run release:check
forge build
npm run build:abis
forge test
npm test
npm run test:types
python3 -m unittest discover -s ci -p 'test_*.py'
npm run smoke
```

`release:check` verifies the tracked file set, manifest hashes, dependency policy, action pins, and a clean working tree. `build:abis` checks source hashes against compiler metadata before exporting the ABI. Candidate evidence commands also require a clean checkout: source changes must be reviewed, included in the manifest, committed, and tested again.

`npm run smoke` starts an isolated loopback Anvil instance, deploys test contracts, exercises the local financial lifecycle, and stops the instance when finished. It uses a test-only settlement asset and does not broadcast to a public chain. Set `ANVIL_BIN` if Anvil is not on `PATH`. The resulting files under `reports/local-smoke/` are generated output, not a persistent running deployment for the API examples below.

For the full runtime matrix and stronger fuzz/invariant settings:

```bash
npm run test:glamsterdam
# Or one runtime:
npm run test:glamsterdam -- amsterdam

FOUNDRY_PROFILE=ci forge test --fuzz-seed 7943212026
FOUNDRY_PROFILE=ci FOUNDRY_INVARIANT_FAIL_ON_REVERT=true \
  forge test --match-contract '^NoPrivilegeEscalationInvariant$' --fuzz-seed 7943232026
```

The CI profile runs **2,048 inputs per fuzz property** and **512 invariant sequences of depth 128**. The strict privilege campaign rejects handler reverts. Accounting campaigns deliberately exercise invalid operations too; a reported revert count is not the same as a failed invariant.

## SDK

The repository exports an ESM SDK with TypeScript declarations. The npm package is currently private; use the checked-out source or your own reviewed packaging workflow. All financial amounts are base units represented as `bigint` or integer decimal strings. Avoid JavaScript floating-point arithmetic for balances, fees, and limits.

The following read-only example requires a running node and the reviewed manifest produced by a real deployment. Set `FUNDKIT_RPC_URL` and `FUNDKIT_MANIFEST` in the process environment, and run the code as an ESM module from the repository root:

```js
import { readFile } from 'node:fs/promises';
import {
  createProvider, FundKitClient, parseUnits, toJSON, validateDeployment,
} from './sdk/src/index.js';

const manifest = validateDeployment(
  JSON.parse(await readFile(process.env.FUNDKIT_MANIFEST, 'utf8')),
);
const provider = createProvider(process.env.FUNDKIT_RPC_URL);

try {
  const fund = new FundKitClient({
    provider,
    chainId: manifest.chainId,
    fund: manifest.funds[0],
    blockTag: 'finalized',
  });
  const state = await fund.snapshot();
  const quote = await fund.quote('deposit', parseUnits('100', state.assetDecimals));
  console.log(JSON.stringify(toJSON({ state, quote }), null, 2));
} finally {
  provider.destroy();
}
```

Each read verifies the chain, uses one block number for its component calls, and rechecks that block's hash afterward. The default SDK block tag is `latest`; use `safe` or `finalized` when the application requires it. A provider that cannot serve the requested tag causes the read to fail. Separate calls can observe separate blocks.

| Purpose | SDK entry points |
| --- | --- |
| State and account reads | `snapshot()`, `investor(address)`, `request(id)`, `pendingYield(address)` |
| Indicative pricing | `quote('deposit' \| 'redeem', amount)`, `quoteRequest(id)` |
| Transaction construction | `prepare(action, parameters)` |
| Simulation and gas budget | `simulate(preparedTransaction)` |
| Explicit wallet signing | `sendPrepared(signer, preparedTransaction)` |
| Structured signatures | Permit, NAV, custody, and identity typed-data helpers |

`prepare()` builds an unsigned payload. `sendPrepared()` requires an explicitly supplied signer and checks its chain, sender, destination, selector, canonical calldata, and zero native-currency value. Allowances are explicit amounts; the SDK rejects unlimited approvals. For existing queued requests, use `quoteRequest()` so the fee fixed at request creation is applied. Quotes are indicative and do not reserve liquidity or guarantee execution. Queued redemption quotes reject a gross uint256 overflow even when subtracting a fee would make the net fit; this matches the manager's Math512 quotient boundary.

See the [SDK guide](sdk/README.md), [TypeScript declarations](sdk/src/index.d.ts), and [deployment/integration guide](docs/SDK_API_DEPLOYMENT.md) for wallet examples and complete parameter definitions.

## HTTP API

The API reads configured funds and prepares unsigned user transactions. It does not hold signing keys, send transactions, expose governance administration, or proxy arbitrary RPC requests.

With a running deployment and reviewed manifest:

```bash
export FUNDKIT_MANIFEST=/private/fundkit/deployment.json
export FUNDKIT_RPC_URL=https://your-reviewed-testnet-rpc.example
export FUNDKIT_READ_BLOCK_TAG=finalized
npm run api
```

The default listener is `127.0.0.1:8787`. In another terminal:

```bash
curl --fail http://127.0.0.1:8787/healthz
curl --fail http://127.0.0.1:8787/readyz
curl --fail http://127.0.0.1:8787/v1/funds
```

Replace the example RPC URL and manifest path. If `FUNDKIT_API_TOKEN` is configured, authenticated routes require `Authorization: Bearer <token>`. Binding outside loopback requires a token of at least 32 characters. Configure TLS and access control at the deployment boundary; allowed CORS origins are explicit, with no wildcard.

| Route | Function |
| --- | --- |
| `GET /healthz` | Process liveness, without deployment details |
| `GET /readyz` | RPC connectivity and configured chain checks |
| `GET /v1/funds` | Configured fund identifiers and addresses |
| `GET /v1/funds/{id}` | Block-consistent fund snapshot |
| `GET /v1/funds/{id}/investors/{address}` | Balances, frozen amount, eligibility, and allowances |
| `GET /v1/funds/{id}/requests/{requestId}` | Request state, reserve, payer/receiver, and agreed fee |
| `GET /v1/funds/{id}/requests/{requestId}/quote` | Indicative settlement using the request's fixed fee |
| `GET /v1/funds/{id}/quote?action=deposit&amount=1000000` | Indicative quote; also supports `redeem` |
| `POST /v1/funds/{id}/transactions` | Unsigned transaction requiring a wallet signature |
| `POST /v1/funds/{id}/transactions/estimate` | The same payload with RPC simulation and gas-budget evidence |

Fund IDs are `bytes32` hex values from the manifest. Financial JSON values are decimal strings. Request, body, timeout, concurrency, and rate limits are enforced; logs suppress request bodies and RPC credentials. API readiness checks connectivity and chain identity. The operating service below provides the separate financial-reconciliation readiness signal.

The interface contract is [`api/openapi.yaml`](api/openapi.yaml); configuration and error behavior are in the [API guide](api/README.md) and [`.env.example`](.env.example).

## Deployment and governance

Example inputs live in [`config/`](config/). They contain placeholders and require review of the actual chain, settlement asset, role addresses, guardians, limits, and offering-document hash.

A typical lifecycle is:

1. Compile and regenerate ABI from the exact reviewed source; validate the deployment configuration.
2. Deploy locked implementations and the factory, or verify a reviewed existing factory.
3. Create the isolated fund. It starts paused, with KYC required and no default eligible investors.
4. Publish valid NAV, custody, and identity attestations; configure the intended operators and optional modules.
5. Obtain guardian approvals, schedule activation through the timelock, wait the real delay, and execute the authorized operation.
6. Reconcile receipts, code, ownership, reserves, balances, and fund status before test operations.

Configuration validation itself does not send a transaction:

```bash
npm run deploy -- /private/fundkit/deployment-config.json
```

Writing CLIs require explicit broadcast and signer options. The shared signer policy permits local chain `31337`, Sepolia `11155111`, and Hoodi `560048`; the institutional public ceremony specifically targets Sepolia. Encrypted keystores and their passwords remain in the operator's private environment. Unlocked accounts are allowed only on loopback chain `31337`.

The factory requires at least two guardian approvals, a valid threshold, and a governance delay between **one and thirty days**. Permissionless execution of an approved mature timelock operation does not grant permission to schedule or alter it. Governance retains administrative powers over supported policy and module configuration. A signer can revoke an active vote or preemptively veto an unsubmitted signature for an operation in the current configuration epoch. A veto cannot be undone by relaying a signature; direct on-chain reapproval remains possible. Changing the forced-transfer guardian or dual-control requirement invalidates outstanding operation hashes. Always request the current operationHash before approval.

Follow [deployment and activation](docs/SDK_API_DEPLOYMENT.md), [institutional validation](docs/INSTITUTIONAL_VALIDATION.md), and [migration guidance](docs/MIGRATION.md). A production migration requires a separately reviewed plan for every balance, pending request, frozen amount, identity, and accrued entitlement.

## Operational reconciliation and PostgreSQL

The operations layer never signs, broadcasts, moves custody, compensates balances, or automatically pauses contracts. It verifies deployment binding, canonical events, share supply, holder balances, request reserves, cash availability, ownership, and runtime hashes.

### Local JSON mode

Use a private state directory and the original reviewed deployment manifest:

```bash
export FUNDKIT_OPS_DIR=/private/fundkit/operations
# Configure FUNDKIT_RPC_URL and a private FUNDKIT_OPS_TOKEN separately.
npm run ops:sync -- /private/fundkit/deployment.json
npm run ops:watch -- /private/fundkit/deployment.json
# Run the read-only server in a separate process:
npm run ops:serve
```

`sync` exits with `0` when ready, `2` for a completed but not-ready reconciliation, and `1` on failure. This mode uses a bounded, checksum-protected local ledger with exclusive writing and atomic replacement. It is intended for controlled local/testnet operation.

### PostgreSQL resilience mode

The separate resilience CLI adds normalized event/checkpoint persistence, expiring writer leases and fencing generations, transactional readiness checks, incident records, and create-only backup/restore.

Provision a dedicated database with the three migrations under [`ops/resilience/sql/`](ops/resilience/sql/), using a trusted schema owner. Runtime identities are separate `fundkit_worker`, `fundkit_reader`, `fundkit_backup`, and `fundkit_restore` roles. Configure `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`, and a protected `PGPASSFILE` or certificate authentication. Remote connections require `PGSSLMODE=verify-full` and a trusted root certificate.

Configure `FUNDKIT_RPC_URLS` as a JSON array of two or three reviewed HTTPS endpoints. Run worker and reader commands under their corresponding database roles:

```bash
npm run resilience:sync -- /private/fundkit/deployment.json
npm run resilience:watch -- /private/fundkit/deployment.json
npm run resilience:serve -- /private/fundkit/deployment.json

# Separate backup/restore roles; preserve the backup hash independently.
npm run resilience:backup -- /private/fundkit/deployment.json /private/backups/ledger.json
# Configure FUNDKIT_EXPECT_BACKUP_SHA256 before restoring into a new empty database.
npm run resilience:restore -- /private/fundkit/deployment.json /private/backups/ledger.json
```

The operating API binds to loopback, requires `FUNDKIT_OPS_TOKEN` except for liveness, and exposes `/healthz`, `/readyz`, `/v1/operations`, `/metrics`, and PostgreSQL incident history at `/v1/incidents`. It defaults to port 8787; set `FUNDKIT_OPS_PORT` if running alongside the fund HTTP API.

The resilient reader requires finalized blocks, except for explicit isolated local testing. Its initial session needs two matching available providers; recognized transport failure may permit a degraded two-of-three session. Observed contradictory valid data is never voted away, and the selected cohort stays fixed for that scan. Public certification replay and the Sepolia preflight impose the stricter requirement that **all configured providers** succeed.

Restore validates the expected hash and binding, refuses an existing fund, and cannot restore a ready state. Fresh RPC reconciliation is required. The reconciliation report includes an economic section with gross attested NAV exposure, available cash, separate custody-reported coverage gap, pending redemption gross and cash gap, and refunded/inconsistent share reserves. These are indicative pinned-block diagnostics, not an independent valuation, legal solvency opinion or liquidity guarantee. They do not add queued shares to supply a second time, or add custody reports to cash. Logical ledger backup does not replace database/WAL/PITR backup, encrypted offsite storage, or recovery drills. Load fixtures use real PostgreSQL with synthetic RPC and establish no production SLA, RPO, or RTO. See the [operational resilience guide](docs/OPERATIONAL_RESILIENCE.md) for limits and recovery procedures.

## Verification and CI

The badges at the top follow `main`. Approval of a specific source revision requires examining that commit's runs and artifacts, including failed or superseded runs.

| Workflow | Checks and evidence |
| --- | --- |
| [`verify.yml`](.github/workflows/verify.yml) | SDK/API/operations tests and types, three runtime forks, fresh Slither gate, formal obligations, and strict privilege campaign |
| [`resilience.yml`](.github/workflows/resilience.yml) | PostgreSQL roles/transactions, lease and recovery tests, actual local contracts, load rehearsal, and local institutional dossier |
| [`release-candidate.yml`](.github/workflows/release-candidate.yml) | Source/dependency gates, negative controls, deterministic source ZIP/SBOM, two clean-build fingerprints, dependency evidence, and symbolic bytecode checks |
| [`sepolia-readonly.yml`](.github/workflows/sepolia-readonly.yml) | Public read-only finality/pricing probe and agreement across all configured Sepolia endpoints |
| [`candidate-packet.yml`](.github/workflows/candidate-packet.yml) | Waits for the four required workflows, downloads their eleven original ZIPs, verifies them, and publishes the completed packet |

### Proof scope

The formal suite contains **64 mathematical/state-model obligations and negative controls**. Every positive obligation requires satisfiable assumptions and an unsatisfiable negated property; the eight deliberately false controls require counterexamples. A separate deterministic fixture runs **425 full-width `Math512` cases** against actual code: 233 exact quotients and 192 expected reverts.

Halmos checks actual bytecode in stated bounded domains. Fixed-rate fee identities compose bytecode equivalence with `FIN-05-fee-quarter` and `FIN-06-fee-full-rate`. The variable-rate fee campaign composes bytecode equivalence over `uint32 assets` and `0 ≤ bps ≤ 10,000` with `FIN-01-fee-bounded`. A concrete negative-control counterexample is mandatory. Retained exploratory monolithic checks that timed out are not counted as proved. These results do not constitute full-system or unrestricted bytecode verification.

To run the integer proofs separately:

```bash
python3 -m venv .formal-venv
.formal-venv/bin/pip install --only-binary=:all: -r formal/requirements.txt
.formal-venv/bin/python formal/vectors.py --check
.formal-venv/bin/python formal/verify.py
```

For the pinned symbolic and static-analysis environments, use the commands and constraints in [`release-candidate.yml`](.github/workflows/release-candidate.yml) and [`verify.yml`](.github/workflows/verify.yml). `npm run test:postgres` requires the explicit isolated test database pair and roles from [`resilience.yml`](.github/workflows/resilience.yml); it must not target an operational database.

Static-analysis dispositions are bound to exact production-source and analysis-configuration hashes. Passing that internal review gate is distinct from an independent audit. See [current composition and evidence scope](docs/EVIDENCE_CLOSURE.md) and [formal model assumptions](docs/FORMAL_VERIFICATION.md).

## Collecting an exact-commit audit packet

Start from the exact reviewed commit on `main`, with a clean working tree. Fetch it first, then detach at its full commit SHA; do not substitute an earlier packet merely because the package version is unchanged.

```bash
git fetch origin main
git switch --detach REVIEWED_FULL_COMMIT_SHA
npm ci --ignore-scripts
npm run release:check
python3 -m unittest discover -s ci -p 'test_*.py'

# Supply GH_TOKEN or GITHUB_TOKEN privately with read-only Actions access.
# The destination directory must not already exist.
npm run candidate:collect -- /private/fundkit/verified-packet --wait-seconds 3300
```

Replace `REVIEWED_FULL_COMMIT_SHA` with the selected 40-character commit. The collector accepts successful exact-head **push or workflow-dispatch runs at attempt 1**, with the complete required job and artifact sets. PR merge runs are excluded. A newer failed run blocks an older successful one; rerun artifacts are rejected because their attempt provenance is insufficient. Pending workflows can be awaited for up to 55 minutes.

A completed collection contains:

| Output | Meaning |
| --- | --- |
| `raw/ARTIFACT_ID.zip` | Original GitHub artifact bytes, matched to live API size and SHA-256 |
| `audit-packet.json` | Source commit/tree/manifest hash, workflow and artifact identities, member hashes, and verification scope |

The verifier checks source archive equality, declared SBOM, exact SMT queries and results, Slither provenance/review, fork source hashes, local institutional evidence, and symbolic controls. It bounds ZIP sizes/expansion, rejects unsafe paths, reads every member, and checks live metadata again. Download credentials are used only for GitHub's API and are not forwarded to storage redirects. The report is published last as the completion marker.

Recheck retained original ZIPs, or inspect metadata without downloading:

```bash
npm run candidate:packet -- /private/fundkit/verified-packet/raw /private/fundkit/rechecked.json
npm run candidate:ci -- /private/fundkit/ci-gates.json
```

Output files are create-only. Rechecking depends on live GitHub metadata and unexpired artifacts. `candidate:ci` checks metadata; `candidate:packet` checks original bytes and selected semantics. The Cancun fork archive contains exact-commit baselines and fifteen targeted Solidity mutants (five economic, four governance, two protocol-boundary, four cross-module): each intentionally altered control must compile and cause the designated test in the designated suite to fail at the expected security assertion. A compilation failure, missing test, wrong suite, unrelated failure, timeout or surviving mutant does not qualify. The operational economic report includes necessary redemption constraints and four deterministic NAV/cash stress scenarios; these are not executable quotes or forecasts. The packet also requires the strict ledger campaign in each fork (512 sequences of depth 128, zero unexpected reverts, and deterministic action coverage). The packet also requires the exact nine-test cross-module suite and 2,048-input fault fuzz campaign on every fork. The packet independently reconstructs mutant source hashes and validates the log digests and expected test outcomes. The packet trusts GitHub and its CI runners and does not independently rerun every proof. It remains unsigned and explicitly records `publicFundLifecycleVerified: false`, `independentAudit: false`, and `productionApproved: false`.

## Public testnet evidence

CI's Sepolia checks read public RPC state without deploying a fund. A completed public lifecycle instead requires operator-owned test wallets, a dedicated test asset, actual deployment and financial transaction receipts, separated roles, real governance delays, and a reviewed manifest and receipt journal.

After that ceremony, the public verifier can replay the evidence without signing or broadcasting:

```bash
# Privately configure FUNDKIT_RPC_URLS and the independently reviewed hashes:
# FUNDKIT_EXPECT_MANIFEST_SHA256 and FUNDKIT_EXPECT_JOURNAL_SHA256.
npm run validation:public-audit -- \
  /private/fundkit/deployment.json \
  /private/fundkit/journal.json \
  /private/fundkit/public-replay.json
```

An explicitly reviewed historical replay appends `--checkpoint NUMBER HASH`. It verifies the selected canonical finalized history and records `currentReadinessVerified: false`; historical success does not assert present readiness. Distinct RPC hostnames or agreement do not prove independent upstream infrastructure.

The [institutional ceremony](docs/INSTITUTIONAL_VALIDATION.md), [public replay guide](docs/PUBLIC_AUDIT_CANDIDATE.md), and [historical checkpoint guide](docs/AUDIT_READINESS.md) explain the inputs and limits. Current package/source identity and proof scope are defined by this revision and [evidence closure](docs/EVIDENCE_CLOSURE.md).

## Security assumptions and functional limits

- **External assets and attestations.** NAV, custody, and identity signatures identify the attesting authority. They do not establish off-chain asset existence, legal ownership, recoverability, or custodian solvency. Jurisdiction profiles store operator-supplied parameters and document hashes; they do not supply a legal determination.
- **Supported tokens.** Settlement and reward assets must have exact, non-rebasing behavior, stable supported decimals, and truthful balance reads. Fee-on-transfer and incompatible ERC-20 behavior are outside the supported accounting model.
- **Reserves and refunds.** Pending deposits are excluded from spendable liquidity; refunds go to the original payer. Request fees are fixed when the request is created. Governance can still change a nonzero fee recipient; the recipient is not frozen per request.
- **Redemption authority.** The share owner initiates redemption. A permit authorizes an allowance and does not authorize a third party to redirect a redemption. Escrowed shares are protected from ordinary transfer, freezing, and forced-transfer paths that would invalidate queued claims.
- **Yield and queued shares.** The current yield modules cannot be combined with queued redemptions. They do not allocate individual distribution rights behind the manager's aggregate escrow balance.
- **Periodic fees.** `FeeManager` supports closed intervals with constant supply, end-period AUM, actual/365 timing, and a post-fee high-water mark. Supply changes invalidate the interval. This does not implement investor-level performance-fee equalization for continuously open funds.
- **Distribution timing.** Accumulator rewards accrue to holders at notification; snapshots require explicit period close. Corporate-action effective dates do not create historical record-date entitlements. Principal distributions do not automatically alter an external financial contract.
- **Governance and availability.** Multisig and timelocks retain real administrative powers and trust assumptions. Pause, expired identity, stale valuation, insufficient liquidity, or token policy can delay transactions and refund claims. Operational readiness never independently authorizes a financial action.
- **Infrastructure and scale.** RPC operators, database administration, workers, compiler, solvers, and CI runners remain trust dependencies. Ledger/event/replay limits are bounded. Synthetic load and logical restore checks do not certify production throughput or disaster recovery.
- **Deployment scope.** The kit has no bank connector, external KYC service, implemented bridge deployment, automatic secondary market, or production key custody. Existing financial deployments require a separately reviewed migration; importing balances alone does not migrate their obligations.

See [`SECURITY.md`](SECURITY.md) for reporting. Suspected vulnerabilities should be shared privately with the maintainer, using GitHub private vulnerability reporting when enabled. Keep credentials, investor data, private journals, and operational ledgers out of public issues and commits.

## Documentation

| Topic | Guide |
| --- | --- |
| Advanced formal verification | [Protocol invariants and verification scope](docs/PROTOCOL_INVARIANTS.md) |
| Economic security and mutation testing | [Economic security review](docs/ECONOMIC_SECURITY_REVIEW.md), [prior governance hardening](docs/FINAL_SECURITY_HARDENING.md) |
| Current release and evidence | [Release status](docs/RELEASE_STATUS.md), [Evidence closure and audit handoff](docs/EVIDENCE_CLOSURE.md), [Changelog](CHANGELOG.md) |
| Consolidated development history | [Repository history, immutable branch heads, and pull requests](docs/REPOSITORY_HISTORY.md) |
| Architecture and integration | [Architecture](docs/ARCHITECTURE.md), [SDK/API/deployment](docs/SDK_API_DEPLOYMENT.md), [Migration](docs/MIGRATION.md) |
| SDK and HTTP contract | [SDK guide](sdk/README.md), [TypeScript types](sdk/src/index.d.ts), [API guide](api/README.md), [OpenAPI](api/openapi.yaml) |
| Accounting and contract security | [Fund accounting review](docs/FUND_ACCOUNTING_REVIEW.md), [Core security review](docs/CORE_SECURITY_REVIEW.md), [SDK/API security review](docs/SDK_API_SECURITY_REVIEW.md) |
| Verification | [Formal verification](docs/FORMAL_VERIFICATION.md), [Test guide](test/README.md), [Audit/release engineering](docs/AUDIT_RELEASE_ENGINEERING.md) |
| Operations and recovery | [Institutional testnet operations](docs/INSTITUTIONAL_TESTNET.md), [Operational resilience](docs/OPERATIONAL_RESILIENCE.md) |
| Public ceremony and replay | [Institutional validation](docs/INSTITUTIONAL_VALIDATION.md), [Public audit candidate](docs/PUBLIC_AUDIT_CANDIDATE.md), [Audit readiness/checkpoints](docs/AUDIT_READINESS.md) |
| Historical review and measurements | [Original security review](docs/SECURITY_REVIEW.md), [Gas measurements](docs/GAS.md), [Report index](reports/README.md) |

Earlier milestone guides and checked-in measurements are retained as historical context, including documents in their original language. Their old test counts, pending gates, and branch names are not current approval evidence. Use the maintained `main` source, its exact commit, current workflows, and verified packet for the revision under review.

## License

FundKit's own code is licensed under [MIT](LICENSE). Vendored dependencies retain their respective licenses and attribution.
