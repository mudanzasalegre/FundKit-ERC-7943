import { readFile, writeFile } from 'node:fs/promises';
import { randomBytes } from 'node:crypto';
import { pathToFileURL } from 'node:url';
import { Contract } from 'ethers';
import { abis, address, createProvider, custodyTypedData, encodeSignedCustody, encodeSignedNav, identityTypedData, navTypedData, toJSON, uint, unpackIdentity, validateDeployment } from '../sdk/src/index.js';
import { connectSigner } from './deploy.js';

/** Sign current-generation oracle payloads or the current opaque identity nonce. No submissions are made here. */
export async function signAttestation({ kind, provider, signer, manifest: raw, fundId, input }) {
  const manifest = validateDeployment(raw);
  const fund = manifest.funds.find(f => f.id === fundId.toLowerCase());
  if (!fund) throw new Error('Unknown fund');
  if (BigInt(await provider.send('eth_chainId', [])) !== manifest.chainId) throw new Error('Wrong RPC chain');
  const signerAddress = address(await signer.getAddress());
  let typed, encoded;
  if (kind === 'nav' || kind === 'custody') {
    const contract = new Contract(kind === 'nav' ? fund.navOracle : fund.custodyOracle, abis[kind === 'nav' ? 'NavOracle' : 'CustodyOracle'], provider);
    const authorized = address(await contract[kind === 'nav' ? 'navSigner' : 'custodySigner']());
    if (authorized !== signerAddress) throw new Error('Signer is not the configured oracle attester');
    const localNonce = input.localNonce !== undefined ? uint(input.localNonce, 192, 'localNonce') : BigInt('0x' + randomBytes(24).toString('hex'));
    const nonce = await contract.signingNonce(localNonce);
    typed = kind === 'nav' ? navTypedData(manifest.chainId, fund.navOracle, { ...input, nonce }) : custodyTypedData(manifest.chainId, fund.custodyOracle, { ...input, nonce });
    const signature = await signer.signTypedData(typed.domain, typed.types, typed.value);
    encoded = kind === 'nav' ? encodeSignedNav(typed, signature) : encodeSignedCustody(typed, signature);
    return toJSON({ kind, fundId: fund.id, typed, signature, encoded });
  }
  if (kind !== 'identity') throw new Error('Attestation kind must be nav, custody or identity');
  const identity = new Contract(fund.identity, abis.IdentityAttestation, provider);
  const { providerId } = unpackIdentity(input.payload);
  if (address(await identity.providerSigner(providerId)) !== signerAddress) throw new Error('Signer is not the registered identity provider');
  const nonce = await identity.nonce(address(input.account), providerId);
  typed = identityTypedData(manifest.chainId, fund.identity, { ...input, nonce });
  const signature = await signer.signTypedData(typed.domain, typed.types, typed.value);
  return toJSON({ kind, fundId: fund.id, typed, signature, register: { account: input.account, payload: { data: input.payload }, deadline: input.deadline, signature } });
}

async function main() {
  const args = process.argv.slice(2);
  if (!process.env.FUNDKIT_RPC_URL || args.length < 5) throw new Error('Usage: attest.js nav|custody|identity manifest.json FUND_ID input.json signed.json --keystore FILE');
  const provider = createProvider(process.env.FUNDKIT_RPC_URL);
  try {
    const signer = await connectSigner(provider, args);
    const signed = await signAttestation({ kind: args[0], provider, signer, manifest: JSON.parse(await readFile(args[1], 'utf8')), fundId: args[2], input: JSON.parse(await readFile(args[3], 'utf8')) });
    await writeFile(args[4], JSON.stringify(signed, null, 2) + '\n', { flag: 'wx', mode: 0o600 });
    console.log(`Signed ${args[0]} written to ${args[4]}. Nothing broadcast.`);
  } finally { provider.destroy(); }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main().catch(() => { console.error('Attestation failed. Check signer authorization, chain, payload and keystore.'); process.exitCode = 1; });
