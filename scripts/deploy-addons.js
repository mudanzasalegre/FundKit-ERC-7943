import { readFile, writeFile, open } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { Contract, ContractFactory, NonceManager, id, keccak256 } from 'ethers';
import { abis, address, bytes32, createProvider, exactKeys, toJSON, uint, validateDeployment } from '../sdk/src/index.js';
import { connectSigner, loadArtifact } from './deploy.js';
import { createGovernancePlan } from './operate.js';
import { deployEstimated, confirmEstimated } from './tx-policy.js';

/** Deploy optional modules owned by the existing timelock. Wiring is a separate reviewable governance plan. */
export async function deployAddons({ signer, manifest: raw, options, checkpoint = async () => {} }) {
  exactKeys(options, ['fundId', 'salt'], ['yield', 'fees', 'custodian', 'corporateActions', 'jurisdictionProfiles', 'lens', 'emergencyPause', 'emergencyOperators']);
  bytes32(options.fundId, 'fundId'); bytes32(options.salt, 'salt');
  if (!['yield', 'fees', 'custodian', 'corporateActions', 'jurisdictionProfiles', 'lens', 'emergencyPause'].some(k => options[k])) throw new Error('Select at least one add-on');
  for (const field of ['corporateActions', 'jurisdictionProfiles', 'lens', 'emergencyPause']) if (options[field] !== undefined && typeof options[field] !== 'boolean') throw new TypeError(`${field} must be boolean`);
  if (options.yield !== undefined && !['accumulator', 'snapshot'].includes(options.yield)) throw new TypeError('Invalid yield selection');
  if (options.fees) {
    exactKeys(options.fees, ['annualManagementBps', 'performanceBps']);
    if (uint(options.fees.annualManagementBps, 16) > 1000n || uint(options.fees.performanceBps, 16) > 5000n) throw new Error('Fee rates exceed contract bounds');
  }
  if (options.custodian) address(options.custodian, 'custodian');
  const emergencyOperators = options.emergencyOperators ?? [];
  if (!Array.isArray(emergencyOperators) || emergencyOperators.length > 32 || (emergencyOperators.length && !options.emergencyPause)) throw new TypeError('Emergency operators require the adapter and at most 32 entries');
  const checkedOperators = emergencyOperators.map(op => address(op, 'emergency operator'));
  if (new Set(checkedOperators).size !== checkedOperators.length) throw new TypeError('Duplicate emergency operator');
  const manifest = validateDeployment(raw), provider = signer.provider;
  const fund = manifest.funds.find(f => f.id === options.fundId?.toLowerCase());
  if (!fund) throw new Error('Unknown fundId');
  if (BigInt(await provider.send('eth_chainId', [])) !== manifest.chainId) throw new Error('Wrong chain');
  const manager = new Contract(fund.manager, abis.FundManager, provider);
  const share = new Contract(fund.share, abis.CompliantFundShare, provider);
  if (!await manager.paused() || await manager.totalEscrowAssets() !== 0n || await manager.totalEscrowShares() !== 0n) throw new Error('Configure add-ons only while paused with no outstanding escrow');
  if (address(await manager.owner()) !== address(fund.timelock)) throw new Error('Manifest governance does not own the manager');
  for (const [option, key] of [['yield', 'yield'], ['fees', 'feeManager'], ['custodian', 'custodyVault'], ['corporateActions', 'corporateActions'], ['jurisdictionProfiles', 'jurisdictionProfiles'], ['lens', 'lens'], ['emergencyPause', 'emergencyPause']]) if (options[option] && fund[key]) throw new Error(`Refusing to replace configured ${key}`);
  if (options.yield && (await share.totalSupply() !== 0n || await manager.mode() !== 0n || await share.yieldModule() !== '0x0000000000000000000000000000000000000000')) throw new Error('Yield must be selected once before first issuance, in instant mode');
  if (options.custodian && (address(options.custodian) === address(fund.manager) || address(await manager.treasury()) !== address(fund.manager))) throw new Error('Vault requires a separate custodian and an internal treasury');
  if (options.corporateActions && ((!options.yield && !fund.yield) || await manager.mode() !== 0n)) throw new Error('Cash actions require instant-mode yield');
  const updated = { ...fund }, deployments = [], calls = [];
  const txSigner = new NonceManager(signer);
  const deploy = async (key, name, args) => {
    if (updated[key]) throw new Error(`Refusing to replace configured module ${key}`);
    const artifact = await loadArtifact(name);
    const c = await deployEstimated(new ContractFactory(artifact.abi, artifact.bytecode.object, txSigner), txSigner, args);
    const receipt = await confirmEstimated(provider, c.deploymentTransaction());
    if (!receipt || receipt.status !== 1) throw new Error(`Deployment failed: ${name}`);
    const at = await c.getAddress(), code = await provider.getCode(at, receipt.blockNumber);
    if (code === '0x') throw new Error(`Empty deployed code for ${name}`);
    updated[key] = at;
    deployments.push({ name, address: at, transactionHash: receipt.hash, blockHash: receipt.blockHash, blockNumber: receipt.blockNumber, gasUsed: receipt.gasUsed, effectiveGasPrice: receipt.gasPrice, runtimeCodeHash: keccak256(code), constructorArgs: args });
    await checkpoint(toJSON({ ...manifest, funds: manifest.funds.map(f => f.id === updated.id ? updated : f), addonDeployments: [...(manifest.addonDeployments ?? []), ...deployments], addonStatus: 'partial_unwired' }));
    return at;
  };
  if (options.yield) {
    if (!['accumulator', 'snapshot'].includes(options.yield) || await share.totalSupply() !== 0n || await manager.mode() !== 0n || await share.yieldModule() !== '0x0000000000000000000000000000000000000000') throw new Error('Yield must be selected once, in instant mode, before first issuance');
    updated.yieldKind = options.yield;
    const at = await deploy('yield', options.yield === 'snapshot' ? 'SnapshotModule' : 'YieldAccumulator', [fund.share, fund.timelock, fund.settlementAsset]);
    updated.yieldKind = options.yield;
    calls.push({ module: 'share', method: 'setYieldModule', args: [at] });
  }
  if (options.fees) {
    const management = uint(options.fees.annualManagementBps, 16), performance = uint(options.fees.performanceBps, 16);
    if (management > 1000n || performance > 5000n) throw new Error('Fee rates exceed contract bounds');
    const at = await deploy('feeManager', 'FeeManager', [fund.manager, fund.timelock, management, performance]);
    calls.push({ module: 'manager', method: 'setFeeManager', args: [at] });
  }
  if (options.custodian) {
    const custodian = address(options.custodian, 'custodian');
    if (custodian === address(fund.manager)) throw new Error('Manager cannot be its own external custodian');
    if (address(await manager.treasury()) !== address(fund.manager)) throw new Error('Automatic vault setup requires internal treasury; review external treasury migration separately');
    const at = await deploy('custodyVault', 'CustodyVault', [fund.manager, fund.timelock, custodian]);
    calls.push({ module: 'custodyVault', method: 'authorizeManager', args: [true] });
    calls.push({ module: 'manager', method: 'migrateInternalTreasury', args: [at, id('FundKit approved internal-to-vault migration')] });
  }
  if (options.corporateActions) {
    if (!updated.yield || await manager.mode() !== 0n) throw new Error('Corporate cash actions require an installed instant-mode yield module recorded in the manifest');
    const at = await deploy('corporateActions', 'CorporateActions', [fund.manager, fund.timelock]);
    calls.push({ module: 'yield', method: 'setOperator', args: [at, true] });
  }
  if (options.jurisdictionProfiles) {
    const at = await deploy('jurisdictionProfiles', 'JurisdictionProfiles', [fund.timelock]);
    calls.push({ module: 'compliance', method: 'setOperator', args: [at, true] });
  }
  if (options.emergencyPause) {
    const at = await deploy('emergencyPause', 'EmergencyPause', [fund.timelock]);
    const guardianRole = id('GUARDIAN');
    calls.push({ module: 'emergencyPause', method: 'bindCore', args: [fund.share] });
    calls.push({ module: 'roles', method: 'setRoleAcceptanceRequired', args: [guardianRole, false] });
    calls.push({ module: 'roles', method: 'grantRole', args: [guardianRole, at] });
    calls.push({ module: 'roles', method: 'setRoleAcceptanceRequired', args: [guardianRole, true] });
    for (const operator of checkedOperators) calls.push({ module: 'emergencyPause', method: 'setOperator', args: [operator, true] });
  }
  if (options.lens) await deploy('lens', 'FundLens', []);
  const output = toJSON({ ...manifest, addonStatus: 'deployed_unwired', funds: manifest.funds.map(f => f.id === updated.id ? updated : f), addonDeployments: [...(manifest.addonDeployments ?? []), ...deployments] });
  const wiringPlan = calls.length ? await createGovernancePlan(provider, output, { fundId: fund.id, salt: options.salt, calls }) : null;
  return { manifest: output, wiringPlan, deployments };
}

async function main() {
  const args = process.argv.slice(2);
  if (args.length < 3) throw new Error('Usage: deploy-addons.js manifest.json addons.json output-prefix --broadcast --keystore FILE');
  const manifest = JSON.parse(await readFile(args[0], 'utf8')), options = JSON.parse(await readFile(args[1], 'utf8'));
  validateDeployment(manifest);
  if (!args.includes('--broadcast')) { console.log('No transactions sent. Add --broadcast and signer options to deploy optional modules.'); return; }
  if (!process.env.FUNDKIT_RPC_URL) throw new Error('FUNDKIT_RPC_URL required');
  const manifestPath = `${args[2]}.manifest.json`, planPath = `${args[2]}.wiring-plan.json`;
  const mf = await open(manifestPath, 'wx', 0o600); await mf.close();
  const pf = await open(planPath, 'wx', 0o600); await pf.close();
  const provider = createProvider(process.env.FUNDKIT_RPC_URL);
  try {
    const result = await deployAddons({ signer: await connectSigner(provider, args), manifest, options, checkpoint: data => writeFile(manifestPath, JSON.stringify(data, null, 2) + '\n') });
    await writeFile(manifestPath, JSON.stringify(result.manifest, null, 2) + '\n');
    await writeFile(planPath, JSON.stringify(result.wiringPlan, null, 2) + '\n');
    console.log(`Modules deployed. Review ${args[2]}.wiring-plan.json, then approve/schedule/execute via operate.js. Fund remains paused.`);
  } finally { provider.destroy(); }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main().catch(error => { console.error(error.code === 'CALL_EXCEPTION' ? 'Optional deployment rejected by contracts.' : String(error.message).replace(/https?:\/\/\S+/g, '[RPC]')); process.exitCode = 1; });
