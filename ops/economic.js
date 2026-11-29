// Indicative economic exposure, not an independent valuation or solvency opinion.
// All monetary outputs are raw settlement units, with exact arbitrary-precision arithmetic.
import { amount } from './ledger.js';
const MAX = (1n << 256n) - 1n;
const gap = (a,b) => a > b ? a-b : 0n;
const str = n => n.toString();
// Deterministic scenarios, not forecasts. Never assume external assets are immediately liquid.
const STRESS = Object.freeze([
  ['nav-down-50',5000n,10000n], ['cash-down-50',10000n,5000n],
  ['nav-up-50',15000n,10000n], ['combined',20000n,5000n],
]);
function redemptionBounds(pending, nav, cash, scale) {
  let grossTotal=0n, zeroGross=0, overflow=0, minOutputImpossible=0, aboveCash=0, blocked=0;
  for(const {shares,limit} of pending){
    const gross=shares*nav/scale;
    grossTotal+=gross;
    const zero=gross===0n, wide=gross>MAX, slippage=gross<limit, illiquid=gross>cash;
    if(zero)zeroGross++;
    if(wide)overflow++;
    if(slippage)minOutputImpossible++;
    if(illiquid)aboveCash++;
    if(zero||wide||slippage||illiquid)blocked++;
  }
  return {pendingRequests:pending.length,grossAssets:str(grossTotal),cashGap:str(gap(grossTotal,cash)),
    zeroGross,overflow,minOutputImpossible,aboveCash,certainlyBlockedAtScenario:blocked};
}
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
  let queuedShares = 0n, refundableShares = 0n, inconsistentShares = 0n;
  const pending = [];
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
    pending.push({shares,limit:amount(q.limit)});
  }
  // Queued shares are still included in totalSupply; never add their NAV again.
  const gross = usable ? supply * nav / scale : null;
  const freshCustody = on.custodyFresh === true;
  const bounds = usable ? redemptionBounds(pending,nav,liquidity,scale) : null;
  const stress = usable ? STRESS.map(([id,navBps,cashBps])=>{
    const scenarioNav=nav*navBps/10000n, scenarioCash=liquidity*cashBps/10000n;
    // An unrepresentable or zero NAV is not a valid contract-price scenario.
    const valid=scenarioNav>0n&&scenarioNav<=MAX;
    return {id,navMultiplierBps:Number(navBps),cashMultiplierBps:Number(cashBps),
      nav1e18:str(scenarioNav),availableCashAssets:str(scenarioCash),validNav:valid,
      redemptionBounds:valid?redemptionBounds(pending,scenarioNav,scenarioCash,scale):null};
  }) : null;
  return {
    scope:'indicative-at-pinned-block-not-solvency', valuationUsable:usable, custodyReportFresh:freshCustody,
    navExposureAssets:gross===null?null:str(gross),
    availableCashAssets:str(liquidity),
    cashGapAgainstAllShares:gross===null?null:str(gap(gross,liquidity)),
    reportedCustodyGap:gross===null||!freshCustody?null:str(gap(gross,custody)),
    pendingRedemptionShares:str(queuedShares), refundableRedemptionShares:str(refundableShares), inconsistentRedemptionShares:str(inconsistentShares),
    pendingRedemptionGross:bounds?.grossAssets??null,
    pendingRedemptionCashGap:bounds?.cashGap??null,
    overflowingRedemptionQuotes:bounds?.overflow??null,
    // Gross is an upper bound on net payout, and the manager requires gross liquidity.
    // These are necessary constraints only, not executable quotes or a solvency claim.
    redemptionBounds:bounds, stressScenarios:stress,
    // A gross amount larger than uint256 cannot be executed in one contract call.
    aggregateExposureExceedsUint256:gross===null?null:gross>MAX,
    independentSolvencyVerified:false,
  };
}
