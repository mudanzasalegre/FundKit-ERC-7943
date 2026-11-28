import { AbiCoder, Contract, FetchRequest, Interface, JsonRpcProvider, Signature, ZeroAddress, formatUnits, parseUnits } from 'ethers';
import { abis } from './abi.generated.js';
import { address, bytes32, exactKeys, positive, toJSON, uint } from './validation.js';

export { abis, address, bytes32, exactKeys, formatUnits, parseUnits, positive, toJSON, uint };
export * from './typed-data.js';
export * from './gas-policy.js';
export * from './receipt-policy.js';
import { simulateBudgetedTransaction, normalizeGasPolicy } from './gas-policy.js';

const ADDRESS_KEYS = ['manager', 'share', 'settlementAsset', 'navOracle', 'custodyOracle', 'queue', 'compliance', 'identity', 'guardian', 'timelock', 'roles', 'freeze', 'forced', 'documents', 'proofs', 'yield', 'feeManager', 'custodyVault', 'corporateActions', 'jurisdictionProfiles', 'lens', 'emergencyPause'];

const tokenAbi = [
  'function balanceOf(address) view returns (uint256)',
  'function allowance(address,address) view returns (uint256)',
  'function decimals() view returns (uint8)',
  'function approve(address,uint256) returns (bool)',
];

/** HTTP RPC provider with finite transport timeout and no batching. RPC URL is operator configuration, never user input. */
export function createProvider(rpcUrl, { timeoutMs = 5000 } = {}) {
  const url = new URL(rpcUrl);
  if (url.protocol !== 'https:' && !(url.protocol === 'http:' && ['localhost','127.0.0.1','[::1]'].includes(url.hostname))) throw new TypeError('RPC must use HTTPS or loopback HTTP');
  if (!Number.isInteger(timeoutMs) || timeoutMs < 100 || timeoutMs > 60000) throw new RangeError('Invalid RPC timeout');
  const request = new FetchRequest(url.href);
  request.timeout = timeoutMs;
  return new JsonRpcProvider(request, undefined, { batchMaxCount: 1, cacheTimeout: -1 });
}

/** Strict canonical manifest. Address mapping comes from a reviewed deployment, never discovery from a request body. */
export function validateDeployment(manifest) {
  if (!manifest || typeof manifest !== 'object') throw new TypeError('Deployment manifest is required');
  const chainId = positive(manifest.chainId, 256, 'chainId');
  if (!Array.isArray(manifest.funds) || !manifest.funds.length || manifest.funds.length > 100) throw new TypeError('Manifest needs 1–100 funds');
  const seen = new Set();
  const funds = manifest.funds.map(fund => {
    bytes32(fund.id, 'fund id');
    if (seen.has(fund.id.toLowerCase())) throw new TypeError('Duplicate fund id');
    seen.add(fund.id.toLowerCase());
    if (typeof fund.name !== 'string' || fund.name.length > 128) throw new TypeError('Invalid fund name');
    const parsed = { ...fund, id: fund.id.toLowerCase() };
    for (const key of ['manager', 'share', 'settlementAsset', 'navOracle', 'custodyOracle', 'queue', 'compliance', 'identity', 'guardian', 'timelock']) parsed[key] = address(fund[key], key);
    for (const key of ADDRESS_KEYS) if (parsed[key] !== undefined) parsed[key] = address(parsed[key], key);
    if (parsed.yieldKind !== undefined && !['accumulator', 'snapshot'].includes(parsed.yieldKind)) throw new TypeError('Invalid yield kind');
    return Object.freeze(parsed);
  });
  return Object.freeze({ ...manifest, chainId, funds: Object.freeze(funds) });
}

/** @typedef {{chainId: bigint, from?:string, to:string, data:string, value:bigint}} PreparedTransaction */

/** FundKit client. Amounts are base units represented by bigint or integer decimal strings. */
export class FundKitClient {
  constructor({ provider, chainId, fund, gasPolicy = {}, blockTag = 'latest' }) {
    if (!provider) throw new TypeError('provider is required');
    this.provider = provider;
    this.gasPolicy = Object.freeze(normalizeGasPolicy(gasPolicy));
    if (!['latest', 'safe', 'finalized'].includes(blockTag)) throw new TypeError('Invalid read block tag');
    this.blockTag = blockTag;
    this.chainId = positive(chainId, 256, 'chainId');
    this.fund = validateDeployment({ chainId: this.chainId, funds: [fund] }).funds[0];
    this.manager = new Contract(this.fund.manager, abis.FundManager, provider);
    this.share = new Contract(this.fund.share, abis.CompliantFundShare, provider);
    this.asset = new Contract(this.fund.settlementAsset, tokenAbi, provider);
    this.nav = new Contract(this.fund.navOracle, abis.NavOracle, provider);
    this.custody = new Contract(this.fund.custodyOracle, abis.CustodyOracle, provider);
    this.queue = new Contract(this.fund.queue, abis.SettlementQueue, provider);
    this.identity = new Contract(this.fund.identity, abis.IdentityAttestation, provider);
    this.yield = this.fund.yield ? new Contract(this.fund.yield, abis[this.fund.yieldKind === 'snapshot' ? 'SnapshotModule' : 'YieldAccumulator'], provider) : undefined;
  }

  async assertChain() {
    // Avoid static-network caches: a wallet/RPC can change network during a session.
    const actual = this.provider.send ? BigInt(await this.provider.send('eth_chainId', [])) : (await this.provider.getNetwork()).chainId;
    if (actual !== this.chainId) throw new Error(`Chain mismatch: expected ${this.chainId}, received ${actual}`);
  }

  async context() {
    await this.assertChain();
    const block = await this.provider.getBlock(this.blockTag);
    if (!block?.hash) throw new Error(`Requested ${this.blockTag} block unavailable`);
    return { blockNumber: block.number, blockHash: block.hash, timestamp: BigInt(block.timestamp), overrides: { blockTag: block.number } };
  }

  async verifyContext(ctx) {
    const block = await this.provider.getBlock(ctx.blockNumber);
    if (!block || block.hash !== ctx.blockHash) throw new Error('Chain reorganized during read; retry at a stable block');
    await this.assertChain();
  }

  /** Read all components at the same block. Values reflect attested NAV, not independently verified asset value. */
  async snapshot() {
    const ctx = await this.context();
    const o = ctx.overrides;
    const [supply, decimals, assetDecimals, mode, paused, treasury, escrowAssets, escrowShares, liquidity, subscriptionsOpen, nav, custody, custodyMaxAge, subscriptionFeeBps, redemptionFeeBps, transferPaused, fundOpsPaused, oraclePaused] = await Promise.all([
      this.share.totalSupply(o), this.share.decimals(o), this.asset.decimals(o), this.manager.mode(o), this.manager.paused(o), this.manager.treasury(o),
      this.manager.totalEscrowAssets(o), this.manager.totalEscrowShares(o), this.manager.availableLiquidity(o), this.manager.subscriptionsOpen(o),
      this.nav.latest(o), this.custody.latest(o), this.manager.custodyMaxAgeSeconds(o), this.manager.subscriptionFeeBps(o), this.manager.redemptionFeeBps(o),
      this.share.transfersPaused(o), this.share.fundOpsPaused(o), this.share.oraclePaused(o),
    ]);
    const custodyFresh = await this.custody.isFresh(custodyMaxAge, o);
    let navUsable = false;
    try { await this.manager.navForFees(o); navUsable = true; } catch { /* Fail closed if valuation/custody is unusable. */ }
    await this.verifyContext(ctx);
    return {
      id: this.fund.id, name: this.fund.name, chainId: this.chainId,
      blockNumber: ctx.blockNumber, blockHash: ctx.blockHash, timestamp: ctx.timestamp,
      manager: this.fund.manager, share: this.fund.share, settlementAsset: this.fund.settlementAsset,
      shareDecimals: Number(decimals), assetDecimals: Number(assetDecimals), totalSupply: supply,
      mode: Number(mode), paused, navUsable, transferPaused, fundOpsPaused, oraclePaused, subscriptionsOpen,
      treasury, escrowAssets, escrowShares, availableLiquidity: liquidity, subscriptionFeeBps, redemptionFeeBps,
      nav: { nav1e18: nav.nav1e18, timestamp: nav.timestamp, epoch: nav.epoch, validUntil: nav.validUntil },
      custody: { totalUnderlyingAssets: custody.totalUnderlyingAssets, asOfTimestamp: custody.asOfTimestamp, reportHash: custody.reportHash, fresh: custodyFresh },
    };
  }

  async investor(account) {
    account = address(account, 'account');
    const ctx = await this.context(); const o = ctx.overrides;
    const [shares, assets, frozen, canSend, canReceive, shareAllowance, assetAllowance] = await Promise.all([
      this.share.balanceOf(account, o), this.asset.balanceOf(account, o), this.share.getFrozenTokens(account, o), this.share.canSend(account, o),
      this.share.canReceive(account, o), this.share.allowance(account, this.fund.manager, o), this.asset.allowance(account, this.fund.manager, o),
    ]);
    await this.verifyContext(ctx);
    return { account, blockNumber: ctx.blockNumber, blockHash: ctx.blockHash, shares, assets, frozen, unfrozen: shares > frozen ? shares - frozen : 0n, canSend, canReceive, shareAllowance, assetAllowance };
  }

  async quote(action, amount) {
    if (!['deposit', 'redeem'].includes(action)) throw new TypeError('Quote action must be deposit or redeem');
    amount = positive(amount);
    const ctx = await this.context();
    const output = action === 'deposit' ? await this.manager.previewDeposit(amount, ctx.overrides) : await this.manager.previewRedeem(amount, ctx.overrides);
    await this.verifyContext(ctx);
    return { action, input: amount, output, blockNumber: ctx.blockNumber, blockHash: ctx.blockHash, executable: false };
  }

  async request(requestId) {
    requestId = positive(requestId, 256, 'requestId');
    const ctx = await this.context(); const o = ctx.overrides;
    const [r, kind, assets, shares, payer, receiver, feeBps] = await Promise.all([
      this.queue.getRequest(requestId, o), this.manager.requestKind(requestId, o), this.manager.escrowAssets(requestId, o),
      this.manager.escrowShares(requestId, o), this.manager.depositPayer(requestId, o), this.manager.redeemReceiver(requestId, o), this.manager.requestFeeBps(requestId, o),
    ]);
    const req = r.r ?? r.req ?? r.request ?? r[0] ?? r;
    await this.verifyContext(ctx);
    return { id: requestId, kind: Number(kind), account: req.account, amount: req.amount, limit: req.limit, deadline: req.deadline, status: Number(req.status), escrowAssets: assets, escrowShares: shares, payer, receiver, feeBps, blockNumber: ctx.blockNumber, blockHash: ctx.blockHash };
  }

  /** Indicative settlement output using the fee agreed when the request was created. */
  async quoteRequest(requestId) {
    requestId = positive(requestId, 256, 'requestId');
    const ctx = await this.context(); const o = ctx.overrides;
    const [entry, feeBps, scale, nav] = await Promise.all([
      this.queue.getRequest(requestId, o), this.manager.requestFeeBps(requestId, o), this.manager.conversionScale(o), this.manager.navForFees(o),
    ]);
    const request = entry.r ?? entry[0], kind = Number(entry.kind ?? entry[1]);
    if (Number(request.status) !== 1 || request.amount === 0n || ![0, 1].includes(kind)) throw new Error('Request is not pending');
    const reserve = kind === 0 ? await this.manager.escrowAssets(requestId, o) : await this.manager.escrowShares(requestId, o);
    if (reserve !== request.amount) throw new Error('Request reserve does not match pending amount');
    // Mirror the uint256 intermediate quotient enforced by Math512, not just the net output.
    positive(scale); positive(nav.nav1e18); positive(request.amount);
    if (uint(feeBps, 16, 'request fee') > 10000n) throw new RangeError('Invalid request fee');
    let fee, output;
    if (kind === 0) {
      fee = request.amount * feeBps / 10000n;
      output = (request.amount - fee) * scale / nav.nav1e18;
    } else {
      const gross = uint(request.amount * nav.nav1e18 / scale, 256, 'gross redemption');
      fee = gross * feeBps / 10000n;
      output = gross - fee;
    }
    uint(output); await this.verifyContext(ctx);
    return { requestId, kind, input: request.amount, output, fee, feeBps, navEpoch: nav.epoch, minOutput: request.limit, limitSatisfied: output >= request.limit && output > 0n, blockNumber: ctx.blockNumber, blockHash: ctx.blockHash, executable: false };
  }

  async pendingYield(account) {
    if (!this.yield) throw new Error('No yield module is configured in this manifest');
    account = address(account, 'account');
    const ctx = await this.context();
    const pending = await this.yield.pending(account, ctx.overrides);
    await this.verifyContext(ctx);
    return { account, pending, blockNumber: ctx.blockNumber, blockHash: ctx.blockHash };
  }

  /**
   * Build a transaction for explicit user signing. Does not estimate success or broadcast.
   * Redeem always binds owner to sender. Approvals are exact amounts; never implicitly unlimited.
   */
  prepare(action, args) {
    let target = this.fund.manager, iface = this.manager.interface, method, params;
    const sender = address(args?.sender, 'sender');
    const a = args;
    switch (action) {
      case 'approveAsset':
      case 'approveShares':
        exactKeys(a, ['sender', 'amount']);
        target = action === 'approveAsset' ? this.fund.settlementAsset : this.fund.share;
        iface = new Interface(tokenAbi); method = 'approve'; params = [this.fund.manager, uint(a.amount)];
        if (params[1] === (1n << 256n) - 1n) throw new RangeError('Unlimited allowances are not supported; approve the planned amount');
        break;
      case 'deposit':
        exactKeys(a, ['sender', 'assets', 'receiver', 'minSharesOut']);
        method = 'deposit'; params = [positive(a.assets), address(a.receiver, 'receiver'), uint(a.minSharesOut)]; break;
      case 'redeem':
        exactKeys(a, ['sender', 'shares', 'receiver', 'minAssetsOut']);
        method = 'redeem'; params = [positive(a.shares), address(a.receiver, 'receiver'), sender, uint(a.minAssetsOut)]; break;
      case 'redeemWithPermit': {
        exactKeys(a, ['sender', 'shares', 'receiver', 'minAssetsOut', 'permitDeadline', 'signature']);
        const sig = Signature.from(a.signature);
        method = action; params = [positive(a.shares), address(a.receiver, 'receiver'), sender, uint(a.minAssetsOut), positive(a.permitDeadline), sig.v, sig.r, sig.s]; break;
      }
      case 'requestRedeemWithPermit': {
        exactKeys(a, ['sender', 'shares', 'receiver', 'minAssetsOut', 'deadline', 'permitDeadline', 'signature']);
        const sig = Signature.from(a.signature);
        method = action; params = [positive(a.shares), address(a.receiver, 'receiver'), uint(a.minAssetsOut), positive(a.deadline, 64, 'deadline'), positive(a.permitDeadline), sig.v, sig.r, sig.s]; break;
      }
      case 'claimYield':
        exactKeys(a, ['sender', 'receiver']);
        if (!this.yield) throw new TypeError('No yield module is configured in the manifest');
        target = this.fund.yield; iface = this.yield.interface; method = 'claim'; params = [address(a.receiver, 'receiver')]; break;
      case 'requestDeposit':
        exactKeys(a, ['sender', 'assets', 'receiver', 'minSharesOut', 'deadline']);
        method = action; params = [positive(a.assets), address(a.receiver, 'receiver'), uint(a.minSharesOut), positive(a.deadline, 64, 'deadline')]; break;
      case 'requestRedeem':
        exactKeys(a, ['sender', 'shares', 'receiver', 'minAssetsOut', 'deadline']);
        method = action; params = [positive(a.shares), address(a.receiver, 'receiver'), uint(a.minAssetsOut), positive(a.deadline, 64, 'deadline')]; break;
      case 'cancelDeposit':
      case 'cancelRedeem':
      case 'claimCanceledDeposit':
      case 'claimCanceledRedeem':
        exactKeys(a, ['sender', 'requestId']); method = action; params = [positive(a.requestId, 256, 'requestId')]; break;
      case 'transfer':
        exactKeys(a, ['sender', 'receiver', 'shares']); target = this.fund.share; iface = this.share.interface;
        method = 'transfer'; params = [address(a.receiver, 'receiver'), positive(a.shares)]; break;
      case 'processDeposit':
      case 'processRedeem':
        exactKeys(a, ['sender', 'requestId', 'output', 'reference']); method = action;
        params = [positive(a.requestId, 256, 'requestId'), positive(a.output, 256, 'output'), bytes32(a.reference)]; break;
      default: throw new TypeError('Unsupported transaction action');
    }
    return Object.freeze({ chainId: this.chainId, from: sender, to: target, data: iface.encodeFunctionData(method, params), value: 0n });
  }

  /** Estimate/simulate through the user's RPC before asking the wallet to sign. Still not a promise of inclusion/success. */
  async simulate(tx) {
    const prepared = Object.freeze({ ...tx });
    this.checkPrepared(prepared);
    await this.assertChain();
    return simulateBudgetedTransaction(this.provider, prepared, this.gasPolicy);
  }

  checkPrepared(tx) {
    exactKeys(tx, ['chainId', 'from', 'to', 'data', 'value']);
    if (uint(tx.chainId) !== this.chainId) throw new Error('Prepared transaction chain mismatch');
    const sender = address(tx.from, 'sender'), target = address(tx.to, 'target');
    if (uint(tx.value) !== 0n) throw new Error('FundKit transactions do not transfer native currency');
    if (typeof tx.data !== 'string' || !/^0x[0-9a-fA-F]*$/.test(tx.data) || tx.data.length > 4096) throw new Error('Invalid transaction calldata');
    let iface, allowed;
    if (target === this.fund.manager) {
      iface = this.manager.interface;
      allowed = new Set(['deposit', 'redeem', 'redeemWithPermit', 'requestDeposit', 'requestRedeem', 'requestRedeemWithPermit', 'cancelDeposit', 'cancelRedeem', 'claimCanceledDeposit', 'claimCanceledRedeem', 'processDeposit', 'processRedeem']);
    } else if (target === this.fund.share) {
      iface = this.share.interface; allowed = new Set(['approve', 'transfer']);
    } else if (target === this.fund.settlementAsset) {
      iface = new Interface(tokenAbi); allowed = new Set(['approve']);
    } else if (this.yield && target === this.fund.yield) {
      iface = this.yield.interface; allowed = new Set(['claim']);
    } else throw new Error('Transaction target is outside supported user/settlement operations');
    const decoded = iface.parseTransaction(tx);
    if (!decoded || !allowed.has(decoded.name)) throw new Error('Unsupported transaction selector');
    if (iface.encodeFunctionData(decoded.fragment, decoded.args).toLowerCase() !== tx.data.toLowerCase()) throw new Error('Noncanonical transaction calldata');
    if (decoded.name === 'approve') {
      if (address(decoded.args[0]) !== this.fund.manager) throw new Error('Approval spender must be this fund manager');
      if (decoded.args[1] === (1n << 256n) - 1n) throw new Error('Unlimited allowance is not supported');
    }
    if (['redeem', 'redeemWithPermit'].includes(decoded.name) && address(decoded.args[2]) !== sender) throw new Error('Redemption owner must be transaction sender');
  }

  async sendPrepared(signer, tx) {
    // Snapshot caller-owned input before any asynchronous RPC or wallet interaction.
    tx = Object.freeze({ ...tx });
    this.checkPrepared(tx);
    await this.assertChain();
    if (address(await signer.getAddress()) !== address(tx.from)) throw new Error('Signer differs from transaction sender');
    const signerChain = (await signer.provider.getNetwork()).chainId;
    if (signerChain !== this.chainId) throw new Error('Signer chain mismatch');
    const { budget } = await simulateBudgetedTransaction(signer.provider, tx, this.gasPolicy);
    if (address(await signer.getAddress()) !== address(tx.from)) throw new Error('Signer changed during simulation');
    await this.assertChain();
    // Wallet must display and approve the explicit limit; no broadcast retry on failure.
    return signer.sendTransaction({ ...tx, gasLimit: budget.gasLimit });
  }

  async permitTypedData(owner, value, deadline) {
    owner = address(owner, 'owner');
    const ctx = await this.context();
    const [name, nonce] = await Promise.all([this.share.name(ctx.overrides), this.share.nonces(owner, ctx.overrides)]);
    await this.verifyContext(ctx);
    return { domain: { name, version: '1', chainId: this.chainId, verifyingContract: this.fund.share }, types: { Permit: [
      { name: 'owner', type: 'address' }, { name: 'spender', type: 'address' }, { name: 'value', type: 'uint256' }, { name: 'nonce', type: 'uint256' }, { name: 'deadline', type: 'uint256' },
    ] }, value: { owner, spender: this.fund.manager, value: positive(value), nonce, deadline: positive(deadline) } };
  }
}
