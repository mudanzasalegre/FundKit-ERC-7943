// Pure gas-policy helpers; no wallet, keys or external dependencies.
// EIP-7825 caps execution gas; EIP-8037 permits additional state gas after Amsterdam.
export const EXECUTION_GAS_CAP = 1n << 24n;
export const TOTAL_GAS_CAP = (1n << 32n) - 1n;
const modes = new Set(['auto', 'portable', 'amsterdam']);
const qty = (v, label) => {
  if (typeof v !== 'bigint' && !(typeof v === 'string' && /^(0|[1-9][0-9]{0,77})$/.test(v))) throw new TypeError(`Invalid ${label}`);
  const n = BigInt(v); if (n <= 0n || n >= 1n << 256n) throw new RangeError(`Invalid ${label}`); return n;
};
export function normalizeGasPolicy(policy = {}) {
  if (policy === null || typeof policy !== 'object' || Array.isArray(policy)) throw new TypeError('Invalid gas policy');
  if (Object.keys(policy).some(k => !['mode','marginBps','maxGas'].includes(k))) throw new TypeError('Unknown gas policy field');
  const mode = policy.mode ?? 'auto', marginBps = policy.marginBps ?? 2000;
  if (!modes.has(mode) || !Number.isInteger(marginBps) || marginBps < 0 || marginBps > 10000) throw new RangeError('Invalid gas mode/margin');
  return { mode, marginBps, maxGas: policy.maxGas === undefined ? TOTAL_GAS_CAP : qty(policy.maxGas, 'maxGas') };
}
export function gasPolicyFromEnvironment(env = process.env) {
  return normalizeGasPolicy({ mode: env.FUNDKIT_GAS_MODE ?? 'auto', marginBps: Number(env.FUNDKIT_GAS_MARGIN_BPS ?? 2000), ...(env.FUNDKIT_MAX_TX_GAS ? {maxGas: env.FUNDKIT_MAX_TX_GAS} : {}) });
}
export function paddedGas(estimate, marginBps) {
  const n = qty(estimate, 'gas estimate');
  if (!Number.isInteger(marginBps) || marginBps < 0 || marginBps > 10000) throw new RangeError('Invalid margin');
  return (n * (10000n + BigInt(marginBps)) + 9999n) / 10000n;
}
/** Read-only execution probe: same empty runtime, one constructor creates a fresh storage slot.
 * This tests a repriced state-creation estimate, not the complete Amsterdam specification.
 * It sends no transaction; RPC errors are fatal when Amsterdam support is required.
 */
export async function probeStateCreation(provider, from) {
  const base = await provider.estimateGas({ from, data: '0x60015060005060006000f3' });
  const write = await provider.estimateGas({ from, data: '0x600160005560006000f3' });
  const baseline = qty(base, 'baseline'), stateWrite = qty(write, 'state write');
  const delta = stateWrite - baseline;
  // Pre-Amsterdam ~22k; Nov 2026 Amsterdam draft ~110k. Broad interval, no fork claims by chain ID.
  return { baseline, stateWrite, delta, repriced: delta >= 80000n && delta <= 160000n };
}
/** Always estimate the actual payload and sender on the current RPC. Never silently clamp or retry a write. */
export async function estimateTransactionBudget(provider, tx, policy = {}) {
  tx = Object.freeze({ ...tx });
  const p = normalizeGasPolicy(policy);
  if (!tx?.from || tx.gasLimit !== undefined || tx.gas !== undefined || tx.authorizationList !== undefined
      || (tx.type != null && ![0, 1, 2].includes(tx.type))
      || ['blobs', 'blobVersionedHashes', 'maxFeePerBlobGas', 'kzg'].some(k => tx[k] !== undefined)) {
    throw new TypeError('Expected unsigned transaction with sender and no gas override, blob or delegation');
  }
  const chainBefore = BigInt(await provider.send('eth_chainId', []));
  if (tx.chainId !== undefined && BigInt(tx.chainId) !== chainBefore) throw new Error('Gas estimate chain mismatch');
  const block = await provider.getBlock('latest');
  if (!block?.hash) throw new Error('Gas budget block unavailable');
  const estimate = qty(await provider.estimateGas(tx), 'gas estimate');
  const gasLimit = paddedGas(estimate, p.marginBps);
  const blockGasLimit = qty(block.gasLimit, 'block gas limit');
  let probe;
  if (p.mode === 'amsterdam' || (p.mode === 'auto' && gasLimit > EXECUTION_GAS_CAP)) {
    probe = await probeStateCreation(provider, tx.from);
    if (!probe.repriced) throw new Error('RPC does not demonstrate Amsterdam state repricing; refusing Amsterdam gas budget');
  }
  const protocolCap = probe?.repriced ? TOTAL_GAS_CAP : EXECUTION_GAS_CAP;
  const maxGas = [protocolCap, blockGasLimit, p.maxGas].reduce((a,b) => a < b ? a : b);
  if (gasLimit > maxGas) throw new RangeError(`Estimated gas with margin (${gasLimit}) exceeds allowed budget (${maxGas}); review margin or split/replan the operation`);
  if (BigInt(await provider.send('eth_chainId', [])) !== chainBefore) throw new Error('RPC chain changed during estimation');
  const canonical = await provider.getBlock(block.number);
  if (!canonical || canonical.hash !== block.hash) throw new Error('RPC reorganized during gas budgeting; retry');
  return { estimate, gasLimit, maxGas, blockGasLimit, blockNumber: block.number, blockHash: block.hash, chainId: chainBefore, mode: p.mode, stateRepricingVerified: Boolean(probe?.repriced), ...(probe ? {stateProbe: probe} : {}) };
}

/** Simulate the actual padded budget on a canonical block before signing. Estimation is
 * not monotonic under every contract or fork; a padded gas limit is not itself proof of success.
 * RPC trust and state changes between simulation and inclusion remain external risks. */
export async function simulateBudgetedTransaction(provider, tx, policy = {}) {
  tx = Object.freeze({ ...tx });
  const budget = await estimateTransactionBudget(provider, tx, policy);
  const result = await provider.call({ ...tx, gasLimit: budget.gasLimit, blockTag: budget.blockNumber });
  if (typeof result !== 'string' || !/^0x(?:[0-9a-f]{2})*$/i.test(result)) throw new Error('Invalid simulation response');
  if (BigInt(await provider.send('eth_chainId', [])) !== budget.chainId) throw new Error('RPC chain changed during simulation');
  const canonical = await provider.getBlock(budget.blockNumber);
  if (canonical?.hash !== budget.blockHash) throw new Error('RPC reorganized during simulation; retry');
  return { result, gas: budget.estimate, gasLimit: budget.gasLimit, budget };
}
