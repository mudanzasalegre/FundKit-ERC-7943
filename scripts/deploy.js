import { readFile, writeFile, mkdir, open } from 'node:fs/promises';
import { dirname, resolve, relative, isAbsolute } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { Contract, ContractFactory, NonceManager, Wallet, ZeroAddress, ZeroHash, AbiCoder, id, keccak256 } from 'ethers';
import { address, bytes32, createProvider, positive, toJSON, uint } from '../sdk/src/index.js';

import { deployEstimated, sendEstimated, confirmEstimated } from './tx-policy.js';
import { receiptPolicyFromEnvironment } from '../sdk/src/receipt-policy.js';
import { runtimeMatches } from './runtime-code.js';
import packageInfo from '../package.json' with { type: 'json' };

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const LOCKED_OWNER = '0x0000000000000000000000000000000000000001';
const TEMPLATE_NAMES = { share: 'CompliantFundShare', manager: 'FundManager', compliance: 'ComplianceModule', identity: 'IdentityAttestation', nav: 'NavOracle', custody: 'CustodyOracle', queue: 'SettlementQueue', freeze: 'FreezeManager', forced: 'ForcedTransferController', roles: 'RoleManager', guardian: 'MultisigGuardian', timelock: 'TimelockController', documents: 'DocumentRegistry', proofs: 'ProofRegistry' };

export async function loadArtifact(name, artifactDir = resolve(root, 'out')) {
  const artifact = JSON.parse(await readFile(resolve(artifactDir, `${name}.sol`, `${name}.json`), 'utf8'));
  if (!Array.isArray(artifact.abi) || !/^0x[0-9a-f]+$/i.test(artifact.bytecode?.object ?? '')) throw new Error(`Invalid or unlinked build artifact for ${name}`);
  const metadata = typeof artifact.metadata === 'string' ? JSON.parse(artifact.metadata) : artifact.metadata;
  if (!metadata?.compiler?.version?.startsWith('0.8.39+')) throw new Error(`${name} must be rebuilt with pinned Solidity 0.8.39`);
  if (metadata?.settings?.evmVersion !== 'cancun') throw new Error(`${name} must use portable Cancun deployment bytecode; experimental Amsterdam artifacts are test-only`);
  if (!metadata?.settings?.compilationTarget || !Object.keys(metadata.settings.compilationTarget).some(k => k.startsWith('src/'))) throw new Error(`Unexpected artifact source for ${name}`);
  for (const [source, info] of Object.entries(metadata.sources ?? {})) {
    if (!source.startsWith('src/')) continue;
    const local = resolve(root, source);
    const rel = relative(resolve(root, 'src'), local);
    if (!rel || rel.startsWith('..') || isAbsolute(rel)) throw new Error('Invalid artifact source path');
    if (keccak256(await readFile(local)) !== info.keccak256) throw new Error(`Stale artifact ${name}: rebuild changed ${source}`);
  }
  return artifact;
}

export function validateConfig(input) {
  if (!input?.fund) throw new TypeError('config.fund is required');
  const chainId = positive(input.chainId, 256, 'chainId'), salt = bytes32(input.salt, 'salt');
  const f = input.fund;
  if (typeof f.name !== 'string' || !f.name.trim() || f.name.length > 96 || typeof f.symbol !== 'string' || !/^[A-Za-z0-9_.-]{1,16}$/.test(f.symbol)) throw new TypeError('Invalid fund name/symbol');
  const config = { name: f.name, symbol: f.symbol };
  for (const field of ['settlementAsset', 'navSigner', 'custodySigner', 'identitySigner', 'feeRecipient']) config[field] = address(f[field], field);
  if (!Array.isArray(f.guardians) || f.guardians.length < 2 || f.guardians.length > 32) throw new TypeError('Use 2–32 guardian signers');
  config.guardians = f.guardians.map(a => address(a, 'guardian'));
  if (new Set(config.guardians).size !== config.guardians.length) throw new TypeError('Duplicate guardian signer');
  for (const [field, bits] of [['threshold', 16], ['governanceDelay', 64], ['navMaxAge', 32], ['custodyMaxAge', 64], ['mode', 8], ['subscriptionFeeBps', 16], ['redemptionFeeBps', 16], ['maturity', 64]]) config[field] = uint(f[field], bits, field);
  if (config.threshold < 2n || config.threshold > BigInt(config.guardians.length)) throw new RangeError('Invalid guardian threshold');
  if (config.governanceDelay < 86400n || config.governanceDelay > 30n * 86400n) throw new RangeError('Governance delay must be 1–30 days');
  if (!config.navMaxAge || !config.custodyMaxAge || config.mode > 1n || config.subscriptionFeeBps > 1000n || config.redemptionFeeBps > 1000n) throw new RangeError('Invalid ages, mode or fees');
  config.offeringHash = bytes32(f.offeringHash, 'offeringHash');
  const factory = input.factory ? address(input.factory, 'factory') : undefined;
  return { chainId, salt, config, factory };
}

/** Deployment library: creates initialized, locked templates and an atomic-governance factory fund. */
export async function deployFundKit({ signer, input, artifactDir = resolve(root, 'out'), confirmations = 1, checkpoint = async () => {} }) {
  const { chainId, salt, config, factory: existingFactory } = validateConfig(input);
  const provider = signer.provider;
  if (!provider) throw new Error('Signer needs a provider');
  if (BigInt(await provider.send('eth_chainId', [])) !== chainId) throw new Error('Configured chain ID does not match RPC');
  if (!Number.isInteger(confirmations) || confirmations < 1 || confirmations > 100) throw new Error('Invalid confirmations');
  const now = BigInt((await provider.getBlock('latest')).timestamp);
  if (config.maturity && config.maturity <= now) throw new Error('Maturity must be in the future');
  if (await provider.getCode(config.settlementAsset) === '0x') throw new Error('Settlement asset has no code');
  const assetDecimals = await new Contract(config.settlementAsset, ['function decimals() view returns (uint8)'], provider).decimals();
  if (assetDecimals > 18n) throw new Error('Only 0–18 decimal settlement assets are supported');
  const deployer = await signer.getAddress();
  const txSigner = signer instanceof NonceManager ? signer : new NonceManager(signer);
  const records = [];
  const record = async (name, instance, receipt, constructorArgs) => {
    const at = await instance.getAddress(); const code = await provider.getCode(at, receipt.blockNumber);
    if (code === '0x') throw new Error(`Empty deployed code for ${name}`);
    const row = { name, address: at, transactionHash: receipt.hash, blockNumber: receipt.blockNumber, blockHash: receipt.blockHash, gasUsed: receipt.gasUsed, effectiveGasPrice: receipt.gasPrice, runtimeCodeHash: keccak256(code), constructorArgs };
    records.push(row); await checkpoint(toJSON({ chainId, deployer, status: 'partial', deployments: records }));
    return at;
  };
  const deploy = async (name, args) => {
    const artifact = await loadArtifact(name, artifactDir);
    const deployed = await deployEstimated(new ContractFactory(artifact.abi, artifact.bytecode.object, txSigner), txSigner, args);
    const receipt = await confirmEstimated(provider, deployed.deploymentTransaction(), { ...receiptPolicyFromEnvironment(), confirmations });
    if (!receipt || receipt.status !== 1) throw new Error(`Deployment reverted: ${name}`);
    await record(name, deployed, receipt, args);
    return deployed;
  };
  let factory, templates = {};
  if (existingFactory) {
    const artifact = await loadArtifact('FundFactory', artifactDir);
    if (!runtimeMatches(artifact.deployedBytecode, await provider.getCode(existingFactory), {allowImmutables:true})) throw new Error('Factory runtime does not match the current FundKit build');
    factory = new Contract(existingFactory, artifact.abi, txSigner);
    if (address(await factory.creator()) !== address(deployer)) throw new Error('Signer is not the configured factory creator');
    const t = await factory.templates();
    for (const name of Object.keys(TEMPLATE_NAMES)) {
      templates[name] = t[name];
      const expected = await loadArtifact(TEMPLATE_NAMES[name], artifactDir);
      const code = await provider.getCode(templates[name]);
      // FundKit templates contain no constructor-dependent immutables. Refuse legacy or foreign templates.
      if (!runtimeMatches(expected.deployedBytecode, code)) {
        throw new Error(`Factory template ${name} is not the current FundKit build; deploy a new factory for this release`);
      }
    }
  } else {
    templates.roles = await (await deploy('RoleManager', [LOCKED_OWNER])).getAddress();
    templates.compliance = await (await deploy('ComplianceModule', [LOCKED_OWNER, LOCKED_OWNER])).getAddress();
    templates.identity = await (await deploy('IdentityAttestation', [LOCKED_OWNER])).getAddress();
    templates.nav = await (await deploy('NavOracle', [LOCKED_OWNER, LOCKED_OWNER])).getAddress();
    templates.custody = await (await deploy('CustodyOracle', [LOCKED_OWNER, LOCKED_OWNER, 86400n])).getAddress();
    templates.queue = await (await deploy('SettlementQueue', [LOCKED_OWNER, LOCKED_OWNER])).getAddress();
    templates.freeze = await (await deploy('FreezeManager', [LOCKED_OWNER, LOCKED_OWNER])).getAddress();
    templates.guardian = await (await deploy('MultisigGuardian', [[LOCKED_OWNER], 1])).getAddress();
    templates.forced = await (await deploy('ForcedTransferController', [LOCKED_OWNER, LOCKED_OWNER, templates.guardian, true])).getAddress();
    templates.timelock = await (await deploy('TimelockController', [86400n, [LOCKED_OWNER], [], LOCKED_OWNER])).getAddress();
    templates.documents = await (await deploy('DocumentRegistry', [LOCKED_OWNER])).getAddress();
    templates.proofs = await (await deploy('ProofRegistry', [LOCKED_OWNER, templates.roles])).getAddress();
    templates.share = await (await deploy('CompliantFundShare', [{ name: 'FundKit locked implementation', symbol: 'FKIMPL', decimals: 18, owner: LOCKED_OWNER, roleManager: ZeroAddress, fundManager: ZeroAddress, compliance: templates.compliance, freeze: ZeroAddress, forced: ZeroAddress, navOracle: ZeroAddress, custodyOracle: ZeroAddress, yieldModule: ZeroAddress, settlementQueue: ZeroAddress, proofRegistry: ZeroAddress, documentRegistry: ZeroAddress, guardian: ZeroAddress }])).getAddress();
    templates.manager = await (await deploy('FundManager', [LOCKED_OWNER, config.settlementAsset, templates.share, templates.nav, ZeroAddress, ZeroAddress, ZeroAddress, LOCKED_OWNER, 0])).getAddress();
    factory = await deploy('FundFactory', [templates, deployer]);
  }
  const factoryAddress = await factory.getAddress();
  const fundId = keccak256(AbiCoder.defaultAbiCoder().encode(['uint256', 'address', 'bytes32'], [chainId, factoryAddress, salt]));
  const registryAddress = await factory.registry();
  const registryArtifact = await loadArtifact('FundRegistry', artifactDir);
  if (!runtimeMatches(registryArtifact.deployedBytecode, await provider.getCode(registryAddress), {allowImmutables:true})) throw new Error('Registry runtime mismatch');
  const registry = new Contract(registryAddress, registryArtifact.abi, provider);
  if (address(await registry.factory()) !== address(factoryAddress)) throw new Error('Registry factory mismatch');
  const tx = await sendEstimated(txSigner, { ...await factory.createFund.populateTransaction(salt, config), chainId });
  const receipt = await confirmEstimated(provider, tx, { ...receiptPolicyFromEnvironment(), confirmations });
  if (!receipt || receipt.status !== 1) throw new Error('Fund creation reverted');
  const fundData = await registry.getFund(fundId);
  const fund = { id: fundId, name: config.name, symbol: config.symbol };
  for (const name of ['share', 'manager', 'settlementAsset', 'compliance', 'identity', 'navOracle', 'custodyOracle', 'queue', 'freeze', 'forced', 'roles', 'guardian', 'timelock', 'documents', 'proofs', 'offeringHash', 'status']) fund[name] = fundData[name];
  // Verify essential operational ownership before reporting a deployment as complete.
  const owned = ['share', 'manager', 'compliance', 'identity', 'navOracle', 'custodyOracle', 'queue', 'freeze', 'forced', 'roles', 'documents', 'proofs'];
  for (const name of owned) {
    const owner = await new Contract(fund[name], ['function owner() view returns (address)'], provider).owner();
    if (address(owner) !== address(fund.timelock)) throw new Error(`Ownership verification failed: ${name}`);
  }
  const manager = new Contract(fund.manager, (await loadArtifact('FundManager', artifactDir)).abi, provider);
  if (!await manager.paused()) throw new Error('New manager must remain paused until governance activates it');
  const timelock = new Contract(fund.timelock, (await loadArtifact('TimelockController', artifactDir)).abi, provider);
  if (await timelock.getMinDelay() !== config.governanceDelay) throw new Error('Governance delay mismatch');
  for (const role of ['TIMELOCK_ADMIN_ROLE', 'PROPOSER_ROLE', 'CANCELLER_ROLE']) {
    const key = await timelock[role]();
    if (await timelock.hasRole(key, factoryAddress) || await timelock.hasRole(key, deployer)) throw new Error('Bootstrap privilege retained');
  }
  const codeHashes = {};
  for (const key of [...owned, 'guardian', 'timelock']) {
    const code = await provider.getCode(fund[key], receipt.blockNumber);
    if (code === '0x') throw new Error(`Missing fund module ${key}`);
    codeHashes[key] = keccak256(code);
  }
  const manifest = toJSON({ schemaVersion: 1, kitVersion: packageInfo.version, evmTarget: 'cancun', chainId, deployer, factory: factoryAddress, registry: registryAddress, templates, compiler: '0.8.39', createdAt: new Date().toISOString(), configuration: config, fundCreation: { transactionHash: receipt.hash, blockNumber: receipt.blockNumber, blockHash: receipt.blockHash, gasUsed: receipt.gasUsed, effectiveGasPrice: receipt.gasPrice, runtimeCodeHashes: codeHashes }, deployments: records, funds: [fund], status: 'configured_paused' });
  await checkpoint(manifest);
  return manifest;
}

export async function connectSigner(provider, args) {
  // Production approval is separate from engineering CI. Candidate CLI writes remain test-only.
  const connectedChain = BigInt(await provider.send('eth_chainId', []));
  if (![31337n, 11155111n, 560048n].includes(connectedChain)) throw new Error('Unreviewed release candidate: CLI signing is restricted to local, Sepolia and Hoodi test chains');
  if (args.includes('--local-unlocked')) {
    const rpc = new URL(process.env.FUNDKIT_RPC_URL);
    if (!['127.0.0.1', 'localhost', '[::1]'].includes(rpc.hostname) || BigInt(await provider.send('eth_chainId', [])) !== 31337n) throw new Error('Unlocked signer is only enabled for loopback chain31337');
    return provider.getSigner(0);
  }
  const keyIndex = args.indexOf('--keystore');
  if (keyIndex < 0 || !args[keyIndex + 1] || !process.env.FUNDKIT_KEYSTORE_PASSWORD) throw new Error('Provide --keystore and FUNDKIT_KEYSTORE_PASSWORD, or local Anvil --local-unlocked');
  const encrypted = await readFile(args[keyIndex + 1], 'utf8');
  return (await Wallet.fromEncryptedJson(encrypted, process.env.FUNDKIT_KEYSTORE_PASSWORD)).connect(provider);
}

async function main() {
  const args = process.argv.slice(2);
  const configPath = args[0];
  if (!configPath || configPath.startsWith('--')) throw new Error('Usage: node scripts/deploy.js config.json [--broadcast --keystore FILE | --broadcast --local-unlocked] [--out MANIFEST]');
  const input = JSON.parse(await readFile(configPath, 'utf8'));
  validateConfig(input);
  if (!args.includes('--broadcast')) { console.log('Configuration validated. No transactions sent. Add --broadcast with a signer and FUNDKIT_RPC_URL to deploy.'); return; }
  if (!process.env.FUNDKIT_RPC_URL) throw new Error('FUNDKIT_RPC_URL is required');
  const outIndex = args.indexOf('--out');
  const output = resolve(outIndex >= 0 ? args[outIndex + 1] : `deployments/fundkit-${input.chainId}-${Date.now()}.json`);
  await mkdir(dirname(output), { recursive: true });
  const file = await open(output, 'wx', 0o600); await file.close();
  const provider = createProvider(process.env.FUNDKIT_RPC_URL, { timeoutMs: 30000 });
  try {
    const signer = await connectSigner(provider, args);
    const manifest = await deployFundKit({ signer, input, confirmations: Number(process.env.FUNDKIT_CONFIRMATIONS ?? 1), checkpoint: data => writeFile(output, JSON.stringify(data, null, 2) + '\n', { mode: 0o600 }) });
    console.log(`Fund ${manifest.funds[0].id} configured and paused. Manifest: ${output}`);
  } finally { provider.destroy(); }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main().catch(error => { console.error(error.code === 'CALL_EXCEPTION' ? 'Deployment transaction reverted. Inspect receipts/checkpoint and configuration.' : String(error.message).replace(/https?:\/\/\S+/g, '[RPC]')); process.exitCode = 1; });
