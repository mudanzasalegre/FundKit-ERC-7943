import { setTimeout as sleep } from 'node:timers/promises';
export function receiptPolicyFromEnvironment(env = process.env) {
  return { confirmations: Number(env.FUNDKIT_CONFIRMATIONS ?? 1), finality: env.FUNDKIT_RECEIPT_FINALITY ?? 'confirmations', timeoutMs: Number(env.FUNDKIT_RECEIPT_TIMEOUT_MS ?? 600000) };
}
/** Receipt success, canonical execution block and optionally consensus safe/finalized tags.
 * Never infer per-transaction fees from block gasUsed or receipt position. No automatic resubmission.
 */
export async function waitVerifiedReceipt(provider, tx, { confirmations = 1, finality = 'confirmations', timeoutMs = 600000, pollMs = 3000 } = {}) {
  if (!Number.isInteger(confirmations) || confirmations < 1 || confirmations > 100 || !['confirmations','safe','finalized'].includes(finality) || !Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 3600000 || !Number.isInteger(pollMs) || pollMs < 1) throw new RangeError('Invalid receipt policy');
  const expectedChain = BigInt(await provider.send('eth_chainId', []));
  if (tx.chainId !== undefined && BigInt(tx.chainId) !== expectedChain) throw new Error('Transaction chain mismatch');
  const end = Date.now() + timeoutMs;
  const receipt = await tx.wait(confirmations, timeoutMs);
  if (!receipt || receipt.status !== 1 || receipt.hash.toLowerCase() !== tx.hash.toLowerCase()) throw new Error('Transaction did not produce the expected successful receipt');
  const verify = async () => {
    if (BigInt(await provider.send('eth_chainId', [])) !== expectedChain) throw new Error('RPC chain changed while confirming');
    const current = await provider.getTransactionReceipt(tx.hash);
    if (!current || current.status !== 1 || current.hash.toLowerCase() !== tx.hash.toLowerCase() || current.blockNumber !== receipt.blockNumber || current.blockHash !== receipt.blockHash) throw new Error('Receipt disappeared or changed; reconcile before retrying');
    const b = await provider.getBlock(receipt.blockNumber);
    if (!b || b.hash !== receipt.blockHash) throw new Error('Receipt block is not canonical; reconcile before retrying');
  };
  await verify();
  if (finality !== 'confirmations') {
    while (true) {
      const b = await provider.getBlock(finality);
      if (!b?.hash) throw new Error(`RPC did not return ${finality} block; no finality downgrade`);
      if (b.number >= receipt.blockNumber) {
        const canonicalFinality = await provider.getBlock(b.number);
        if (canonicalFinality?.hash !== b.hash || canonicalFinality?.number !== b.number) throw new Error('Finality tag is not canonical');
        await verify(); break;
      }
      if (Date.now() >= end) throw new Error(`Receipt not ${finality} before timeout; reconcile before retrying`);
      await sleep(Math.min(pollMs, Math.max(1, end - Date.now()))); await verify();
    }
  }
  return receipt;
}
