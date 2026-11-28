import type { Contract, InterfaceAbi, JsonRpcProvider, Provider, Signer, TransactionResponse, TypedDataDomain, TypedDataField } from 'ethers';
export { formatUnits, parseUnits } from 'ethers';
export type Uint = bigint | string;
export type Address = `0x${string}`;
export type Bytes32 = `0x${string}`;
export interface FundAddresses {
  id: Bytes32; name: string; manager: Address; share: Address; settlementAsset: Address;
  navOracle: Address; custodyOracle: Address; queue: Address; compliance: Address;
  identity: Address; guardian: Address; timelock: Address;
  [module: string]: unknown;
}
export interface DeploymentManifest { chainId: Uint; funds: FundAddresses[]; [key: string]: unknown }
export interface PreparedTransaction { chainId: bigint; from: Address; to: Address; data: string; value: bigint }
export interface TypedPayload { domain: TypedDataDomain; types: Record<string, TypedDataField[]>; value: Record<string, unknown> }
export interface ChainContext { blockNumber: number; blockHash: string; timestamp: bigint }
export interface FundSnapshot extends ChainContext {
  id: Bytes32; name: string; chainId: bigint; manager: Address; share: Address; settlementAsset: Address;
  shareDecimals: number; assetDecimals: number; totalSupply: bigint; mode: number;
  paused: boolean; navUsable: boolean; transferPaused: boolean; fundOpsPaused: boolean; oraclePaused: boolean; subscriptionsOpen: boolean;
  treasury: Address; escrowAssets: bigint; escrowShares: bigint; availableLiquidity: bigint;
  subscriptionFeeBps: bigint; redemptionFeeBps: bigint;
  nav: { nav1e18: bigint; timestamp: bigint; epoch: bigint; validUntil: bigint };
  custody: { totalUnderlyingAssets: bigint; asOfTimestamp: bigint; reportHash: Bytes32; fresh: boolean };
}
export interface InvestorState { account: Address; blockNumber: number; blockHash: string; shares: bigint; assets: bigint; frozen: bigint; unfrozen: bigint; canSend: boolean; canReceive: boolean; shareAllowance: bigint; assetAllowance: bigint }
export interface Quote { action: 'deposit'|'redeem'; input: bigint; output: bigint; blockNumber: number; blockHash: string; executable: false }
export interface RequestState { id: bigint; kind: number; account: Address; amount: bigint; limit: bigint; deadline: bigint; status: number; escrowAssets: bigint; escrowShares: bigint; payer: Address; receiver: Address; feeBps: bigint; blockNumber: number; blockHash: string }
export interface TransactionArguments {
  approveAsset: { sender: string; amount: Uint };
  approveShares: { sender: string; amount: Uint };
  deposit: { sender: string; assets: Uint; receiver: string; minSharesOut: Uint };
  redeem: { sender: string; shares: Uint; receiver: string; minAssetsOut: Uint };
  requestDeposit: { sender: string; assets: Uint; receiver: string; minSharesOut: Uint; deadline: Uint };
  requestRedeem: { sender: string; shares: Uint; receiver: string; minAssetsOut: Uint; deadline: Uint };
  cancelDeposit: { sender: string; requestId: Uint };
  cancelRedeem: { sender: string; requestId: Uint };
  claimCanceledDeposit: { sender: string; requestId: Uint };
  claimCanceledRedeem: { sender: string; requestId: Uint };
  transfer: { sender: string; receiver: string; shares: Uint };
  redeemWithPermit: { sender: string; shares: Uint; receiver: string; minAssetsOut: Uint; permitDeadline: Uint; signature: string };
  requestRedeemWithPermit: { sender: string; shares: Uint; receiver: string; minAssetsOut: Uint; deadline: Uint; permitDeadline: Uint; signature: string };
  claimYield: { sender: string; receiver: string };
  processDeposit: { sender: string; requestId: Uint; output: Uint; reference: string };
  processRedeem: { sender: string; requestId: Uint; output: Uint; reference: string };
}
export class FundKitClient {
  constructor(options: { provider: Provider; chainId: Uint; fund: FundAddresses; gasPolicy?: GasPolicy; blockTag?: 'latest'|'safe'|'finalized' });
  readonly provider: Provider; readonly chainId: bigint; readonly fund: FundAddresses;
  readonly manager: Contract; readonly share: Contract; readonly asset: Contract;
  readonly nav: Contract; readonly custody: Contract; readonly queue: Contract; readonly identity: Contract; readonly yield?: Contract;
  assertChain(): Promise<void>;
  verifyContext(ctx: {blockNumber: number; blockHash: string}): Promise<void>;
  pendingYield(account: string): Promise<{account: string; pending: bigint; blockNumber: number; blockHash: string}>;
  context(): Promise<ChainContext & { overrides: { blockTag: number } }>;
  snapshot(): Promise<FundSnapshot>;
  investor(account: string): Promise<InvestorState>;
  quote(action: 'deposit'|'redeem', amount: Uint): Promise<Quote>;
  request(requestId: Uint): Promise<RequestState>;
  quoteRequest(requestId: Uint): Promise<{requestId: bigint; kind: number; input: bigint; output: bigint; fee: bigint; feeBps: bigint; navEpoch: bigint; minOutput: bigint; limitSatisfied: boolean; blockNumber: number; blockHash: string; executable: false}>;
  prepare<K extends keyof TransactionArguments>(action: K, args: TransactionArguments[K]): PreparedTransaction;
  checkPrepared(tx: PreparedTransaction): void;
  simulate(tx: PreparedTransaction): Promise<{result: string; gas: bigint; gasLimit: bigint; budget: GasBudget}>;
  sendPrepared(signer: Signer, tx: PreparedTransaction): Promise<TransactionResponse>;
  permitTypedData(owner: string, value: Uint, deadline: Uint): Promise<TypedPayload>;
}
export const abis: Record<string, InterfaceAbi>;
export function createProvider(rpcUrl: string, options?: {timeoutMs?: number}): JsonRpcProvider;
export function validateDeployment(manifest: DeploymentManifest): DeploymentManifest & {chainId: bigint};
export function uint(value: Uint, bits?: number, label?: string): bigint;
export function positive(value: Uint, bits?: number, label?: string): bigint;
export function address(value: string, label?: string, allowZero?: boolean): Address;
export function bytes32(value: string, label?: string, allowZero?: boolean): Bytes32;
export function exactKeys<T extends object>(value: T, required: string[], optional?: string[]): T;
export function toJSON(value: unknown): unknown;
export interface PackedIdentityInput { jurisdiction: Uint; tier: Uint; flags: Uint; expiry: Uint; providerId: Uint }
export function packIdentity(input: PackedIdentityInput): bigint;
export function unpackIdentity(payload: Uint): { jurisdiction: bigint; tier: bigint; flags: bigint; expiry: bigint; providerId: bigint };
export interface NavInput { nav1e18: Uint; timestamp: Uint; epoch: Uint; validUntil: Uint; nonce: Uint; sigDeadline: Uint }
export interface CustodyInput { totalUnderlyingAssets: Uint; asOfTimestamp: Uint; reportHash: string; nonce: Uint; sigDeadline: Uint }
export function navTypedData(chainId: Uint, oracle: string, input: NavInput): TypedPayload;
export function custodyTypedData(chainId: Uint, oracle: string, input: CustodyInput): TypedPayload;
export function identityTypedData(chainId: Uint, contract: string, input: {account: string; payload: Uint; nonce: Uint; deadline: Uint}): TypedPayload;
export function encodeSignedNav(typed: TypedPayload, signature: string): string;
export function encodeSignedCustody(typed: TypedPayload, signature: string): string;
export function typedDataHash(typed: TypedPayload): string;

export interface GasPolicy { mode?: 'auto'|'portable'|'amsterdam'; marginBps?: number; maxGas?: Uint }
export interface StateCreationProbe { baseline: bigint; stateWrite: bigint; delta: bigint; repriced: boolean }
export interface GasBudget { estimate: bigint; gasLimit: bigint; maxGas: bigint; blockGasLimit: bigint; blockNumber: number; blockHash: string; chainId: bigint; mode: 'auto'|'portable'|'amsterdam'; stateRepricingVerified: boolean; stateProbe?: StateCreationProbe }
export const EXECUTION_GAS_CAP: bigint;
export const TOTAL_GAS_CAP: bigint;
export function normalizeGasPolicy(policy?: GasPolicy): Required<GasPolicy>;
export function gasPolicyFromEnvironment(env?: Record<string,string|undefined>): Required<GasPolicy>;
export function paddedGas(estimate: Uint, marginBps: number): bigint;
export function probeStateCreation(provider: Provider, from: string): Promise<StateCreationProbe>;
export function estimateTransactionBudget(provider: Provider, tx: PreparedTransaction, policy?: GasPolicy): Promise<GasBudget>;
export function simulateBudgetedTransaction(provider: Provider, tx: PreparedTransaction, policy?: GasPolicy): Promise<{result:string; gas:bigint; gasLimit:bigint; budget:GasBudget}>;
export interface ReceiptPolicy { confirmations?: number; finality?: 'confirmations'|'safe'|'finalized'; timeoutMs?: number; pollMs?: number }
export function receiptPolicyFromEnvironment(env?: Record<string,string|undefined>): ReceiptPolicy;
export function waitVerifiedReceipt(provider: Provider, tx: TransactionResponse, policy?: ReceiptPolicy): Promise<import('ethers').TransactionReceipt>;
