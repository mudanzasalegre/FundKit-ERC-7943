import test from 'node:test';
import http from 'node:http';
import { setTimeout as delay } from 'node:timers/promises';
import assert from 'node:assert/strict';
import { createApiServer } from '../server.js';
import { FundKitClient } from '../../sdk/src/index.js';

const A = '0x0000000000000000000000000000000000000011';
const B = '0x0000000000000000000000000000000000000022';
const fund = { id: '0x' + '11'.repeat(32), name: 'API test', manager: A, share: B, settlementAsset: B, navOracle: A, custodyOracle: A, queue: B, compliance: A, identity: B, guardian: A, timelock: B };
const base = new FundKitClient({ provider: { send: async () => '0x7a69' }, chainId: '31337', fund });

async function fixture(t, options = {}, overrides = {}) {
  const client = { fund, chainId: 31337n, assertChain: async () => {}, snapshot: async () => ({ totalSupply: 9007199254740993333n }), investor: async account => ({ account, shares: 123n }), request: async id => ({ id }), quote: async (action, amount) => ({ action, amount }), prepare: (...a) => base.prepare(...a), ...overrides };
  const server = createApiServer({ clients: new Map([[fund.id, client]]), ...options });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const url = `http://127.0.0.1:${server.address().port}`;
  t.after(async () => { server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); });
  return { url, client };
}
const txBody = () => ({ action: 'redeem', parameters: { sender: A, receiver: B, shares: '1000000000000000000', minAssetsOut: '900000' } });

test('API liveness and consistent bigint serialization', async t => {
  const { url } = await fixture(t);
  assert.equal((await fetch(url + '/healthz')).status, 200);
  const result = await fetch(url + `/v1/funds/${fund.id}`);
  assert.equal(result.headers.get('cache-control'), 'no-store');
  assert.equal((await result.json()).totalSupply, '9007199254740993333');
  assert.equal((await fetch(url + '/readyz')).status, 200);
});

test('API generates unsigned transactions only and binds redeem owner to sender', async t => {
  const { url } = await fixture(t);
  const response = await fetch(url + `/v1/funds/${fund.id}/transactions`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(txBody()) });
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.requiresWalletSignature, true); assert.equal(body.simulated, false); assert.equal(body.transaction.from, A);
  const decoded = base.manager.interface.parseTransaction(body.transaction);
  assert.equal(decoded.args[2], A); assert.equal(decoded.args.receiver, B);
  assert.equal(body.transaction.chainId, '31337');
});

test('API rejects arbitrary/admin actions, caller target injection and numeric amounts', async t => {
  const { url } = await fixture(t);
  const bodies = [{ action: 'processRedeem', parameters: {} }, { ...txBody(), to: A }, { action: 'redeem', parameters: { ...txBody().parameters, shares: 100 } }, { action: 'eth_sendRawTransaction', parameters: {} }, { action: 'redeem', parameters: { ...txBody().parameters, owner: B } }];
  for (const body of bodies) {
    const response = await fetch(url + `/v1/funds/${fund.id}/transactions`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
    assert.equal(response.status, 400);
  }
});

test('API bearer token and CORS require exact configured values', async t => {
  const token = 't'.repeat(40), { url } = await fixture(t, { token, allowedOrigins: ['https://fund.example'] });
  assert.equal((await fetch(url + '/v1/funds')).status, 401);
  assert.equal((await fetch(url + '/v1/funds', { headers: { authorization: `Bearer ${token}` } })).status, 200);
  assert.equal((await fetch(url + '/v1/funds', { headers: { origin: 'https://evil.example', authorization: `Bearer ${token}` } })).status, 403);
  const allowed = await fetch(url + '/v1/funds', { headers: { origin: 'https://fund.example', authorization: `Bearer ${token}` } });
  assert.equal(allowed.headers.get('access-control-allow-origin'), 'https://fund.example');
  assert.throws(() => createApiServer({ clients: new Map([[fund.id, {}]]), allowedOrigins: ['*'] }));
});

test('API rate limits connection IP and ignores spoofed forwarding headers', async t => {
  const { url } = await fixture(t, { rateLimit: 2 });
  assert.equal((await fetch(url + '/healthz')).status, 200);
  assert.equal((await fetch(url + '/healthz')).status, 200);
  const response = await fetch(url + '/healthz', { headers: { 'x-forwarded-for': '1.2.3.4' } });
  assert.equal(response.status, 429); assert.ok(response.headers.has('retry-after'));
});

test('API rejects oversized, malformed, wrong-type and compressed bodies', async t => {
  const { url } = await fixture(t, { maxBodyBytes: 256 });
  const endpoint = url + `/v1/funds/${fund.id}/transactions`;
  assert.equal((await fetch(endpoint, { method: 'POST', headers: { 'content-type': 'text/plain' }, body: '{}' })).status, 415);
  assert.equal((await fetch(endpoint, { method: 'POST', headers: { 'content-type': 'application/json' }, body: '{bad' })).status, 400);
  assert.equal((await fetch(endpoint, { method: 'POST', headers: { 'content-type': 'application/json' }, body: 'x'.repeat(300) })).status, 413);
  assert.equal((await fetch(endpoint, { method: 'POST', headers: { 'content-type': 'application/json', 'content-encoding': 'gzip' }, body: '{}' })).status, 415);
});

test('API upstream failures and timeouts do not leak RPC URLs or stack traces', async t => {
  const failure = await fixture(t, {}, { snapshot: async () => { throw new Error('https://secret:password@rpc.example/API_KEY'); } });
  const response = await fetch(failure.url + `/v1/funds/${fund.id}`);
  assert.equal(response.status, 503); assert.doesNotMatch(await response.text(), /password|API_KEY|rpc.example/);
  const timeout = await fixture(t, { timeoutMs: 30 }, { snapshot: () => new Promise(() => {}) });
  assert.equal((await fetch(timeout.url + `/v1/funds/${fund.id}`)).status, 504);
});

test('API rejects unknown fund, duplicate quote fields and unsupported methods', async t => {
  const { url } = await fixture(t);
  assert.equal((await fetch(url + '/v1/funds/0x' + '22'.repeat(32))).status, 404);
  assert.equal((await fetch(url + `/v1/funds/${fund.id}/quote?action=deposit&amount=1&amount=2`)).status, 400);
  assert.equal((await fetch(url + `/v1/funds/${fund.id}`, { method: 'DELETE' })).status, 405);
});


test('Timed out upstream calls retain concurrency slots until the work settles', async t => {
  const releases = [];
  const { url } = await fixture(t, { maxActive: 2, timeoutMs: 30 }, { snapshot: () => new Promise(resolve => releases.push(resolve)) });
  assert.equal((await fetch(url + `/v1/funds/${fund.id}`)).status, 504);
  assert.equal((await fetch(url + `/v1/funds/${fund.id}`)).status, 504);
  assert.equal((await fetch(url + '/healthz')).status, 503);
  for (const release of releases) release({ done: true });
  await delay(5);
  assert.equal((await fetch(url + '/healthz')).status, 200);
});

test('Expired IP buckets recover when the rate table has reached its capacity', async t => {
  const { url } = await fixture(t, { maxRateBuckets: 2, windowMs: 50 });
  const get = localAddress => new Promise((resolve, reject) => {
    const req = http.get(url + '/healthz', { localAddress, agent: false }, res => { res.resume(); res.once('end', () => resolve(res.statusCode)); });
    req.once('error', reject);
  });
  assert.equal(await get('127.0.0.1'), 200);
  assert.equal(await get('127.0.0.2'), 200);
  assert.equal(await get('127.0.0.3'), 503);
  await delay(60);
  assert.equal(await get('127.0.0.3'), 200);
});

test('API exposes locked-fee request quotes as read-only data', async t => {
  const { url } = await fixture(t, {}, { quoteRequest: async requestId => ({ requestId, feeBps: 25n, output: 3990000000000000000n, executable: false }) });
  const response = await fetch(url + `/v1/funds/${fund.id}/requests/12/quote`);
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { requestId: '12', feeBps: '25', output: '3990000000000000000', executable: false });
});


test('API estimates only a prepared unsigned transaction and exposes no guarantee', async t => {
  let simulated;
  const { url } = await fixture(t, {}, { simulate: async tx => {
    simulated = tx; return { result:'0x', gas:100001n, gasLimit:120002n, budget:{chainId:31337n, stateRepricingVerified:false} };
  }});
  const response = await fetch(url + `/v1/funds/${fund.id}/transactions/estimate`, {method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(txBody())});
  assert.equal(response.status,200);
  const body = await response.json();
  assert.equal(body.requiresWalletSignature,true);assert.equal(body.guaranteed,false);
  assert.equal(body.gasLimit,'120002'); assert.equal(simulated.from,A);
  assert.equal(base.manager.interface.parseTransaction(simulated).args[2],A);
});
