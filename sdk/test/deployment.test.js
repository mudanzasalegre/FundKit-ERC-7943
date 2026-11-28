import test from 'node:test';
import assert from 'node:assert/strict';
import { validateConfig } from '../../scripts/deploy.js';
import { id } from 'ethers';

const A = '0x0000000000000000000000000000000000000011';
const B = '0x0000000000000000000000000000000000000022';
const config = () => ({ chainId: '31337', salt: id('test'), fund: { name: 'test', symbol: 'FUND', settlementAsset: A, navSigner: A, custodySigner: B, identitySigner: A, feeRecipient: B, guardians: [A, B], threshold: '2', governanceDelay: '86400', navMaxAge: '3600', custodyMaxAge: '3600', mode: '0', subscriptionFeeBps: '25', redemptionFeeBps: '25', maturity: '0', offeringHash: id('terms') } });

test('Deployment config enforces institutional factory bounds before spending gas', () => {
  assert.equal(validateConfig(config()).config.threshold, 2n);
  for (const patch of [{ threshold: '1' }, { threshold: '3' }, { governanceDelay: '1' }, { governanceDelay: '2592001' }, { guardians: [A, A] }, { subscriptionFeeBps: '1001' }, { redemptionFeeBps: '1001' }, { navMaxAge: '0' }, { mode: '2' }, { name: 'a'.repeat(97) }]) {
    assert.throws(() => validateConfig({ ...config(), fund: { ...config().fund, ...patch } }));
  }
});
