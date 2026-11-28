import test from 'node:test';
import assert from 'node:assert/strict';
import { AbiCoder, Interface, Wallet, verifyTypedData } from 'ethers';
import { FundKitClient, abis, address, bytes32, createProvider, custodyTypedData, encodeSignedCustody, encodeSignedNav, identityTypedData, navTypedData, packIdentity, parseUnits, toJSON, typedDataHash, uint, unpackIdentity, validateDeployment } from '../src/index.js';

const A = '0x0000000000000000000000000000000000000011';
const B = '0x0000000000000000000000000000000000000022';
export const fund = { id: '0x' + '11'.repeat(32), name: 'Test', manager: A, share: B, settlementAsset: '0x0000000000000000000000000000000000000033', navOracle: A, custodyOracle: A, queue: B, compliance: A, identity: B, guardian: A, timelock: B };
const provider = { send: async () => '0x7a69' };
const client = () => new FundKitClient({ provider, chainId: '31337', fund });

test('financial integers reject lossy numbers, floats, negatives and exponent notation', () => {
  for (const input of [1, 9007199254740993, 1.1, '-1', '1.0', '1e18', '01', '+1', ' 1', '', null, {}, '1'.repeat(1000)]) assert.throws(() => uint(input));
  assert.equal(uint('900719925474099312345678'), 900719925474099312345678n);
  assert.equal(uint((1n << 256n) - 1n), (1n << 256n) - 1n);
  assert.throws(() => uint(1n << 256n));
  assert.equal(parseUnits('123.456789', 6), 123456789n);
  assert.throws(() => parseUnits('1.0000001', 6));
});

test('addresses, references and manifests reject malformed/ambiguous inputs', () => {
  assert.throws(() => address('0x0'));
  assert.throws(() => address('0x' + '00'.repeat(20)));
  assert.throws(() => bytes32('0x' + '00'.repeat(32)));
  assert.throws(() => validateDeployment({ chainId: '31337', funds: [fund, fund] }));
  assert.throws(() => validateDeployment({ chainId: 31337, funds: [fund] }));
  assert.equal(validateDeployment({ chainId: '31337', funds: [fund] }).funds[0].manager, A);
});

test('redeem calldata binds owner to sender and exact output constraint', () => {
  const sdk = client();
  const tx = sdk.prepare('redeem', { sender: A, receiver: B, shares: '123456789012345678901234', minAssetsOut: '1000001' });
  const decoded = sdk.manager.interface.parseTransaction(tx);
  assert.equal(decoded.name, 'redeem'); assert.equal(decoded.args[2], A); assert.equal(decoded.args.receiver, B);
  assert.equal(decoded.args.shares, 123456789012345678901234n); assert.equal(decoded.args.minAssetsOut, 1000001n);
  assert.equal(tx.chainId, 31337n); assert.equal(tx.value, 0n);
  assert.throws(() => sdk.prepare('redeem', { sender: A, receiver: B, shares: '1', minAssetsOut: '0', owner: B }));
});

test('allowance payloads are explicit exact amounts and can be revoked', () => {
  const sdk = client(); const iface = new Interface(['function approve(address spender,uint256 amount) returns(bool)']);
  const tx = sdk.prepare('approveAsset', { sender: A, amount: '1000000' });
  const decoded = iface.parseTransaction(tx);
  assert.equal(tx.to, fund.settlementAsset); assert.equal(decoded.args.spender, fund.manager); assert.equal(decoded.args.amount, 1000000n);
  assert.equal(iface.parseTransaction(sdk.prepare('approveShares', { sender: A, amount: '0' })).args.amount, 0n);
});

test('queued operations, cancellations and settlement ABI match generated contracts', () => {
  const sdk = client();
  const cases = [
    ['deposit', { sender: A, assets: '100', receiver: B, minSharesOut: '99' }, 'deposit'],
    ['requestDeposit', { sender: A, assets: '100', receiver: B, minSharesOut: '99', deadline: '2000000000' }, 'requestDeposit'],
    ['requestRedeem', { sender: A, shares: '100', receiver: B, minAssetsOut: '99', deadline: '2000000000' }, 'requestRedeem'],
    ['cancelDeposit', { sender: A, requestId: '1' }, 'cancelDeposit'],
    ['claimCanceledDeposit', { sender: A, requestId: '1' }, 'claimCanceledDeposit'],
    ['claimCanceledRedeem', { sender: A, requestId: '1' }, 'claimCanceledRedeem'],
    ['processDeposit', { sender: A, requestId: '1', output: '10', reference: fund.id }, 'processDeposit'],
    ['processRedeem', { sender: A, requestId: '1', output: '10', reference: fund.id }, 'processRedeem'],
  ];
  for (const [action, args, expected] of cases) assert.equal(sdk.manager.interface.parseTransaction(sdk.prepare(action, args)).name, expected);
  assert.equal(sdk.manager.interface.parseTransaction(sdk.prepare('cancelRedeem', { sender: A, requestId: '1' })).name, 'cancelRedeem');
  assert.equal(sdk.share.interface.parseTransaction(sdk.prepare('transfer', { sender: A, receiver: B, shares: '1' })).name, 'transfer');
  assert.throws(() => sdk.prepare('requestRedeem', { sender: A, shares: '1', receiver: B, minAssetsOut: '0', deadline: '0' }));
});

test('chain mismatch, sender mismatch and outside-fund target are rejected', async () => {
  await assert.rejects(new FundKitClient({ provider, chainId: '1', fund }).assertChain(), /Chain mismatch/);
  const sdk = client(), tx = sdk.prepare('deposit', { sender: A, receiver: A, assets: '1', minSharesOut: '1' });
  assert.throws(() => sdk.checkPrepared({ ...tx, chainId: 1n }));
  assert.throws(() => sdk.checkPrepared({ ...tx, value: 1n }));
  assert.throws(() => sdk.checkPrepared({ ...tx, to: '0x0000000000000000000000000000000000000044' }));
  await assert.rejects(sdk.sendPrepared({ getAddress: async () => B }, tx), /Signer differs/);
});

test('RPC transport only permits configured HTTP(S) with bounded timeout', () => {
  assert.throws(() => createProvider('file:///etc/passwd'));
  assert.throws(() => createProvider('http://localhost', { timeoutMs: 0 }));
  const p = createProvider('http://127.0.0.1:8545'); p.destroy();
});

test('identity packing is lossless and reserved bits/range violations reject', () => {
  const input = { jurisdiction: 65535n, tier: 255n, flags: 4294967295n, expiry: (1n << 40n) - 1n, providerId: 4294967295n };
  assert.deepEqual(unpackIdentity(packIdentity(input)), input);
  assert.throws(() => packIdentity({ ...input, tier: 256n }));
  assert.throws(() => unpackIdentity(1n << 128n));
});

test('NAV typed data separates chains/contracts and ABI blob verifies signer', async () => {
  const w = Wallet.createRandom();
  const input = { nav1e18: '1234567890123456789', timestamp: '1900000000', epoch: '4', validUntil: '1900003600', nonce: '123', sigDeadline: '1900001800' };
  const typed = navTypedData('31337', A, input), sig = await w.signTypedData(typed.domain, typed.types, typed.value);
  assert.equal(verifyTypedData(typed.domain, typed.types, typed.value, sig), w.address);
  assert.notEqual(typedDataHash(typed), typedDataHash(navTypedData('1', A, input)));
  assert.notEqual(typedDataHash(typed), typedDataHash(navTypedData('31337', B, input)));
  const [blob] = AbiCoder.defaultAbiCoder().decode(['tuple(tuple(uint256 nav1e18,uint64 timestamp,uint32 epoch,uint64 validUntil) nav,uint256 nonce,uint64 sigDeadline,uint8 v,bytes32 r,bytes32 s)'], encodeSignedNav(typed, sig));
  assert.equal(blob.nav.nav1e18, BigInt(input.nav1e18)); assert.equal(blob.nonce, 123n);
});

test('custody and identity signing helpers preserve on-chain nonce and decimal precision', async () => {
  const w = Wallet.createRandom();
  const typed = custodyTypedData('31337', A, { totalUnderlyingAssets: '9007199254740993333', asOfTimestamp: '1900000000', reportHash: fund.id, nonce: '5', sigDeadline: '1900000200' });
  const sig = await w.signTypedData(typed.domain, typed.types, typed.value);
  assert.equal(verifyTypedData(typed.domain, typed.types, typed.value, sig), w.address);
  assert.match(encodeSignedCustody(typed, sig), /^0x[0-9a-f]+$/);
  const payload = packIdentity({ jurisdiction: '724', tier: '1', flags: '1', expiry: '1901000000', providerId: '7' });
  const identity = identityTypedData('31337', B, { account: A, payload, nonce: (1n << 255n) + 5n, deadline: '1900003600' });
  assert.equal(identity.value.nonce, (1n << 255n) + 5n); assert.equal(identity.value.providerId, 7n);
  assert.equal(toJSON(identity).value.payload, payload.toString());
});

test('Permit-assisted redemptions preserve sender binding and ABI argument ordering', async () => {
  const sdk = client(); const wallet = Wallet.createRandom();
  const signature = await wallet.signMessage('local ABI construction only');
  const tx = sdk.prepare('redeemWithPermit', { sender: A, receiver: B, shares: '10', minAssetsOut: '3', permitDeadline: '1900000000', signature });
  const decoded = sdk.manager.interface.parseTransaction(tx);
  assert.equal(decoded.args[2], A); assert.equal(decoded.args[4], 1900000000n);
  const queued = sdk.manager.interface.parseTransaction(sdk.prepare('requestRedeemWithPermit', { sender: A, receiver: B, shares: '10', minAssetsOut: '3', deadline: '1900005000', permitDeadline: '1900000000', signature }));
  assert.equal(queued.args[3], 1900005000n); assert.equal(queued.args[4], 1900000000n);
  assert.throws(() => sdk.prepare('redeemWithPermit', { sender: A, receiver: B, shares: '10', minAssetsOut: '3', permitDeadline: '1900000000', signature: '0x1234' }));
});

test('Yield claim targets only the explicit configured module', () => {
  assert.throws(() => client().prepare('claimYield', { sender: A, receiver: B }));
  const sdk = new FundKitClient({ provider, chainId: '31337', fund: { ...fund, yield: '0x0000000000000000000000000000000000000044', yieldKind: 'accumulator' } });
  const tx = sdk.prepare('claimYield', { sender: A, receiver: B });
  assert.equal(tx.to, sdk.fund.yield);
  assert.equal(sdk.yield.interface.parseTransaction(tx).args[0], B);
});

test('Read context detects block replacement during a snapshot', async () => {
  const sdk = new FundKitClient({ provider: { getBlock: async () => ({ hash: '0xchanged' }) }, chainId: '31337', fund });
  await assert.rejects(sdk.verifyContext({ blockNumber: 1, blockHash: '0xoriginal' }), /reorganized/);
});

test('Prepared transaction verification rejects altered authority and noncanonical payloads', () => {
  const sdk = client();
  const original = sdk.prepare('approveAsset', { sender: A, amount: '10' });
  const approval = new Interface(['function approve(address,uint256) returns(bool)']);
  assert.throws(() => sdk.checkPrepared({ ...original, data: approval.encodeFunctionData('approve', [B, 10n]) }), /spender/);
  assert.throws(() => sdk.checkPrepared({ ...original, data: approval.encodeFunctionData('approve', [A, (1n << 256n) - 1n]) }), /Unlimited/);
  assert.throws(() => sdk.checkPrepared({ ...original, data: original.data + '00' }), /Noncanonical/);
  assert.throws(() => sdk.checkPrepared({ ...original, gasLimit: 1n }), /Unexpected/);
  assert.throws(() => sdk.checkPrepared({ ...original, to: fund.share, data: sdk.share.interface.encodeFunctionData('mint', [B, 10n]) }), /Unsupported/);
  const redeem = sdk.prepare('redeem', { sender: A, receiver: B, shares: '10', minAssetsOut: '0' });
  assert.throws(() => sdk.checkPrepared({ ...redeem, data: sdk.manager.interface.encodeFunctionData('redeem', [10n, B, B, 0n]) }), /owner/);
  assert.throws(() => sdk.prepare('approveAsset', { sender: A, amount: (1n << 256n) - 1n }), /Unlimited/);
});

test('Queued quotes use locked request fees and six-decimal scale, including redemption', async () => {
  const sdk = client();
  const ctx = { blockNumber: 1, blockHash: '0xblock', overrides: { blockTag: 1 } };
  sdk.context = async () => ctx; sdk.verifyContext = async () => {};
  let kind = 0n, amount = 100000000n, status = 1n;
  sdk.queue = { getRequest: async () => [{ status, amount, limit: 1n }, kind] };
  sdk.manager = {
    requestFeeBps: async () => 25n, conversionScale: async () => 10n ** 30n,
    navForFees: async () => ({ nav1e18: 2500000000000000000n, epoch: 7n }),
    escrowAssets: async () => amount, escrowShares: async () => amount,
    // A changed current subscription fee must never be read for this existing request.
    subscriptionFeeBps: async () => { throw new Error('Wrong current-fee path'); },
  };
  const deposit = await sdk.quoteRequest('1');
  assert.equal(deposit.output, 39900000000000000000n); assert.equal(deposit.fee, 250000n); assert.equal(deposit.feeBps, 25n);
  kind = 1n; amount = 10000000000000000000n;
  const redeem = await sdk.quoteRequest('2');
  assert.equal(redeem.output, 24937500n); assert.equal(redeem.fee, 62500n);
  status = 4n;
  await assert.rejects(sdk.quoteRequest('1'), /not pending/);
});

test('Queued quote rejects overflowing gross redemption even when the net would fit', async () => {
  const sdk = client();
  const ctx = { blockNumber: 1, blockHash: '0xblock', overrides: { blockTag: 1 } };
  sdk.context = async () => ctx; sdk.verifyContext = async () => {};
  let amount = (1n << 256n) - 1n, fee = 5000n, scale = 1n, nav = 2n, kind = 1n;
  sdk.queue = { getRequest: async () => [{ status: 1n, amount, limit: 0n }, kind] };
  sdk.manager = {requestFeeBps: async () => fee, conversionScale: async () => scale,
    navForFees: async () => ({nav1e18: nav, epoch: 1n}),
    escrowShares: async () => amount, escrowAssets: async () => amount};
  await assert.rejects(sdk.quoteRequest('1'), /gross redemption exceeds uint256/);
  nav = 1n;
  assert.equal((await sdk.quoteRequest('1')).output, amount - amount * fee / 10000n);
  fee = 10001n; await assert.rejects(sdk.quoteRequest('1'), /Invalid request fee/);
  fee = 0n; scale = 0n; await assert.rejects(sdk.quoteRequest('1'), /positive/);
  scale = 1n; nav = 0n; await assert.rejects(sdk.quoteRequest('1'), /positive/);
  nav = 1n; kind = 0n; scale = 2n;
  await assert.rejects(sdk.quoteRequest('1'), /exceeds uint256/);
});
