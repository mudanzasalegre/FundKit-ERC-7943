// Compare the runtime produced by the pinned compiler, excluding only declared immutable slots.
export function runtimeMatches(deployed, actual, { allowImmutables = false } = {}) {
  const expected = deployed?.object;
  if (![expected, actual].every(x => typeof x === 'string' && /^0x(?:[0-9a-f]{2})+$/i.test(x)) || expected.length !== actual.length) return false;
  const a = Buffer.from(expected.slice(2), 'hex'), b = Buffer.from(actual.slice(2), 'hex');
  const refs = Object.values(deployed.immutableReferences ?? {}).flat();
  if (!allowImmutables && refs.length) return false;
  const used = new Set();
  for (const {start,length} of refs) {
    if (!Number.isSafeInteger(start) || !Number.isSafeInteger(length) || start < 0 || length <= 0 || start + length > a.length) return false;
    for(let i=start;i<start+length;i++){if(used.has(i))return false;used.add(i);a[i]=0;b[i]=0;}
  }
  return a.equals(b);
}
