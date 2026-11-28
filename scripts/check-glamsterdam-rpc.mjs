import { pathToFileURL } from 'node:url';

// Non-broadcasting capability check. A repricing fingerprint is not a full fork certification.
export const BASE_INIT = '0x60015060005060006000f3';
export const WRITE_INIT = '0x600160005560006000f3';
const quantity = (v) => {
  if (typeof v !== 'string' || !/^0x(?:0|[1-9a-f][0-9a-f]*)$/i.test(v) || v.length > 66) throw new Error('Invalid RPC quantity');
  return BigInt(v);
};
export function pricingMatches(delta, fork) {
  if (!['cancun', 'osaka', 'amsterdam'].includes(fork)) throw new Error('Unknown expected fork');
  return fork === 'amsterdam' ? delta >= 80000n && delta <= 160000n : delta >= 15000n && delta <= 35000n;
}
export function createReadOnlyRpc(url, { timeoutMs = 15000, fetcher = fetch } = {}) {
  const parsed = new URL(url);
  if (parsed.protocol !== 'https:' && !(parsed.protocol === 'http:' && ['localhost','127.0.0.1','[::1]'].includes(parsed.hostname))) throw new Error('Use HTTPS or a loopback HTTP RPC');
  if (parsed.username || parsed.password || !Number.isInteger(timeoutMs) || timeoutMs < 100 || timeoutMs > 60000) throw new Error('Invalid RPC options');
  let id = 0;
  return async (method, params) => {
    if (!['eth_chainId','eth_getBlockByNumber','eth_estimateGas','web3_clientVersion'].includes(method)) throw new Error('RPC method not allowed');
    const requestId = ++id;
    const response = await fetcher(parsed.href, { method:'POST', headers:{'content-type':'application/json'}, redirect:'error', signal:AbortSignal.timeout(timeoutMs), body:JSON.stringify({jsonrpc:'2.0',id:requestId,method,params}) });
    if (!response.ok) throw new Error(`RPC HTTP failure (${response.status})`);
    const result = await response.json();
    if (result.jsonrpc !== '2.0' || result.id !== requestId || result.error || !Object.hasOwn(result,'result')) throw new Error(`RPC rejected ${method}`);
    return result.result;
  };
}
export async function checkForkPricing(rpc, { fork = 'amsterdam', chainId, from } = {}) {
  const expected = BigInt(chainId);
  if (expected <= 0n || expected >= 1n << 256n) throw new Error('Invalid expected chain ID');
  if (from !== undefined && !/^0x[0-9a-f]{40}$/i.test(from)) throw new Error('Invalid probe sender');
  if (quantity(await rpc('eth_chainId',[])) !== expected) throw new Error('RPC chain mismatch');
  const block = await rpc('eth_getBlockByNumber',['latest',false]);
  if (!block || !/^0x[0-9a-f]{64}$/i.test(block.hash ?? '')) throw new Error('Latest execution block unavailable');
  quantity(block.number);
  const tx = (data) => ({ ...(from ? {from}:{}), data });
  const baseline = quantity(await rpc('eth_estimateGas',[tx(BASE_INIT)]));
  const stateWrite = quantity(await rpc('eth_estimateGas',[tx(WRITE_INIT)]));
  const delta = stateWrite-baseline;
  if (!pricingMatches(delta,fork)) throw new Error(`State-creation pricing does not match expected ${fork} family (delta ${delta})`);
  if (quantity(await rpc('eth_chainId',[])) !== expected) throw new Error('RPC chain changed during probe');
  const canonical = await rpc('eth_getBlockByNumber',[block.number,false]);
  if (canonical?.hash !== block.hash || canonical?.number !== block.number) throw new Error('Probe block reorganized');
  const client = await rpc('web3_clientVersion',[]);
  return {chainId:expected.toString(), expectedFork:fork, blockNumber:quantity(block.number).toString(), blockHash:block.hash, baseline:baseline.toString(), stateWrite:stateWrite.toString(), delta:delta.toString(), client:String(client).slice(0,256), pricingFingerprint:true, fullForkCertified:false, broadcast:false};
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const {FUNDKIT_RPC_URL:url,FUNDKIT_EXPECT_CHAIN_ID:chainId,FUNDKIT_PROBE_FROM:from,FUNDKIT_EXPECT_FORK:fork='amsterdam'}=process.env;
    if (!url || !chainId) throw new Error('Set FUNDKIT_RPC_URL and FUNDKIT_EXPECT_CHAIN_ID; optional FUNDKIT_PROBE_FROM and FUNDKIT_EXPECT_FORK');
    console.log(JSON.stringify(await checkForkPricing(createReadOnlyRpc(url),{chainId,from:from||undefined,fork}),null,2));
  } catch(error) { console.error(String(error.message).replace(/https?:\/\/\S+/g,'[RPC]')); process.exitCode=1; }
}
