import test from 'node:test';
import assert from 'node:assert/strict';
import { economicExposure } from '../economic.js';
import { reconcile } from '../reconcile.js';

const base={totalSupply:100n*10n**18n,nav1e18:2n*10n**18n,availableLiquidity:60_000_000n,
  custodyAssets:175_000_000n,assetDecimals:6n,shareDecimals:18n,navUsable:true,custodyFresh:true};
const head={timestamp:1000};
const make=(rows=[])=>({requests:new Map(rows.map(([id,r])=>[id,r])),
  queues:new Map(rows.map(([id,,q])=>[id,q]))});
const red=(id,shares,status=1,deadline=0n,limit=0n)=>[id,{kind:'1',reserved:shares},{status,deadline,limit}];
test('cash, custody, and NAV are separate measures; escrow shares are not counted twice',()=>{
  const r=economicExposure(base,make([red('1',40n*10n**18n)]),head);
  assert.equal(r.navExposureAssets,'200000000');
  assert.equal(r.cashGapAgainstAllShares,'140000000');
  assert.equal(r.reportedCustodyGap,'25000000');
  assert.equal(r.pendingRedemptionGross,'80000000');
  assert.equal(r.pendingRedemptionCashGap,'20000000');
  assert.equal(r.independentSolvencyVerified,false);
});
test('deadline boundary and cancellations separate returnable shares from pending cash exposure',()=>{
  const s=make([red('1',10n*10n**18n,1,1000n),red('2',20n*10n**18n,1,999n),
    red('3',30n*10n**18n,4),red('4',0n),['5',{kind:'0',reserved:100n},{status:1,deadline:0n}]]);
  const r=economicExposure(base,s,head);
  assert.equal(r.pendingRedemptionShares,(10n*10n**18n).toString());
  assert.equal(r.refundableRedemptionShares,(50n*10n**18n).toString());
  assert.equal(r.pendingRedemptionGross,'20000000');
});
test('stale NAV or custody never creates a current economic assertion',()=>{
  const s=make([red('1',10n)]);
  const r=economicExposure({...base,navUsable:false},s,head);
  for(const k of ['navExposureAssets','reportedCustodyGap','pendingRedemptionGross','pendingRedemptionCashGap'])assert.equal(r[k],null);
  assert.equal(economicExposure({...base,custodyFresh:false},s,head).reportedCustodyGap,null);
});
test('sum of per-request floors differs from aggregate floor; handle full-width overflow without wrapping',()=>{
  const r=economicExposure({...base,assetDecimals:0,shareDecimals:0,nav1e18:5n*10n**17n,totalSupply:2n},make([red('1',1n),red('2',1n)]),head);
  assert.equal(r.navExposureAssets,'1');assert.equal(r.pendingRedemptionGross,'0');
  const max=(1n<<256n)-1n;
  const wide=economicExposure({...base,assetDecimals:18,shareDecimals:0,nav1e18:max,totalSupply:max},make([red('1',max)]),head);
  assert.equal(wide.aggregateExposureExceedsUint256,true);assert.equal(wide.overflowingRedemptionQuotes,1);
  assert.equal(wide.pendingRedemptionGross,(max*max).toString());
});
test('malformed valuation inputs reject rather than silently approximate',()=>{
  for(const assetDecimals of [-1,19,1.5,'6'])assert.throws(()=>economicExposure({...base,assetDecimals},make(),head));
  assert.throws(()=>economicExposure(base,make(),{timestamp:NaN}));
});
test('economic diagnostics are wired into a reconciled report without conflating illiquidity with insolvency',async()=>{
  const a=n=>'0x'+n.toString(16).padStart(40,'0'), h='0x'+'11'.repeat(32);
  const b={chainId:'31337',fundId:h,manager:a(1)};
  const state={...make(),supply:base.totalSupply,assets:0n,shares:0n,last:1,events:0,totals:{},
    balances:new Map([[a(2),base.totalSupply]])};
  const reader={snapshot:async()=>({...base,escrowAssets:0n,escrowShares:0n,managerAssets:base.availableLiquidity,
    managerShares:0n,treasuryAssets:base.availableLiquidity,treasury:b.manager,nextId:1n,topologyMatches:true,
    runtimeMatches:true,governanceMatches:true,registryStatus:2,navEpoch:1n}),
    balance:async()=>base.totalSupply,block:async()=>({hash:h}),assertBinding:async()=>{}};
  const r=await reconcile(reader,{ledger:{binding:b},state,head:{number:1,hash:h,timestamp:1000},tag:'latest',complete:true,rolledBack:0},{now:1000});
  assert.equal(r.ready,true);
  assert.equal(r.economic.cashGapAgainstAllShares,'140000000');
  assert.equal(r.economic.reportedCustodyGap,'25000000');
  assert.equal(r.economic.independentSolvencyVerified,false);
});

test('unsupported queue states with a reserve are explicitly separated from refundable and pending shares',()=>{
  const r=economicExposure(base,make([red('1',20n,2),red('2',30n,3)]),head);
  assert.equal(r.inconsistentRedemptionShares,'50');
  assert.equal(r.refundableRedemptionShares,'0');
  assert.equal(r.pendingRedemptionShares,'0');
});


test('redemption constraints use gross and per-request minimum, without double counting overlapping blockers',()=>{
  const unit=10n**18n;
  const s=make([red('1',40n*unit,1,1000n,90_000_000n),red('2',10n*unit,1,0n,1n),
    red('3',1n,1,0n,1n),red('4',100n*unit,1,999n),red('5',100n*unit,4)]);
  const r=economicExposure(base,s,head), b=r.redemptionBounds;
  assert.equal(b.pendingRequests,3);assert.equal(b.grossAssets,'100000000');
  assert.equal(b.zeroGross,1);assert.equal(b.minOutputImpossible,2);
  assert.equal(b.aboveCash,1);assert.equal(b.certainlyBlockedAtScenario,2);
  assert.equal(b.cashGap,'40000000');
  const combined=r.stressScenarios.find(x=>x.id==='combined');
  assert.equal(combined.availableCashAssets,'30000000');
  assert.equal(combined.redemptionBounds.grossAssets,'200000000');
  assert.equal(combined.redemptionBounds.cashGap,'170000000');
  assert.equal(combined.redemptionBounds.aboveCash,2);
  assert.equal(combined.redemptionBounds.certainlyBlockedAtScenario,3);
});
test('scenario NAV underflow and overflow are explicit, stale NAV never invents stress results',()=>{
  const s=make([red('1',1n)]), max=(1n<<256n)-1n;
  const high=economicExposure({...base,nav1e18:max},s,head);
  for(const x of high.stressScenarios.filter(x=>x.navMultiplierBps>10000)){
    assert.equal(x.validNav,false);assert.equal(x.redemptionBounds,null);
  }
  const low=economicExposure({...base,nav1e18:1n},s,head);
  assert.equal(low.stressScenarios[0].validNav,false);
  assert.equal(economicExposure({...base,navUsable:false},s,head).stressScenarios,null);
  assert.throws(()=>economicExposure(base,make([red('1',1n,1,0n,-1n)]),head));
});
