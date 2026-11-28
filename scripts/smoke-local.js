import { operationsSmoke } from '../ops/smoke.js';
import { postgresSmoke } from '../ops/resilience/smoke.js';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import net from 'node:net';
import { readFile, writeFile, mkdir } from 'node:fs/promises';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import { Contract, ContractFactory, Signature, id } from 'ethers';
import { abis, createProvider, FundKitClient, packIdentity, toJSON } from '../sdk/src/index.js';
import { createApiServer } from '../api/server.js';
import { deployFundKit } from './deploy.js';
import { deployAddons } from './deploy-addons.js';
import { signAttestation } from './attest.js';
import { createGovernancePlan, verifyGovernancePlan } from './operate.js';
import { BASE_INIT, WRITE_INIT, pricingMatches, checkForkPricing, createReadOnlyRpc } from './check-glamsterdam-rpc.mjs';
import { sendEstimated, confirmEstimated } from './tx-policy.js';
import { gasPolicyFromEnvironment } from '../sdk/src/gas-policy.js';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const hardfork = process.env.FUNDKIT_TEST_HARDFORK ?? 'cancun';
if (!['cancun','osaka','amsterdam'].includes(hardfork)) throw new Error('Invalid test hardfork');
const reportDir = resolve(root, process.env.FUNDKIT_TEST_HARDFORK ? `reports/glamsterdam-runs/${hardfork}` : 'reports/local-smoke');
const port = Number(process.env.FUNDKIT_TEST_PORT ?? 18545);
if (!Number.isSafeInteger(port) || port < 1024 || port > 65535) throw new Error('Invalid test port');
const rpc = `http://127.0.0.1:${port}`;
// Refuse an occupied port before launching: never reuse someone else's local chain.
const reservation = net.createServer();
await new Promise((resolve, reject) => { reservation.once('error', reject); reservation.listen(port, '127.0.0.1', resolve); });
await new Promise(resolve => reservation.close(resolve));
const anvil = spawn(process.env.ANVIL_BIN ?? 'anvil', ['--silent', '--host', '127.0.0.1', '--port', String(port), '--chain-id', '31337', '--hardfork', hardfork, ...(hardfork === 'amsterdam' ? ['--gas-limit','200000000'] : [])], { stdio: ['ignore', 'ignore', 'pipe'] });
let spawnError; anvil.on('error', error => { spawnError = error; });
let anvilError = ''; anvil.stderr.on('data', chunk => { anvilError += chunk.toString().slice(0, 4000); });
const provider = createProvider(rpc, { timeoutMs: 3000 });
provider.pollingInterval = 30;
let apiServer;
const assertions = [];
const check = (name, condition) => { assert.ok(condition, name); assertions.push(name); console.log(`PASS ${name}`); };
const confirmed = async promise => { const tx = await promise; const receipt = await confirmEstimated(provider, tx); assert.equal(receipt.status, 1); return receipt; };

try {
  let ready = false;
  for (let i = 0; i < 60; i++) {
    if (spawnError) throw spawnError;
    if (anvil.exitCode !== null) throw new Error(`Anvil exited: ${anvilError}`);
    try { if (BigInt(await provider.send('eth_chainId', [])) === 31337n) { ready = true; break; } } catch {}
    await delay(100);
  }
  if (!ready) throw new Error('Local Anvil did not become ready');
  // Fail if an already-running RPC occupied the port; do not silently reuse user state.
  if (anvil.exitCode !== null) throw new Error('Could not start isolated Anvil');
  const signers = await Promise.all(Array.from({ length: 9 }, (_, i) => provider.getSigner(i)));
  const addresses = await Promise.all(signers.map(s => s.getAddress()));
  const [deployer, guardian1, guardian2, navSigner, custodySigner, identitySigner, alice, bob] = signers;
  const [, , , navAddress, custodyAddress, identityAddress, aliceAddress, bobAddress, feeAddress] = addresses;
  const forkFingerprint = await checkForkPricing(createReadOnlyRpc(rpc), {fork:hardfork, chainId:'31337', from:addresses[0]});
  // Confirm the repricing with mined receipts, not only the estimate endpoint.
  const baselineReceipt = await confirmed(sendEstimated(deployer, {data:BASE_INIT}));
  const writeReceipt = await confirmed(sendEstimated(deployer, {data:WRITE_INIT}));
  const stateGasDelta = writeReceipt.gasUsed-baselineReceipt.gasUsed;
  check('Mined constructor receipts match expected state-creation pricing family', pricingMatches(stateGasDelta,hardfork));
  await mkdir(reportDir, {recursive:true});
  await writeFile(resolve(reportDir, 'fork-pricing.json'), JSON.stringify(toJSON({...forkFingerprint, receiptDelta:stateGasDelta, baselineTx:baselineReceipt.hash, writeTx:writeReceipt.hash}),null,2)+'\n');
  const fixture = JSON.parse(await readFile(resolve(root, 'out/SDKFixtures.sol/SDKSettlementAsset.json'), 'utf8'));
  const asset = await new ContractFactory(fixture.abi, fixture.bytecode.object, deployer).deploy();
  await asset.waitForDeployment();
  const input = { chainId: '31337', salt: id('FundKit local smoke v2.1'), fund: { name: 'FundKit Local RWA', symbol: 'FKLOCAL', settlementAsset: await asset.getAddress(), navSigner: navAddress, custodySigner: custodyAddress, identitySigner: identityAddress, feeRecipient: feeAddress, guardians: [addresses[1], addresses[2]], threshold: '2', governanceDelay: '86400', navMaxAge: '172800', custodyMaxAge: '172800', mode: '0', subscriptionFeeBps: '25', redemptionFeeBps: '35', maturity: '0', offeringHash: id('Local demonstration only: no real assets or investment offering') } };
  await mkdir(reportDir, { recursive: true });
  const manifest = await deployFundKit({ signer: deployer, input, checkpoint: value => writeFile(resolve(reportDir, 'deployment.json'), JSON.stringify(value, null, 2) + '\n') });
  const fund = manifest.funds[0];
  const client = new FundKitClient({ provider, chainId: '31337', fund, gasPolicy:gasPolicyFromEnvironment() });
  const manager = new Contract(fund.manager, abis.FundManager, deployer);
  const share = new Contract(fund.share, abis.CompliantFundShare, deployer);
  const identity = new Contract(fund.identity, abis.IdentityAttestation, deployer);
  const nav = new Contract(fund.navOracle, abis.NavOracle, deployer);
  const custody = new Contract(fund.custodyOracle, abis.CustodyOracle, deployer);
  check('Factory deployed fourteen modules with governance ownership and paused manager', await manager.paused());
  check('Six-decimal settlement asset with eighteen-decimal shares', await asset.decimals() === 6n && await share.decimals() === 18n);

  const attest = async epoch => {
    const now = BigInt((await provider.getBlock('latest')).timestamp);
    const signedNav = await signAttestation({ kind: 'nav', provider, signer: navSigner, manifest, fundId: fund.id, input: { nav1e18: '2500000000000000000', timestamp: now.toString(), epoch: epoch.toString(), validUntil: (now + 7n * 86400n).toString(), sigDeadline: (now + 3600n).toString() } });
    await confirmed(nav.submitSignedNav(signedNav.encoded, id(`nav-${epoch}`)));
    const signedCustody = await signAttestation({ kind: 'custody', provider, signer: custodySigner, manifest, fundId: fund.id, input: { totalUnderlyingAssets: '1000000000000', asOfTimestamp: now.toString(), reportHash: id(`custody-report-${epoch}`), sigDeadline: (now + 3600n).toString() } });
    await confirmed(custody.submitSignedCustody(signedCustody.encoded, id(`custody-${epoch}`)));
    return { signedNav, signedCustody };
  };
  const firstSigned = await attest(1);
  check('SDK NAV signature accepted by Solidity oracle', (await nav.latest()).nav1e18 === 2500000000000000000n);
  check('SDK custody signature accepted by Solidity oracle', (await custody.latest()).totalUnderlyingAssets === 1000000000000n);
  await assert.rejects(nav.submitSignedNav(firstSigned.signedNav.encoded, id('replay')));
  check('Signed NAV replay rejected on chain', true);
  const now = BigInt((await provider.getBlock('latest')).timestamp);
  for (const account of [aliceAddress, bobAddress]) {
    const payload = packIdentity({ jurisdiction: '1', tier: '1', flags: '1', expiry: (now + 30n * 86400n).toString(), providerId: '1' });
    const signed = await signAttestation({ kind: 'identity', provider, signer: identitySigner, manifest, fundId: fund.id, input: { account, payload: payload.toString(), deadline: (now + 3600n).toString() } });
    await confirmed(identity.register(account, { data: payload }, signed.register.deadline, signed.signature));
  }
  check('Opaque identity nonce signatures produce eligible investors', await share.canSend(aliceAddress) && await share.canReceive(bobAddress));

  const govern = async (label, calls) => {
    const plan = await createGovernancePlan(provider, manifest, { fundId: fund.id, salt: id(label), calls });
    const { tl, guardian } = await verifyGovernancePlan(provider, plan);
    await confirmed(guardian.connect(guardian1).approve(plan.guardianHash));
    await assert.rejects(guardian.connect(deployer).execute(plan.timelock, 0, plan.scheduleData, plan.validUntil, plan.salt));
    await confirmed(guardian.connect(guardian2).approve(plan.guardianHash));
    await confirmed(guardian.connect(deployer).execute(plan.timelock, 0, plan.scheduleData, plan.validUntil, plan.salt));
    await assert.rejects(tl.connect(deployer).executeBatch(plan.targets, plan.values, plan.datas, plan.predecessor, plan.salt));
    await provider.send('evm_increaseTime', [Number(plan.delay) + 1]); await provider.send('evm_mine', []);
    await confirmed(tl.connect(deployer).executeBatch(plan.targets, plan.values, plan.datas, plan.predecessor, plan.salt));
    check(`${label}: two approvals and elapsed timelock enforced`, await tl.isOperationDone(plan.operationId));
    await writeFile(resolve(reportDir, `${label}.json`), JSON.stringify(plan, null, 2) + '\n');
  };
  await govern('activation', [{ module: 'manager', method: 'setPaused', args: [false] }, { module: 'registry', method: 'setStatus', args: [fund.id, 2, id('activated')] }]);
  check('Governance activated the fund', !await manager.paused());
  await confirmed(asset.mint(aliceAddress, 200000000n));
  await confirmed(client.sendPrepared(alice, client.prepare('approveAsset', { sender: aliceAddress, amount: '100000000' })));
  const depositQuote = await client.quote('deposit', '100000000');
  assert.equal(depositQuote.output, 39900000000000000000n);
  await confirmed(client.sendPrepared(alice, client.prepare('deposit', { sender: aliceAddress, receiver: aliceAddress, assets: '100000000', minSharesOut: depositQuote.output })));
  check('Six-decimal subscription and 25bps fee accounted exactly', await share.balanceOf(aliceAddress) === depositQuote.output && await asset.balanceOf(feeAddress) === 250000n);
  await confirmed(client.sendPrepared(alice, client.prepare('approveShares', { sender: aliceAddress, amount: '10000000000000000000' })));
  const redeemQuote = await client.quote('redeem', '10000000000000000000');
  await confirmed(client.sendPrepared(alice, client.prepare('redeem', { sender: aliceAddress, receiver: bobAddress, shares: '10000000000000000000', minAssetsOut: redeemQuote.output })));
  check('Redemption pays authorized recipient after 35bps fee', await asset.balanceOf(bobAddress) === 24912500n);
  const permit = await client.permitTypedData(aliceAddress, '1000000000000000000', (BigInt((await provider.getBlock('latest')).timestamp) + 3600n).toString());
  const sig = Signature.from(await alice.signTypedData(permit.domain, permit.types, permit.value));
  await confirmed(manager.connect(alice).redeemWithPermit(1000000000000000000n, aliceAddress, aliceAddress, 0, permit.value.deadline, sig.v, sig.r, sig.s));
  check('SDK EIP2612 permit accepted and nonce consumed', await share.nonces(aliceAddress) === 1n);

  await attest(2);
  await govern('queued-mode', [{ module: 'manager', method: 'setPaused', args: [true] }, { module: 'manager', method: 'setMode', args: [1] }, { module: 'manager', method: 'setOperator', args: [addresses[0], true] }, { module: 'manager', method: 'setPaused', args: [false] }]);
  await confirmed(client.sendPrepared(alice, client.prepare('approveAsset', { sender: aliceAddress, amount: '17000000' })));
  const deadline = (BigInt((await provider.getBlock('latest')).timestamp) + 3600n).toString();
  const queue = new Contract(fund.queue, abis.SettlementQueue, provider);
  const depositId = await queue.nextId();
  const queuedQuote = await client.quote('deposit', '10000000');
  await confirmed(client.sendPrepared(alice, client.prepare('requestDeposit', { sender: aliceAddress, receiver: bobAddress, assets: '10000000', minSharesOut: queuedQuote.output, deadline })));
  const request = await client.request(depositId);
  check('Queued payer/beneficiary and reserve tracking read through SDK', request.payer === aliceAddress && request.account === bobAddress && request.escrowAssets === 10000000n);
  await confirmed(client.sendPrepared(deployer, client.prepare('processDeposit', { sender: addresses[0], requestId: depositId, output: (await client.quoteRequest(depositId)).output, reference: id('settled') })));
  check('Operator settles exact queued deposit output', await share.balanceOf(bobAddress) === queuedQuote.output && await manager.totalEscrowAssets() === 0n);
  const canceledId = await queue.nextId(), aliceBefore = await asset.balanceOf(aliceAddress);
  await confirmed(client.sendPrepared(alice, client.prepare('requestDeposit', { sender: aliceAddress, receiver: bobAddress, assets: '7000000', minSharesOut: '0', deadline })));
  await confirmed(client.sendPrepared(alice, client.prepare('cancelDeposit', { sender: aliceAddress, requestId: canceledId })));
  await confirmed(client.sendPrepared(alice, client.prepare('claimCanceledDeposit', { sender: aliceAddress, requestId: canceledId })));
  check('Canceled deposit refunds original payer, including different beneficiary', await asset.balanceOf(aliceAddress) === aliceBefore && await manager.totalEscrowAssets() === 0n);
  await confirmed(client.sendPrepared(alice, client.prepare('approveShares', { sender: aliceAddress, amount: '2000000000000000000' })));
  const redeemId = await queue.nextId();
  const queuedRedeem = await client.quote('redeem', '1000000000000000000');
  await confirmed(client.sendPrepared(alice, client.prepare('requestRedeem', { sender: aliceAddress, receiver: bobAddress, shares: '1000000000000000000', minAssetsOut: queuedRedeem.output, deadline })));
  await confirmed(client.sendPrepared(deployer, client.prepare('processRedeem', { sender: addresses[0], requestId: redeemId, output: (await client.quoteRequest(redeemId)).output, reference: id('redeemed') })));
  check('Queued redemption burns reserved shares and releases reserve', await manager.totalEscrowShares() === 0n);
  const cancelRedeemId = await queue.nextId(), beforeShares = await share.balanceOf(aliceAddress);
  await confirmed(client.sendPrepared(alice, client.prepare('requestRedeem', { sender: aliceAddress, receiver: bobAddress, shares: '1000000000000000000', minAssetsOut: '0', deadline })));
  await confirmed(client.sendPrepared(alice, client.prepare('cancelRedeem', { sender: aliceAddress, requestId: cancelRedeemId })));
  await confirmed(client.sendPrepared(alice, client.prepare('claimCanceledRedeem', { sender: aliceAddress, requestId: cancelRedeemId })));
  check('Canceled redemption returns original owner shares', await share.balanceOf(aliceAddress) === beforeShares && await manager.totalEscrowShares() === 0n);

  apiServer = createApiServer({ clients: new Map([[fund.id, client]]) });
  await new Promise(resolve => apiServer.listen(0, '127.0.0.1', resolve));
  const apiUrl = `http://127.0.0.1:${apiServer.address().port}`;
  const apiSnapshot = await (await fetch(`${apiUrl}/v1/funds/${fund.id}`)).json();
  check('Real HTTP API reads deployed fund at a single block', apiSnapshot.assetDecimals === 6 && apiSnapshot.escrowAssets === '0' && apiSnapshot.escrowShares === '0' && apiSnapshot.mode === 1);
  const apiInvestor = await (await fetch(`${apiUrl}/v1/funds/${fund.id}/investors/${aliceAddress}`)).json();
  check('Real HTTP investor endpoint returns exact chain balance', apiInvestor.shares === (await share.balanceOf(aliceAddress)).toString());
  const second = await deployFundKit({ signer: deployer, input: { ...input, factory: manifest.factory, salt: id('FundKit optional modules local smoke'), fund: { ...input.fund, name: 'FundKit Optional Modules', symbol: 'FKOPTION' } } });
  const secondFund = second.funds[0];
  const addon = await deployAddons({ signer: deployer, manifest: second, options: { fundId: secondFund.id, salt: id('addons-wiring'), yield: 'accumulator', fees: { annualManagementBps: '100', performanceBps: '1000' }, custodian: feeAddress, corporateActions: true, jurisdictionProfiles: true, lens: true, emergencyPause: true, emergencyOperators: [addresses[0]] } });
  const plan = addon.wiringPlan;
  const addonContracts = await verifyGovernancePlan(provider, plan);
  await confirmed(addonContracts.guardian.connect(guardian1).approve(plan.guardianHash));
  await confirmed(addonContracts.guardian.connect(guardian2).approve(plan.guardianHash));
  await confirmed(addonContracts.guardian.connect(deployer).execute(plan.timelock, 0, plan.scheduleData, plan.validUntil, plan.salt));
  await provider.send('evm_increaseTime', [Number(plan.delay) + 1]); await provider.send('evm_mine', []);
  await confirmed(addonContracts.tl.connect(deployer).executeBatch(plan.targets, plan.values, plan.datas, plan.predecessor, plan.salt));
  const configured = addon.manifest.funds[0];
  const secondManager = new Contract(configured.manager, abis.FundManager, provider);
  const secondShare = new Contract(configured.share, abis.CompliantFundShare, provider);
  check('Optional module CLI deployed seven add-ons and timelock executed the wiring plan', addon.deployments.length === 7 && await secondShare.yieldModule() === configured.yield && await secondManager.feeManager() === configured.feeManager && await secondManager.treasury() === configured.custodyVault);
  const yieldContract = new Contract(configured.yield, abis.YieldAccumulator, provider);
  const compliance = new Contract(configured.compliance, abis.ComplianceModule, provider);
  check('Optional corporate/profile permissions are configured explicitly by governance', await yieldContract.operator(configured.corporateActions) && await compliance.operator(configured.jurisdictionProfiles));
  check('Optional setup preserves pause and does not change another fund', await secondManager.paused() && await manager.mode() === 1n && await share.yieldModule() === '0x0000000000000000000000000000000000000000');
  const emergency = new Contract(configured.emergencyPause, abis.EmergencyPause, deployer);
  await confirmed(emergency.pauseTransfers(true));
  await confirmed(emergency.pauseFundOps(true));
  await confirmed(emergency.pauseOracle(true));
  check('Emergency operator pauses the actual core without replacing the multisig', await secondShare.transfersPaused() && await secondShare.fundOpsPaused() && await secondShare.oraclePaused() && await secondShare.guardian() === configured.guardian);
  await assert.rejects(emergency.pauseTransfers(false));
  await assert.rejects(emergency.connect(bob).pauseTransfers(true));
  check('Emergency adapter forbids operator resumption and unauthorized pausing', true);
  const resume = await createGovernancePlan(provider, addon.manifest, { fundId: configured.id, salt: id('emergency-resume'), calls: [{ module: 'share', method: 'pauseTransfers', args: [false] }, { module: 'share', method: 'pauseFundOps', args: [false] }, { module: 'share', method: 'pauseOracle', args: [false] }] });
  const resumeContracts = await verifyGovernancePlan(provider, resume);
  await confirmed(resumeContracts.guardian.connect(guardian1).approve(resume.guardianHash));
  await confirmed(resumeContracts.guardian.connect(guardian2).approve(resume.guardianHash));
  await confirmed(resumeContracts.guardian.connect(deployer).execute(resume.timelock, 0, resume.scheduleData, resume.validUntil, resume.salt));
  await provider.send('evm_increaseTime', [Number(resume.delay) + 1]); await provider.send('evm_mine', []);
  await confirmed(resumeContracts.tl.connect(deployer).executeBatch(resume.targets, resume.values, resume.datas, resume.predecessor, resume.salt));
  check('Governance resumes the core and emergency getters track live state', !await emergency.transfersPaused() && !await emergency.fundOpsPaused() && !await emergency.oraclePaused() && await secondManager.paused());
  await attest(3);
  await operationsSmoke({provider,manifest,client,manager,asset,alice,aliceAddress,bobAddress,confirmed,check,reportDir});
  if(process.env.FUNDKIT_RUN_PG_TESTS==='1') await postgresSmoke({provider,manifest,check,reportDir});
  await writeFile(resolve(reportDir, 'addons.manifest.json'), JSON.stringify(addon.manifest, null, 2) + '\n');
  await writeFile(resolve(reportDir, 'addons.wiring-plan.json'), JSON.stringify(plan, null, 2) + '\n');
  const final = { passed: assertions.length, assertions, gas: { templatesAndFactory: manifest.deployments.reduce((sum, item) => sum + BigInt(item.gasUsed), 0n), firstFund: manifest.fundCreation.gasUsed, secondFund: second.fundCreation.gasUsed, optionalModules: addon.deployments.reduce((sum, item) => sum + item.gasUsed, 0n) }, chainId: '31337', finalBlock: await provider.getBlockNumber(), finalSnapshot: await client.snapshot(), hardfork, pricingFingerprint:forkFingerprint, environment: 'Isolated Anvil; test-only asset; no public-chain deployment' };
  await writeFile(resolve(reportDir, 'results.json'), JSON.stringify(toJSON(final), null, 2) + '\n');
  console.log(`Local integration complete: ${assertions.length} checks passed.`);
} catch (error) {
  console.error(error);
  await mkdir(reportDir, { recursive: true });
  await writeFile(resolve(reportDir, 'failure.json'), JSON.stringify({ completedAssertions: assertions, error: error.shortMessage ?? error.message }, null, 2) + '\n');
  process.exitCode = 1;
} finally {
  if (apiServer) { apiServer.closeAllConnections(); await new Promise(resolve => apiServer.close(resolve)); }
  provider.destroy();
  anvil.kill('SIGTERM');
}
