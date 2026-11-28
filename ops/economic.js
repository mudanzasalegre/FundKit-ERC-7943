// Indicative economic exposure, not an independent valuation or solvency opinion.
// All monetary outputs are raw settlement units, with exact arbitrary-precision arithmetic.
import { amount } from './ledger.js';
const MAX = (1n << 256n) - 1n;
const gap = (a,b) => a > b ? a-b : 0n;
const str = n => n.toString();
const decimal = n => {
  if (typeof n === 'bigint') n = Number(n);
  if (!Number.isSafeInteger(n) || n < 0 || n > 18) throw Error('Unsupported economic decimals');
  return n;
};
export function economicExposure(on, state, head) {
  const scale = 10n ** BigInt(18 + decimal(on.shareDecimals) - decimal(on.assetDecimals));
  const supply = amount(on.totalSupply), nav = amount(on.nav1e18), liquidity = amount(on.availableLiquidity);
  const custody = amount(on.custodyAssets);
  if (!Number.isSafeInteger(head.timestamp) || head.timestamp < 0) throw Error('Invalid economic checkpoint timestamp');
  let queuedShares = 0n, refundableShares = 0n, inconsistentShares = 0n, queuedGross = 0n, overflowingRequests = 0;
  const usable = on.navUsable === true && nav !== 0n;
  for (const [id,r] of state.requests) {
    if (r.kind !== '1' || amount(r.reserved) === 0n) continue;
    const q = state.queues.get(id);
    if (!q) throw Error('Missing economic queue entry');
    const shares = amount(r.reserved), deadline = amount(q.deadline);
    if (q.status === 4 || (q.status === 1 && deadline !== 0n && BigInt(head.timestamp) > deadline)) {
      refundableShares += shares; continue;
    }
    // Partial/processed state with a remaining manager reserve is not a supported lifecycle.
    if (q.status !== 1) { inconsistentShares += shares; continue; }
    queuedShares += shares;
    if (usable) {
      const gross = shares * nav / scale;
      queuedGross += gross;
      if (gross > MAX) overflowingRequests++;
    }
  }
  // Queued shares are still included in totalSupply; never add their NAV again.
  const gross = usable ? supply * nav / scale : null;
  const freshCustody = on.custodyFresh === true;
  return {
    scope:'indicative-at-pinned-block-not-solvency', valuationUsable:usable, custodyReportFresh:freshCustody,
    navExposureAssets:gross===null?null:str(gross),
    availableCashAssets:str(liquidity),
    cashGapAgainstAllShares:gross===null?null:str(gap(gross,liquidity)),
    reportedCustodyGap:gross===null||!freshCustody?null:str(gap(gross,custody)),
    pendingRedemptionShares:str(queuedShares), refundableRedemptionShares:str(refundableShares), inconsistentRedemptionShares:str(inconsistentShares),
    pendingRedemptionGross:usable?str(queuedGross):null,
    pendingRedemptionCashGap:usable?str(gap(queuedGross,liquidity)):null,
    overflowingRedemptionQuotes:usable?overflowingRequests:null,
    // A gross amount larger than uint256 cannot be executed in one contract call.
    aggregateExposureExceedsUint256:gross===null?null:gross>MAX,
    independentSolvencyVerified:false,
  };
}
