import { AbiCoder, Signature, TypedDataEncoder } from 'ethers';
import { address, bytes32, positive, uint } from './validation.js';

const coder = AbiCoder.defaultAbiCoder();
const field = (name, type) => ({ name, type });
const domain = (name, chainId, oracle) => ({ name, version: '1', chainId: positive(chainId, 256, 'chainId'), verifyingContract: address(oracle, 'verifyingContract') });

export function navTypedData(chainId, oracle, input) {
  const value = { nav1e18: positive(input.nav1e18), timestamp: positive(input.timestamp, 64, 'timestamp'), epoch: positive(input.epoch, 32, 'epoch'), validUntil: uint(input.validUntil, 64, 'validUntil'), nonce: uint(input.nonce), sigDeadline: positive(input.sigDeadline, 64, 'sigDeadline') };
  return { domain: domain('FundKit NavOracle', chainId, oracle), types: { NavAttestation: [field('nav1e18', 'uint256'), field('timestamp', 'uint64'), field('epoch', 'uint32'), field('validUntil', 'uint64'), field('nonce', 'uint256'), field('sigDeadline', 'uint64')] }, value };
}

export function custodyTypedData(chainId, oracle, input) {
  const value = { totalUnderlyingAssets: uint(input.totalUnderlyingAssets), asOfTimestamp: positive(input.asOfTimestamp, 64, 'asOfTimestamp'), reportHash: bytes32(input.reportHash), nonce: uint(input.nonce), sigDeadline: positive(input.sigDeadline, 64, 'sigDeadline') };
  return { domain: domain('FundKit CustodyOracle', chainId, oracle), types: { CustodyAttestation: [field('totalUnderlyingAssets', 'uint256'), field('asOfTimestamp', 'uint64'), field('reportHash', 'bytes32'), field('nonce', 'uint256'), field('sigDeadline', 'uint64')] }, value };
}

export function packIdentity({ jurisdiction, tier, flags, expiry, providerId }) {
  return uint(jurisdiction, 16, 'jurisdiction') | (uint(tier, 8, 'tier') << 16n) | (uint(flags, 32, 'flags') << 24n) | (uint(expiry, 40, 'expiry') << 56n) | (uint(providerId, 32, 'providerId') << 96n);
}

export function unpackIdentity(payload) {
  const p = uint(payload);
  if (p >> 128n) throw new RangeError('Reserved identity bits must be zero');
  return { jurisdiction: p & 0xffffn, tier: (p >> 16n) & 0xffn, flags: (p >> 24n) & 0xffffffffn, expiry: (p >> 56n) & ((1n << 40n) - 1n), providerId: (p >> 96n) & 0xffffffffn };
}

export function identityTypedData(chainId, identity, input) {
  const payload = uint(input.payload);
  const { providerId } = unpackIdentity(payload);
  if (!providerId) throw new RangeError('Identity provider id must be positive');
  const value = { account: address(input.account, 'account'), payload, providerId, nonce: uint(input.nonce), deadline: positive(input.deadline) };
  return { domain: domain('ERC7943-FundKit IdentityAttestation', chainId, identity), types: { Register: [field('account', 'address'), field('payload', 'uint256'), field('providerId', 'uint32'), field('nonce', 'uint256'), field('deadline', 'uint256')] }, value };
}

/** Encode exact abi.encode(SignedNav) payload accepted by NavOracle.submitSignedNav. */
export function encodeSignedNav(typed, signature) {
  const s = Signature.from(signature); const n = typed.value;
  return coder.encode(['tuple(tuple(uint256 nav1e18,uint64 timestamp,uint32 epoch,uint64 validUntil) nav,uint256 nonce,uint64 sigDeadline,uint8 v,bytes32 r,bytes32 s)'], [[[n.nav1e18, n.timestamp, n.epoch, n.validUntil], n.nonce, n.sigDeadline, s.v, s.r, s.s]]);
}

/** Encode exact abi.encode(SignedCustody) payload accepted by CustodyOracle.submitSignedCustody. */
export function encodeSignedCustody(typed, signature) {
  const s = Signature.from(signature); const c = typed.value;
  return coder.encode(['tuple(tuple(uint256 totalUnderlyingAssets,uint64 asOfTimestamp,bytes32 reportHash) data,uint256 nonce,uint64 sigDeadline,uint8 v,bytes32 r,bytes32 s)'], [[[c.totalUnderlyingAssets, c.asOfTimestamp, c.reportHash], c.nonce, c.sigDeadline, s.v, s.r, s.s]]);
}

export function typedDataHash(typed) { return TypedDataEncoder.hash(typed.domain, typed.types, typed.value); }
