# SDK de FundKit

JavaScript ESM con declaraciones TypeScript, `ethers` fijado en `package-lock.json` y ABI generada del código compilado. Se importa desde `sdk/src/index.js`; el paquete raíz también exporta ese módulo. No depende de uAgri.

## Preparación

```bash
npm ci
forge build
npm run build:abis
npm test
npm run test:types
```

El exportador compara los hashes de los archivos Solidity con los registrados por el compilador. Si cambió una dependencia sin recompilar, se detiene. No mezcla ABI antiguas con código nuevo.

## Lectura

```js
import { readFile } from 'node:fs/promises';
import { createProvider, FundKitClient, toJSON } from './sdk/src/index.js';

const manifest = JSON.parse(await readFile('deployments/fundkit.json', 'utf8'));
const provider = createProvider(process.env.FUNDKIT_RPC_URL);
const fund = new FundKitClient({
  provider,
  chainId: manifest.chainId,
  fund: manifest.funds[0],
});
console.log(toJSON(await fund.snapshot()));
console.log(toJSON(await fund.investor('0x...')));
provider.destroy();
```

Cada lectura comprueba la cadena, usa un mismo número de bloque y verifica al terminar que su hash no cambió. Esto detecta reorganizaciones durante la lectura; no implica que el bloque tenga finalidad. `navUsable` incluye los requisitos de valoración/custodia consultados por el gestor. Una atestación de custodia es información firmada, no una comprobación independiente del saldo bancario.

## Suscripción con firma en la cartera

Ejemplo para una aplicación con bundler y una cartera EIP-1193. `manifest` debe proceder del despliegue revisado del fondo.

```js
import { BrowserProvider } from 'ethers';
import { FundKitClient, parseUnits } from './sdk/src/index.js';

const provider = new BrowserProvider(window.ethereum);
const signer = await provider.getSigner();
const sender = await signer.getAddress();
const sdk = new FundKitClient({ provider, chainId: manifest.chainId, fund: manifest.funds[0] });
const state = await sdk.snapshot();
const assets = parseUnits('1000.00', state.assetDecimals);
const investor = await sdk.investor(sender);

if (investor.assetAllowance < assets) {
  // Compatible también con tokens que requieren poner a cero una autorización previa.
  if (investor.assetAllowance > 0n) {
    await (await sdk.sendPrepared(signer, sdk.prepare('approveAsset', { sender, amount: 0n }))).wait();
  }
  await (await sdk.sendPrepared(signer, sdk.prepare('approveAsset', { sender, amount: assets }))).wait();
}
const quote = await sdk.quote('deposit', assets);
const minSharesOut = quote.output * 9950n / 10000n; // Tolerancia elegida por la aplicación: 0,5 %.
const transaction = sdk.prepare('deposit', { sender, receiver: sender, assets, minSharesOut });
await sdk.simulate(transaction);
await (await sdk.sendPrepared(signer, transaction)).wait();
```

Los importes se expresan en unidades mínimas con `bigint` o cadenas decimales enteras. El SDK rechaza `number`, fracciones, notación científica y desbordamientos. `parseUnits` convierte una cantidad legible según los decimales del activo. La cotización no garantiza ejecución: intervienen el KYC, la liquidez, las pausas, el plazo y el estado en el momento de minar la transacción.

## Operaciones incluidas

| Grupo | Métodos |
| --- | --- |
| Lecturas | `snapshot`, `investor`, `quote`, `quoteRequest`, `request`, `pendingYield` |
| Aprobaciones | `approveAsset`, `approveShares`; cantidad exacta o cero para revocar |
| Modo inmediato | `deposit`, `redeem`, `redeemWithPermit` |
| Solicitudes | `requestDeposit`, `requestRedeem`, `requestRedeemWithPermit` |
| Cancelación y devolución | `cancelDeposit`, `cancelRedeem`, `claimCanceledDeposit`, `claimCanceledRedeem` |
| Participaciones y rendimientos | `transfer`, `claimYield` |
| Backoffice autorizado | `processDeposit`, `processRedeem` |
| Firmas | `permitTypedData`, `navTypedData`, `custodyTypedData`, `identityTypedData`, codificadores de atestaciones |

Para procesar una solicitud usa `quoteRequest(id)`: calcula el importe con la comisión fijada cuando se creó la solicitud, aunque la configuración actual haya cambiado. `quote()` sirve para operaciones nuevas. Ninguna cotización reserva precio ni garantiza liquidez.

Las cancelaciones y las devoluciones son dos transacciones separadas. En una solicitud de suscripción, la devolución corresponde al pagador, aunque el beneficiario sea otra persona. El SDK fija el propietario del reembolso al emisor de la transacción. Una autorización ERC-2612 firma un allowance; no permite a un tercero escoger el destinatario de un reembolso.

`prepare` construye una transacción sin enviarla. `simulate` ejecuta una consulta y una estimación de gas. `sendPrepared` exige la misma cadena y firmante, un destino y selector admitidos, calldata canónica, ausencia de valor nativo y autorizaciones dirigidas al gestor del fondo. Rechaza autorizaciones ilimitadas. La cartera debe presentar al usuario el destinatario, el importe y las condiciones: la validación técnica no decide por él su intención económica.

## Firmas y rotación

Las firmas NAV y custodia mantienen sus esquemas EIP-712. Obtén el nonce completo con `oracle.signingNonce(localNonce192)`: incorpora la generación de la clave y evita reutilizar firmas tras una rotación. El CLI `scripts/attest.js` lo hace automáticamente.

Para identidad, lee siempre `identity.nonce(account, providerId)`. Es un valor opaco que incorpora generaciones; no se calcula sumando uno al valor anterior. Las revocaciones, cambios administrativos y rotaciones invalidan firmas previas. Los helpers de bajo nivel aceptan el nonce que les proporciones; el CLI lo consulta en cadena antes de firmar.

Para un permiso ERC-2612, `permitTypedData` consulta el nombre del token y el nonce del titular. Firma el objeto mediante `signer.signTypedData(domain, types, value)` y pásalo a `prepare('redeemWithPermit', ...)` con el mismo `sender`, importe y plazo.

Los contratos opcionales restantes se exponen mediante `abis` y `ethers.Contract`; sus cambios de gobierno se preparan con `scripts/operate.js`. No se ofrece un indexador histórico, servicio KYC, custodia de claves o adaptador bancario en este SDK.
