import { getAddress, ZeroAddress } from 'ethers';

/** @param {bigint|string} value @param {number} bits @param {string} label */
export function uint(value, bits = 256, label = 'amount') {
  if (typeof value !== 'bigint' && (typeof value !== 'string' || !/^(0|[1-9][0-9]*)$/.test(value))) {
    throw new TypeError(`${label} must be a nonnegative integer decimal string or bigint`);
  }
  // Bound the text before BigInt parsing to avoid pathological inputs at HTTP boundaries.
  if (typeof value === 'string' && value.length > 78) throw new RangeError(`${label} out of range`);
  const n = BigInt(value);
  if (n < 0n || n >= (1n << BigInt(bits))) throw new RangeError(`${label} exceeds uint${bits}`);
  return n;
}

export function positive(value, bits = 256, label = 'amount') {
  const n = uint(value, bits, label);
  if (n === 0n) throw new RangeError(`${label} must be positive`);
  return n;
}

export function address(value, label = 'address', allowZero = false) {
  if (typeof value !== 'string') throw new TypeError(`${label} must be an address`);
  let checked;
  try { checked = getAddress(value); } catch { throw new TypeError(`${label} must be a valid Ethereum address`); }
  if (!allowZero && checked === ZeroAddress) throw new RangeError(`${label} cannot be zero`);
  return checked;
}

export function bytes32(value, label = 'reference', allowZero = false) {
  if (typeof value !== 'string' || !/^0x[0-9a-fA-F]{64}$/.test(value)) throw new TypeError(`${label} must be bytes32`);
  if (!allowZero && /^0x0{64}$/.test(value)) throw new RangeError(`${label} cannot be zero`);
  return value.toLowerCase();
}

export function exactKeys(value, required, optional = []) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new TypeError('Expected an object');
  const allowed = new Set([...required, ...optional]);
  for (const k of Object.keys(value)) if (!allowed.has(k)) throw new TypeError(`Unexpected field: ${k}`);
  for (const k of required) if (!Object.hasOwn(value, k)) throw new TypeError(`Missing field: ${k}`);
  return value;
}

export function toJSON(value) {
  return JSON.parse(JSON.stringify(value, (_, item) => typeof item === 'bigint' ? item.toString() : item));
}
