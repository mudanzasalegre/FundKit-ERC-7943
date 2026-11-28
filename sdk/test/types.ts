import { FundKitClient, createProvider, packIdentity, navTypedData, type FundAddresses, type PreparedTransaction, type Quote } from '../src/index.js';

const a = '0x0000000000000000000000000000000000000011';
const fund: FundAddresses = { id: `0x${'11'.repeat(32)}`, name: 'types', manager: a, share: a, settlementAsset: a, navOracle: a, custodyOracle: a, queue: a, compliance: a, identity: a, guardian: a, timelock: a };
const client = new FundKitClient({ provider: createProvider('http://127.0.0.1:8545'), chainId: '31337', fund });
const tx: PreparedTransaction = client.prepare('redeem', { sender: a, receiver: a, shares: 10n, minAssetsOut: '1' });
const quote: Promise<Quote> = client.quote('deposit', '1000000');
void tx; void quote;
packIdentity({ jurisdiction: '1', tier: '2', flags: '1', expiry: 1n, providerId: '7' });
navTypedData('31337', a, { nav1e18: '1000000000000000000', timestamp: '12345', epoch: '1', validUntil: '12346', nonce: '0', sigDeadline: '12346' });
// @ts-expect-error Financial quantities cannot be JavaScript numbers.
client.prepare('deposit', { sender: a, receiver: a, assets: 1.2, minSharesOut: '0' });
// @ts-expect-error SDK binds redemption owner to sender; callers cannot provide a different owner.
client.prepare('redeem', { sender: a, receiver: a, owner: a, shares: '1', minAssetsOut: '0' });
// @ts-expect-error Quote must use a known operation.
client.quote('swap', '1');
