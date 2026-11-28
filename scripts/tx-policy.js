import { simulateBudgetedTransaction, gasPolicyFromEnvironment } from '../sdk/src/gas-policy.js';
import { waitVerifiedReceipt, receiptPolicyFromEnvironment } from '../sdk/src/receipt-policy.js';

export async function deployEstimated(factory, signer, args, gasPolicy = gasPolicyFromEnvironment()) {
  const tx = { ...await factory.getDeployTransaction(...args), from: await signer.getAddress(), chainId: (await signer.provider.getNetwork()).chainId };
  const { budget } = await simulateBudgetedTransaction(signer.provider, tx, gasPolicy);
  return factory.connect(signer).deploy(...args, { gasLimit: budget.gasLimit, chainId: budget.chainId });
}
export async function sendEstimated(signer, tx, gasPolicy = gasPolicyFromEnvironment()) {
  tx = Object.freeze({ ...tx });
  const sender = await signer.getAddress();
  if (tx.from != null && tx.from.toLowerCase() !== sender.toLowerCase()) throw new Error('Signer differs from transaction sender');
  const prepared = { ...tx, from: sender, chainId: tx.chainId ?? (await signer.provider.getNetwork()).chainId };
  const { budget } = await simulateBudgetedTransaction(signer.provider, prepared, gasPolicy);
  if ((await signer.getAddress()).toLowerCase() !== sender.toLowerCase()) throw new Error('Signer changed during simulation');
  return signer.sendTransaction({ ...prepared, gasLimit: budget.gasLimit });
}
export function confirmEstimated(provider, tx, policy = receiptPolicyFromEnvironment()) {
  return waitVerifiedReceipt(provider, tx, policy);
}
