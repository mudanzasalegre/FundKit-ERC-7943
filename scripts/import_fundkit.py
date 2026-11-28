#!/usr/bin/env python3
"""Import the exact 2.1.0-rc.1 distribution into a clean bootstrap checkout.

No credentials, network requests, commits, or broadcasts. All changes are staged
in a temporary directory. An unmatched source anchor aborts before copying.
"""
import argparse
import hashlib
import json
import re
import shutil
import stat
import subprocess
import tempfile
from pathlib import Path, PurePosixPath
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
BASE = "FundKit-2.1.0-rc.1/"
VERSION = "2.2.0-rc.2"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def extract_verified(archive, dest):
    with ZipFile(archive) as z:
        files = {}
        for info in z.infolist():
            if info.is_dir():
                continue
            if not info.filename.startswith(BASE):
                raise ValueError("Unexpected archive root: " + info.filename)
            rel = info.filename[len(BASE):]
            p = PurePosixPath(rel)
            if not rel or p.is_absolute() or ".." in p.parts or "\\" in rel or ":" in rel or str(p) != rel:
                raise ValueError("Unsafe archive path: " + rel)
            if rel in files or stat.S_ISLNK(info.external_attr >> 16):
                raise ValueError("Duplicate or linked archive entry: " + rel)
            files[rel] = info
        if sum(info.file_size for info in files.values()) > 200_000_000:
            raise ValueError("Archive exceeds uncompressed safety limit")
        manifest = json.loads(z.read(files["RELEASE_MANIFEST.json"]))
        declared = {entry["path"]: entry for entry in manifest["files"]}
        if len(declared) != len(manifest["files"]) or set(files) != set(declared) | {"RELEASE_MANIFEST.json"}:
            raise ValueError("Archive and manifest file sets differ")
        for rel, entry in declared.items():
            data = z.read(files[rel])
            if len(data) != entry["bytes"] or digest(data) != entry["sha256"]:
                raise ValueError("Original release hash mismatch: " + rel)
            target = dest / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        return len(declared)


def patch(root, path, old, new, count=1):
    f = root / path
    text = f.read_text(encoding="utf-8")
    if text.count(old) != count:
        raise ValueError(f"Expected {count} anchor(s) in {path}: {old[:100]!r}")
    f.write_text(text.replace(old, new), encoding="utf-8", newline="\n")


def patch_regex(root, path, pattern, replacement, count=1):
    f = root / path
    result, n = re.subn(pattern, replacement, f.read_text(encoding="utf-8"))
    if n != count:
        raise ValueError(f"Expected {count} pattern match(es) in {path}, got {n}: {pattern}")
    f.write_text(result, encoding="utf-8", newline="\n")


def append(root, path, value):
    f = root / path
    f.write_text(f.read_text(encoding="utf-8") + value, encoding="utf-8", newline="\n")


def upgrade(root):
    def p(path, old, new, count=1):
        patch(root, path, old, new, count)

    core = "src/core/CompliantFundShare.sol"
    p(core, "bool private _entered;", "bool transient private _entered;")
    p(core, """                // A bound FundManager remains canonical even before its first mint.
                // Keep enough gas for the probe; callers cannot bypass it via a tiny stipend.
                if (gasleft() < 60000) revert FundKitErrors.FundKit_InvalidMode();
                (bool ok, uint256 managedShare) =
                    _staticUint(old, abi.encodeWithSignature("shareToken()"), 30000);
                if (ok && managedShare == uint256(uint160(address(this)))) {""",
      """                // A failed probe must never authorize replacing a manager.
                (bool ok, uint256 managedShare) =
                    _staticUint(old, abi.encodeWithSignature("shareToken()"), 100_000);
                if (!ok || managedShare > type(uint160).max || managedShare == uint256(uint160(address(this)))) {""")
    p(core, '_staticUint(fundManager, abi.encodeWithSignature("mode()"), 30000);\n                if (ok && managerMode != 0)', '_staticUint(fundManager, abi.encodeWithSignature("mode()"), 100_000);\n                if (!ok || managerMode != 0)')
    p(core, "    function _staticBoolOk(address target, bytes memory data, uint32 gasLimit) internal view returns (bool) {", """    // STATICCALL cannot allocate state. This reserve is for execution/decoding only.
    function _hasProbeGas(uint32 gasLimit) internal view returns (bool) {
        if (gasLimit == 0) return false;
        uint256 budget = uint256(gasLimit);
        return gasleft() >= budget + (budget + 62) / 63 + 30_000;
    }

    function _staticBoolOk(address target, bytes memory data, uint32 gasLimit) internal view returns (bool) {""")
    p(core, "if (gasleft() < uint256(gasLimit) + 15000)", "if (!_hasProbeGas(gasLimit))", 2)
    p(core, '// allow 0 to mean "use all gas" is NOT recommended; keep explicit.', '// Zero disables the bounded probe (fail closed).')
    types = "src/interfaces/fundkit/FundKitTypes.sol"
    p(types, "DEFAULT_GAS_COMPLIANCE_VIEW = 80_000", "DEFAULT_GAS_COMPLIANCE_VIEW = 200_000")
    p(types, "DEFAULT_GAS_CUSTODY_VIEW = 60_000", "DEFAULT_GAS_CUSTODY_VIEW = 160_000")
    for name in ["MultisigGuardian", "TimelockController"]:
        p(f"src/governance/{name}.sol", "bool private _executing;", "bool transient private _executing;")
    # Test harnesses that start unbound and later install the actual manager must use zero at bootstrap.
    for path in ["test/institutional/InstitutionalBoundaries.t.sol", "test/integration/InstantMode.t.sol",
                 "test/integration/NavOracleEIP712.t.sol", "test/integration/OracleAndCustody.t.sol",
                 "test/integration/RequestProcessMode.t.sol", "test/invariant/FundAccounting.t.sol",
                 "test/security/FundAccountingSecurity.t.sol"]:
        f = root / path
        text = f.read_text(encoding="utf-8")
        text = re.sub(r"(fundManager\s*[:=]\s*)address\(this\)", r"\g<1>address(0)", text)
        f.write_text(text, encoding="utf-8", newline="\n")
    for path, name in [("test/security/FundYieldSecurity.t.sol", "FundYieldSecurityTest"),
                       ("test/integration/YieldAccumulator.t.sol", "YieldAccumulatorIntegrationTest")]:
        p(path, f"contract {name} is Test {{", f"contract {name} is Test {{\n    function mode() external pure returns (uint8) {{\n        return 0;\n    }}\n")

    sdk = "sdk/src/index.js"
    p(sdk, "export * from './typed-data.js';", """export * from './typed-data.js';
export * from './gas-policy.js';
export * from './receipt-policy.js';
import { simulateBudgetedTransaction, normalizeGasPolicy } from './gas-policy.js';""")
    p(sdk, "constructor({ provider, chainId, fund }) {", "constructor({ provider, chainId, fund, gasPolicy = {}, blockTag = 'latest' }) {")
    p(sdk, "    this.provider = provider;", """    this.provider = provider;
    this.gasPolicy = Object.freeze(normalizeGasPolicy(gasPolicy));
    if (!['latest', 'safe', 'finalized'].includes(blockTag)) throw new TypeError('Invalid read block tag');
    this.blockTag = blockTag;""")
    p(sdk, "const block = await this.provider.getBlock('latest');\n    if (!block?.hash) throw new Error('Latest block unavailable');", "const block = await this.provider.getBlock(this.blockTag);\n    if (!block?.hash) throw new Error('Requested block unavailable');")
    p(sdk, """    const result = await this.provider.call(tx);
    const gas = await this.provider.estimateGas(tx);
    return { result, gas };""", """    return simulateBudgetedTransaction(this.provider, tx, this.gasPolicy);""")
    p(sdk, "return signer.sendTransaction(tx);", """const { budget } = await simulateBudgetedTransaction(signer.provider, tx, this.gasPolicy);
    return signer.sendTransaction({ ...tx, gasLimit: budget.gasLimit });""")
    p(sdk, "if (!['http:', 'https:'].includes(url.protocol)) throw new TypeError('RPC must use HTTP(S)');", "if (url.protocol !== 'https:' && !(url.protocol === 'http:' && ['localhost','127.0.0.1','[::1]'].includes(url.hostname))) throw new TypeError('RPC must use HTTPS or loopback HTTP');")
    dts = "sdk/src/index.d.ts"
    p(dts, "constructor(options: { provider: Provider; chainId: Uint; fund: FundAddresses });", "constructor(options: { provider: Provider; chainId: Uint; fund: FundAddresses; gasPolicy?: GasPolicy; blockTag?: 'latest'|'safe'|'finalized' });")
    p(dts, "Promise<{result: string; gas: bigint}>", "Promise<{result: string; gas: bigint; gasLimit: bigint; budget: GasBudget}>")
    append(root, dts, """
export interface GasPolicy { mode?: 'auto'|'portable'|'amsterdam'; marginBps?: number; maxGas?: Uint }
export interface StateCreationProbe { baseline: bigint; stateWrite: bigint; delta: bigint; repriced: boolean }
export interface GasBudget { estimate: bigint; gasLimit: bigint; maxGas: bigint; blockGasLimit: bigint; blockNumber: number; blockHash: string; chainId: bigint; mode: 'auto'|'portable'|'amsterdam'; stateRepricingVerified: boolean; stateProbe?: StateCreationProbe }
export const EXECUTION_GAS_CAP: bigint;
export const TOTAL_GAS_CAP: bigint;
export function normalizeGasPolicy(policy?: GasPolicy): Required<GasPolicy>;
export function gasPolicyFromEnvironment(env?: Record<string,string|undefined>): Required<GasPolicy>;
export function paddedGas(estimate: Uint, marginBps: number): bigint;
export function probeStateCreation(provider: Provider, from: string): Promise<StateCreationProbe>;
export function estimateTransactionBudget(provider: Provider, tx: PreparedTransaction, policy?: GasPolicy): Promise<GasBudget>;
export function simulateBudgetedTransaction(provider: Provider, tx: PreparedTransaction, policy?: GasPolicy): Promise<{result:string; gas:bigint; gasLimit:bigint; budget:GasBudget}>;
export interface ReceiptPolicy { confirmations?: number; finality?: 'confirmations'|'safe'|'finalized'; timeoutMs?: number; pollMs?: number }
export function receiptPolicyFromEnvironment(env?: Record<string,string|undefined>): ReceiptPolicy;
export function waitVerifiedReceipt(provider: Provider, tx: TransactionResponse, policy?: ReceiptPolicy): Promise<import('ethers').TransactionReceipt>;
""")
    deploy = "scripts/deploy.js"
    p(deploy, "import { dirname, resolve } from 'node:path';", "import { dirname, resolve, relative, isAbsolute } from 'node:path';\nimport { deployEstimated, sendEstimated, confirmEstimated } from './tx-policy.js';\nimport { receiptPolicyFromEnvironment } from '../sdk/src/receipt-policy.js';\nimport { runtimeMatches } from './runtime-code.js';")
    p(deploy, "if (!metadata?.settings?.compilationTarget", "if (metadata?.settings?.evmVersion !== 'cancun') throw new Error('Use portable Cancun artifacts');\n  if (!metadata?.settings?.compilationTarget")
    p(deploy, "if (!local.startsWith(resolve(root, 'src') + '/')) throw new Error('Invalid artifact source path');", "const rel = relative(resolve(root, 'src'), local);\n    if (!rel || rel.startsWith('..') || isAbsolute(rel)) throw new Error('Invalid artifact source path');")
    p(deploy, "const deployed = await new ContractFactory(artifact.abi, artifact.bytecode.object, txSigner).deploy(...args);\n    const receipt = await deployed.deploymentTransaction().wait(confirmations);", "const deployed = await deployEstimated(new ContractFactory(artifact.abi, artifact.bytecode.object, txSigner), txSigner, args);\n    const receipt = await confirmEstimated(provider, deployed.deploymentTransaction(), { ...receiptPolicyFromEnvironment(), confirmations });")
    p(deploy, "factory = new Contract(existingFactory, artifact.abi, txSigner);", "if (!runtimeMatches(artifact.deployedBytecode, await provider.getCode(existingFactory), {allowImmutables:true})) throw new Error('Factory runtime mismatch');\n    factory = new Contract(existingFactory, artifact.abi, txSigner);")
    p(deploy, "for (const name of Object.keys(TEMPLATE_NAMES)) templates[name] = t[name];", """for (const name of Object.keys(TEMPLATE_NAMES)) {
      templates[name] = t[name];
      const expected = await loadArtifact(TEMPLATE_NAMES[name], artifactDir);
      if (!runtimeMatches(expected.deployedBytecode, await provider.getCode(templates[name]))) throw new Error('Factory template runtime mismatch: ' + name);
    }""")
    p(deploy, "const registry = new Contract(registryAddress, (await loadArtifact('FundRegistry', artifactDir)).abi, provider);", """const registryArtifact = await loadArtifact('FundRegistry', artifactDir);
  if (!runtimeMatches(registryArtifact.deployedBytecode, await provider.getCode(registryAddress), {allowImmutables:true})) throw new Error('Registry runtime mismatch');
  const registry = new Contract(registryAddress, registryArtifact.abi, provider);
  if (address(await registry.factory()) !== address(factoryAddress)) throw new Error('Registry factory mismatch');""")
    p(deploy, "const tx = await factory.createFund(salt, config);\n  const receipt = await tx.wait(confirmations);", "const tx = await sendEstimated(txSigner, { ...await factory.createFund.populateTransaction(salt, config), chainId });\n  const receipt = await confirmEstimated(provider, tx, { ...receiptPolicyFromEnvironment(), confirmations });")
    p(deploy, "kitVersion: '2.1.0-rc.1'", "kitVersion: '2.2.0-rc.2', evmTarget: 'cancun'")
    p(deploy, "export async function connectSigner(provider, args) {", """export async function connectSigner(provider, args) {
  const connectedChain = BigInt(await provider.send('eth_chainId', []));
  if (![31337n, 11155111n, 560048n].includes(connectedChain)) throw new Error('Unaudited release candidate: CLI signing restricted to local, Sepolia and Hoodi');
""")
    operate = "scripts/operate.js"
    p(operate, "import { connectSigner, loadArtifact } from './deploy.js';", "import { connectSigner, loadArtifact } from './deploy.js';\nimport { sendEstimated, confirmEstimated } from './tx-policy.js';")
    p(operate, """    if (command === 'approve') tx = await guardian.connect(signer).approve(plan.guardianHash);
    else if (command === 'schedule') tx = await guardian.connect(signer).execute(plan.timelock, 0, plan.scheduleData, plan.validUntil, plan.salt);
    else tx = await tl.connect(signer).executeBatch(plan.targets, plan.values, plan.datas, plan.predecessor, plan.salt);
    const receipt = await tx.wait(Number(process.env.FUNDKIT_CONFIRMATIONS ?? 1));""", """    if (command === 'approve') tx = await sendEstimated(signer, {...await guardian.approve.populateTransaction(plan.guardianHash),chainId:BigInt(plan.chainId)});
    else if (command === 'schedule') tx = await sendEstimated(signer, {...await guardian.execute.populateTransaction(plan.timelock, 0, plan.scheduleData, plan.validUntil, plan.salt),chainId:BigInt(plan.chainId)});
    else tx = await sendEstimated(signer, {...await tl.executeBatch.populateTransaction(plan.targets, plan.values, plan.datas, plan.predecessor, plan.salt),chainId:BigInt(plan.chainId)});
    const receipt = await confirmEstimated(provider, tx);""")
    addons = "scripts/deploy-addons.js"
    p(addons, "import { createGovernancePlan } from './operate.js';", "import { createGovernancePlan } from './operate.js';\nimport { deployEstimated, confirmEstimated } from './tx-policy.js';")
    p(addons, "const c = await new ContractFactory(artifact.abi, artifact.bytecode.object, txSigner).deploy(...args);", "const c = await deployEstimated(new ContractFactory(artifact.abi, artifact.bytecode.object, txSigner), txSigner, args);")
    patch_regex(root, addons, r"const receipt = await c\.deploymentTransaction\(\)\.wait\([^\n;]*\);", "const receipt = await confirmEstimated(provider, c.deploymentTransaction());")
    p(addons, "const at = await c.getAddress(), code = await provider.getCode(at, receipt.blockNumber);", "const at = await c.getAddress(), code = await provider.getCode(at, receipt.blockNumber);\n    if (code === '0x') throw new Error('Empty deployed code');")

    api = "api/server.js"
    p(api, "tail === 'transactions'", "['transactions', 'transactions/estimate'].includes(tail)")
    p(api, "return respond(200, { transaction, requiresWalletSignature: true, simulated: false });", """if (tail === 'transactions/estimate') {
          const { gas, gasLimit, budget } = await client.simulate(transaction);
          return respond(200, { transaction, gas, gasLimit, budget, requiresWalletSignature: true, simulated: true, guaranteed: false });
        }
        return respond(200, { transaction, requiresWalletSignature: true, simulated: false });""")
    p(api, "new FundKitClient({ provider, chainId: manifest.chainId, fund })", "new FundKitClient({ provider, chainId: manifest.chainId, fund, gasPolicy: gasPolicyFromEnvironment(env), blockTag: env.FUNDKIT_READ_BLOCK_TAG ?? 'latest' })")
    f = root / api
    f.write_text("import { gasPolicyFromEnvironment } from '../sdk/src/gas-policy.js';\n" + f.read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
    patch_regex(root, "api/openapi.yaml", r"(?m)^  version: .+$", "  version: " + VERSION)
    # Use a standalone path definition instead of referring to version-dependent component names.
    p("api/openapi.yaml", "\ncomponents:", """
  /v1/funds/{fundId}/transactions/estimate:
    post:
      summary: Prepare and simulate an unsigned transaction
      parameters:
        - in: path
          name: fundId
          required: true
          schema: {type: string}
      requestBody:
        required: true
        content:
          application/json:
            schema:
              type: object
              required: [action, parameters]
              properties:
                action: {type: string}
                parameters: {type: object}
      responses:
        '200':
          description: Gas budget and unsigned transaction; execution not guaranteed
        '400':
          description: Invalid operation
        '503':
          description: RPC unavailable or simulation rejected
components:""")

    smoke = "scripts/smoke-local.js"
    p(smoke, "import { createGovernancePlan, verifyGovernancePlan } from './operate.js';", """import { createGovernancePlan, verifyGovernancePlan } from './operate.js';
import { BASE_INIT, WRITE_INIT, pricingMatches, checkForkPricing, createReadOnlyRpc } from './check-glamsterdam-rpc.mjs';
import { sendEstimated, confirmEstimated } from './tx-policy.js';
import { gasPolicyFromEnvironment } from '../sdk/src/gas-policy.js';""")
    p(smoke, "const reportDir = resolve(root, 'reports/local-smoke');", """const hardfork = process.env.FUNDKIT_TEST_HARDFORK ?? 'cancun';
if (!['cancun','osaka','amsterdam'].includes(hardfork)) throw new Error('Invalid test hardfork');
const reportDir = resolve(root, process.env.FUNDKIT_TEST_HARDFORK ? 'reports/glamsterdam-runs/' + hardfork : 'reports/local-smoke');""")
    p(smoke, "'--hardfork', 'cancun'", "'--hardfork', hardfork, ...(hardfork === 'amsterdam' ? ['--gas-limit','200000000'] : [])")
    p(smoke, "const receipt = await tx.wait(); assert.equal(receipt.status, 1);", "const receipt = await confirmEstimated(provider, tx); assert.equal(receipt.status, 1);")
    p(smoke, "const [, , , navAddress, custodyAddress, identityAddress, aliceAddress, bobAddress, feeAddress] = addresses;", """const [, , , navAddress, custodyAddress, identityAddress, aliceAddress, bobAddress, feeAddress] = addresses;
  const forkFingerprint = await checkForkPricing(createReadOnlyRpc(rpc), {fork:hardfork, chainId:'31337', from:addresses[0]});
  const baselineReceipt = await confirmed(sendEstimated(deployer, {data:BASE_INIT}));
  const writeReceipt = await confirmed(sendEstimated(deployer, {data:WRITE_INIT}));
  const stateGasDelta = writeReceipt.gasUsed-baselineReceipt.gasUsed;
  check('Mined receipts match expected state-creation pricing', pricingMatches(stateGasDelta,hardfork));
  await mkdir(reportDir, {recursive:true});
  await writeFile(resolve(reportDir, 'fork-pricing.json'), JSON.stringify(toJSON({...forkFingerprint, receiptDelta:stateGasDelta, baselineTx:baselineReceipt.hash, writeTx:writeReceipt.hash}),null,2)+'\n');""")
    p(smoke, "new FundKitClient({ provider, chainId: '31337', fund })", "new FundKitClient({ provider, chainId: '31337', fund, gasPolicy:gasPolicyFromEnvironment() })")
    p(smoke, "environment: 'Isolated Anvil;", "hardfork, pricingFingerprint:forkFingerprint, environment: 'Isolated Anvil;")
    for path in ["package.json", "package-lock.json"]:
        f = root / path
        data = json.loads(f.read_text(encoding="utf-8"))
        data["version"] = VERSION
        if path == "package-lock.json":
            data["packages"][""]["version"] = VERSION
        else:
            data["scripts"].update({
                "test": "node --test sdk/test/*.test.js sdk/test/*.test.mjs api/test/*.test.js",
                "test:glamsterdam:unit": "node --test sdk/test/glamsterdam-policy.test.js sdk/test/runtime-code.test.js sdk/test/fork-readiness.test.mjs",
                "rpc:glamsterdam": "node scripts/check-glamsterdam-rpc.mjs",
                "test:glamsterdam": "node scripts/verify-glamsterdam.js"
            })
        f.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8", newline="\n")
    append(root, "foundry.toml", '\n# Experimental compilation only; portable deployments remain Cancun.\n[profile.amsterdam]\nevm_version = "amsterdam"\nout = "out-amsterdam"\ncache_path = "cache-amsterdam"\n')
    append(root, ".gitignore", "\nout-fork-*/\ncache-fork-*/\nout-amsterdam/\ncache-amsterdam/\nreports/glamsterdam-runs/\nreports/ci/\n.audit-venv/\n__pycache__/\n")
    append(root, ".env.example", "\nFUNDKIT_GAS_MODE=auto\nFUNDKIT_GAS_MARGIN_BPS=2000\nFUNDKIT_READ_BLOCK_TAG=latest\nFUNDKIT_RECEIPT_FINALITY=confirmations\nFUNDKIT_RECEIPT_TIMEOUT_MS=600000\n# FUNDKIT_EXPECT_CHAIN_ID=11155111\n# FUNDKIT_EXPECT_FORK=amsterdam\n")
    p("README.md", "# FundKit 2.1.0-rc.1", "# FundKit 2.2.0-rc.2 — Glamsterdam readiness")
    p("README.md", "**Estado:** candidato de integración con revisión interna de seguridad y pruebas automatizadas.\nLos resultados exactos de esta entrega están en", "**Estado:** candidato sin nueva compilación o auditoría verificada. Las cifras de 2.1.0-rc.1 son históricas. No desplegar para patrimonio real.\nLas evidencias históricas de 2.1 están en")
    append(root, "README.md", "\n## Glamsterdam\n\nRun the isolated fork matrix with \`npm run test:glamsterdam\` after installing dependencies and Foundry. A positive RPC fingerprint alone is not full compatibility. The candidate CLI restricts signing to test chains. See docs/GLAMSTERDAM.md.\n")
    append(root, "CHANGELOG.md", "\n## 2.2.0-rc.2 (candidate)\n\n- Gas repricing, fail-closed manager probes, portable bytecode, simulation and canonical receipts.\n- New fork matrix and strict runtime verification. Previous audit evidence does not certify these changes.\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="Original FundKit-2.1.0-rc.1.zip")
    parser.add_argument("--apply", action="store_true", help="Copy verified, upgraded files into this clean bootstrap checkout")
    args = parser.parse_args()
    if (ROOT / "src").exists() or (ROOT / "package.json").exists():
        raise SystemExit("Full source already present; refusing to overwrite")
    status = subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT, text=True)
    if status.strip():
        raise SystemExit("Use a clean bootstrap checkout; move the ZIP outside the repository")
    tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).decode().split("\0")
    with tempfile.TemporaryDirectory(prefix="fundkit-import-") as d:
        stage = Path(d)
        n = extract_verified(args.archive, stage)
        upgrade(stage)
        # Preserve the bootstrap's actual new modules, tests, and CI tools, but retain the upgraded project README.
        for rel in filter(None, tracked):
            if rel == "README.md":
                continue
            src = ROOT / rel
            if not src.is_file() or src.is_symlink():
                raise ValueError("Unexpected bootstrap path: " + rel)
            dest = stage / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dest)
        shutil.copy2(stage / "ci/verify.yml.template", stage / ".github/workflows/verify.yml")
        manifest = {"release": VERSION, "status": "candidate_unverified", "files": []}
        for file in sorted(stage.rglob("*")):
            if file.is_file() and file.name != "RELEASE_MANIFEST.json":
                rel = file.relative_to(stage).as_posix()
                data = file.read_bytes()
                manifest["files"].append({"path": rel, "bytes": len(data), "sha256": digest(data)})
        (stage / "RELEASE_MANIFEST.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        print(f"Verified {n} baseline files; staged {len(manifest['files'])} candidate files.")
        if not args.apply:
            print("Dry run only. Repeat with --apply to import.")
            return
        for file in sorted(stage.rglob("*")):
            if file.is_file():
                dest = ROOT / file.relative_to(stage)
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(file, dest)
        print("Imported. Run python ci/check_release.py, review git diff/status, then commit and push. No deployment was performed.")


if __name__ == "__main__":
    main()
