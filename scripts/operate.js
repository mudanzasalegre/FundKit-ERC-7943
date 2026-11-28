import { readFile, writeFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { AbiCoder, Contract, Interface, ZeroHash, keccak256 } from 'ethers';
import { createProvider, validateDeployment, bytes32, positive, toJSON, uint } from '../sdk/src/index.js';
import { connectSigner, loadArtifact } from './deploy.js';
import { sendEstimated, confirmEstimated } from './tx-policy.js';

const MODULES = { manager: 'FundManager', share: 'CompliantFundShare', compliance: 'ComplianceModule', identity: 'IdentityAttestation', navOracle: 'NavOracle', custodyOracle: 'CustodyOracle', queue: 'SettlementQueue', freeze: 'FreezeManager', forced: 'ForcedTransferController', roles: 'RoleManager', guardian: 'MultisigGuardian', timelock: 'TimelockController', documents: 'DocumentRegistry', proofs: 'ProofRegistry', registry: 'FundRegistry', feeManager: 'FeeManager', custodyVault: 'CustodyVault', corporateActions: 'CorporateActions', jurisdictionProfiles: 'JurisdictionProfiles', yield: 'YieldAccumulator', asset: 'ERC20', emergencyPause: 'EmergencyPause' };

export async function createGovernancePlan(provider, manifestInput, callsInput) {
  const manifest = validateDeployment(manifestInput);
  const fund = manifest.funds.find(f => f.id === callsInput.fundId?.toLowerCase());
  if (!fund) throw new Error('Select a configured fundId');
  if (!Array.isArray(callsInput.calls) || callsInput.calls.length < 1 || callsInput.calls.length > 64) throw new Error('Plan needs 1–64 calls');
  if (BigInt(await provider.send('eth_chainId', [])) !== manifest.chainId) throw new Error('Wrong RPC chain');
  const targets = [], datas = [], values = [];
  for (const call of callsInput.calls) {
    if (!Object.hasOwn(MODULES, call.module) || !Array.isArray(call.args)) throw new Error('Invalid module/args');
    const contractName = call.module === 'yield' && fund.yieldKind === 'snapshot' ? 'SnapshotModule' : MODULES[call.module];
    const iface = contractName === 'ERC20' ? new Interface(['function approve(address spender,uint256 amount) returns(bool)', 'function transfer(address receiver,uint256 amount) returns(bool)']) : new Interface((await loadArtifact(contractName)).abi);
    const fragment = iface.getFunction(call.method);
    if (!fragment || fragment.stateMutability === 'view' || fragment.stateMutability === 'pure') throw new Error('Governance plans only encode state-changing methods');
    const target = call.module === 'registry' ? manifest.registry : call.module === 'asset' ? fund.settlementAsset : fund[call.module];
    if (!target) throw new Error(`Module ${call.module} is not configured in the manifest`);
    targets.push(target); values.push(0n); datas.push(iface.encodeFunctionData(fragment, call.args));
  }
  const tl = new Contract(fund.timelock, (await loadArtifact('TimelockController')).abi, provider);
  const guardian = new Contract(fund.guardian, (await loadArtifact('MultisigGuardian')).abi, provider);
  const delay = await tl.getMinDelay();
  const predecessor = callsInput.predecessor ? bytes32(callsInput.predecessor, 'predecessor', true) : ZeroHash;
  const salt = bytes32(callsInput.salt, 'salt');
  const now = BigInt((await provider.getBlock('latest')).timestamp);
  const validUntil = callsInput.validUntil ? positive(callsInput.validUntil, 64, 'validUntil') : now + 30n * 86400n;
  if (validUntil <= now) throw new Error('Guardian authorization expired');
  const scheduleData = tl.interface.encodeFunctionData('scheduleBatch', [targets, values, datas, predecessor, salt, delay]);
  const operationId = await tl.hashOperationBatch(targets, values, datas, predecessor, salt);
  const guardianHash = await guardian.hashCall(fund.timelock, 0, scheduleData, validUntil, salt);
  return toJSON({ schemaVersion: 1, chainId: manifest.chainId, fundId: fund.id, timelock: fund.timelock, guardian: fund.guardian, targets, values, datas, predecessor, salt, delay, validUntil, operationId, guardianHash, scheduleData, calls: callsInput.calls });
}

/** Rebuild hashes with the on-chain contracts before each signing action; rejects edited/stale plans. */
export async function verifyGovernancePlan(provider, plan) {
  if (BigInt(await provider.send('eth_chainId', [])) !== positive(plan.chainId)) throw new Error('Wrong RPC chain');
  const tl = new Contract(plan.timelock, (await loadArtifact('TimelockController')).abi, provider);
  const guardian = new Contract(plan.guardian, (await loadArtifact('MultisigGuardian')).abi, provider);
  if (!Array.isArray(plan.targets) || plan.targets.length < 1 || plan.targets.length > 64 || plan.values.length !== plan.targets.length || plan.datas.length !== plan.targets.length) throw new Error('Invalid plan arrays');
  if (plan.values.some(v => uint(v) !== 0n)) throw new Error('This operation CLI only supports zero native value');
  const schedule = tl.interface.encodeFunctionData('scheduleBatch', [plan.targets, plan.values, plan.datas, plan.predecessor, plan.salt, plan.delay]);
  if (schedule !== plan.scheduleData) throw new Error('Plan schedule calldata mismatch');
  if (await tl.hashOperationBatch(plan.targets, plan.values, plan.datas, plan.predecessor, plan.salt) !== plan.operationId) throw new Error('Plan operation hash mismatch');
  if (await guardian.hashCall(plan.timelock, 0, schedule, plan.validUntil, plan.salt) !== plan.guardianHash) throw new Error('Guardian configuration changed or plan edited');
  return { tl, guardian };
}

async function main() {
  const args = process.argv.slice(2), command = args[0];
  if (!process.env.FUNDKIT_RPC_URL) throw new Error('FUNDKIT_RPC_URL required');
  const provider = createProvider(process.env.FUNDKIT_RPC_URL);
  try {
    if (command === 'plan') {
      const manifest = JSON.parse(await readFile(args[1], 'utf8'));
      const input = JSON.parse(await readFile(args[2], 'utf8'));
      const plan = await createGovernancePlan(provider, manifest, input);
      await writeFile(args[3], JSON.stringify(plan, null, 2) + '\n', { flag: 'wx', mode: 0o600 });
      console.log(`Review plan ${args[3]}; guardian approval hash ${plan.guardianHash}`); return;
    }
    if (!['approve', 'schedule', 'execute', 'status'].includes(command)) throw new Error('Usage: operate.js plan manifest.json calls.json plan.json | approve|schedule|execute|status plan.json [--broadcast --keystore FILE]');
    const plan = JSON.parse(await readFile(args[1], 'utf8'));
    const { tl, guardian } = await verifyGovernancePlan(provider, plan);
    if (command === 'status') { console.log(JSON.stringify(toJSON({ approved: await guardian.isApproved(plan.guardianHash), pending: await tl.isOperationPending(plan.operationId), ready: await tl.isOperationReady(plan.operationId), done: await tl.isOperationDone(plan.operationId), timestamp: await tl.getTimestamp(plan.operationId) }), null, 2)); return; }
    if (!args.includes('--broadcast')) { console.log(`Plan verified for ${command}. No transaction sent; add --broadcast and signer options.`); return; }
    const signer = await connectSigner(provider, args);
    let tx;
    if (command === 'approve') tx = await sendEstimated(signer, await guardian.approve.populateTransaction(plan.guardianHash));
    else if (command === 'schedule') tx = await sendEstimated(signer, await guardian.execute.populateTransaction(plan.timelock, 0, plan.scheduleData, plan.validUntil, plan.salt));
    else tx = await sendEstimated(signer, await tl.executeBatch.populateTransaction(plan.targets, plan.values, plan.datas, plan.predecessor, plan.salt));
    const receipt = await confirmEstimated(provider, tx);
    if (!receipt || receipt.status !== 1) throw new Error('Governance transaction failed');
    console.log(`${command} confirmed in block ${receipt.blockNumber}: ${receipt.hash}`);
  } finally { provider.destroy(); }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main().catch(error => { console.error(error.code === 'CALL_EXCEPTION' ? 'Governance transaction rejected; check approvals, delay and target permissions.' : String(error.message).replace(/https?:\/\/\S+/g, '[RPC]')); process.exitCode = 1; });
