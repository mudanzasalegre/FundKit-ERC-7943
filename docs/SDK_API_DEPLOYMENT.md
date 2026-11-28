# SDK, API y despliegue: guía de entrega

Esta entrega incorpora el código ejecutable de integración que faltaba: SDK, API, despliegue de la factoría y módulos, gobierno mediante multisig/timelock y firma de atestaciones. La prueba local usa una cadena Anvil aislada y un token de seis decimales creado únicamente para pruebas.

## Reproducción

Requisitos: Node.js 22 o posterior, npm y la versión de Foundry indicada en la documentación principal. Solidity queda fijado a 0.8.39 en `foundry.toml`.

```bash
npm ci
forge build
npm run build:abis
npm test
npm run test:types
npm run smoke
```

`npm run smoke` inicia y detiene su propio Anvil en loopback, cadena 31337, puerto 18545. Puede cambiarse el puerto mediante `FUNDKIT_TEST_PORT` y el ejecutable mediante `ANVIL_BIN`. No utiliza una cadena pública ni activos reales. Guarda manifiestos y resultados en `reports/local-smoke/`.

El smoke realiza despliegues completos, firmas realmente verificadas por Solidity, aprobación de dos guardianes, espera de timelock, suscripciones y reembolsos con comisiones, permisos ERC-2612, solicitudes y devoluciones, además de lecturas HTTP contra los contratos. Los tests unitarios cubren entradas, dominios de firma, red, destinos/selector de las transacciones, precisión numérica, acceso HTTP, límites y fallos.

## Despliegue de un fondo

1. Copia `config/deployment.example.json` y sustituye todas las direcciones, hashes y términos. El ejemplo contiene marcadores, no direcciones que deban usarse con dinero. Cada cantidad/configuración entera se representa como cadena.
2. Elige un activo ERC-20 estable en decimales, sin rebases ni comisiones de transferencia. La configuración admite de 0 a 18 decimales. Identifica los firmantes NAV, custodia y KYC, guardianes, umbral, plazos, comisiones y documento de emisión.
3. Comprueba la configuración sin enviar operaciones:

```bash
node scripts/deploy.js config/my-fund.json
```

4. Despliega con una cartera cifrada y un RPC de la cadena seleccionada:

```bash
export FUNDKIT_RPC_URL=https://your-rpc.example
# Establece FUNDKIT_KEYSTORE_PASSWORD localmente, sin guardarlo en el repositorio.
node scripts/deploy.js config/my-fund.json --broadcast --keystore /secure/deployer.json --out deployments/my-fund.json
```

También existe `--local-unlocked`, limitado a RPC loopback y cadena 31337. No es un mecanismo de firma habilitado en otras redes. `FUNDKIT_CONFIRMATIONS` controla cuántas confirmaciones espera el CLI.

El despliegue crea implementaciones inicializadas con propietario inaccesible `address(1)`, después la factoría. Ésta clona catorce módulos, los configura, entrega la propiedad al timelock y elimina sus privilegios de arranque en una sola transacción. El gestor queda pausado. El CLI verifica propietarios, retraso, ausencia de roles de arranque, recibos y código desplegado antes de declarar terminada la creación.

El manifiesto incluye cadena, direcciones, transacciones, bloques, hashes del código y argumentos de constructor. Se guarda un checkpoint después de cada despliegue. Si hay un fallo, inspecciona ese checkpoint y los recibos antes de reintentar. Las plantillas existentes no deben confundirse con contratos que admitan operaciones de usuarios.

Para crear otro fondo con la misma factoría, añade `factory` al JSON de configuración. El creador autorizado debe ser el firmante y el nuevo `salt` debe ser único. Cada fondo tiene almacenamiento y gobierno separados.

## Módulos opcionales

`deploy-addons.js` admite acumulador **o** snapshots, comisiones periódicas, bóveda de custodia, acciones corporativas, perfiles jurisdiccionales, un contrato de consultas y un adaptador de pausa de emergencia. El fondo debe estar pausado y sin reservas pendientes. Los rendimientos se eligen una sola vez, en modo inmediato y antes de emitir la primera participación.

```bash
node scripts/deploy-addons.js deployments/my-fund.json config/my-addons.json deployments/my-addons --broadcast --keystore /secure/deployer.json
```

Produce un manifiesto ampliado y un plan de conexión que debe aprobar el gobierno. Crear los contratos no conecta automáticamente sus permisos al fondo. El plan configura permisos específicos, mantiene la pausa y puede trasladar la tesorería interna a la bóveda de forma atómica.

`emergencyPause: true` instala el adaptador y `emergencyOperators` define sus operadores. El plan lo vincula al core y le concede exclusivamente el rol de guardián necesario para pausar. No sustituye al multisig principal. Los operadores pueden detener transferencias, operaciones y uso de NAV; la reanudación se hace desde el gobierno del core, y los getters del adaptador reflejan ese estado real.

Las comisiones periódicas se inicializan posteriormente mediante `initializeFees(referenceHash)`, con participaciones emitidas, suscripciones cerradas, gestor pausado, ausencia de reservas y NAV/custodia válidos. Su intervalo exige suministro constante; no es un motor de equalización individual de comisiones para fondos abiertos. Un perfil jurisdiccional se publica con sus parámetros y documentos; no contiene leyes preprogramadas.

## Activación y operaciones de gobierno

Antes de activar el fondo publica atestaciones NAV/custodia vigentes y define el proceso KYC. Genera el plan a partir de `config/activation.example.json`, reemplazando ID y referencia:

```bash
node scripts/operate.js plan deployments/my-fund.json config/activation.json deployments/activation-plan.json
```

Cada guardián revisa el JSON y aprueba el mismo hash con su propia cartera:

```bash
node scripts/operate.js approve deployments/activation-plan.json --broadcast --keystore /secure/guardian-1.json
node scripts/operate.js approve deployments/activation-plan.json --broadcast --keystore /secure/guardian-2.json
node scripts/operate.js schedule deployments/activation-plan.json --broadcast --keystore /secure/relayer.json
node scripts/operate.js status deployments/activation-plan.json
```

Después de cumplirse el timelock:

Comprueba de nuevo la vigencia del NAV y de la custodia y publica atestaciones recientes antes de
ejecutar la activación. Los ejemplos usan 86.400 segundos tanto de retraso de gobierno como de
antigüedad máxima: un reporte publicado antes de programar la operación puede haber caducado al
ejecutarla. Su renovación corresponde a los firmantes autorizados, no exige acortar el timelock.
El `validUntil` del NAV y los plazos de las firmas también deben seguir vigentes.

```bash
node scripts/operate.js execute deployments/activation-plan.json --broadcast --keystore /secure/relayer.json
```

El contrato rechaza una ejecución prematura. Los planes están vinculados a cadena, contratos, calldata, salt y configuración del multisig. El CLI vuelve a calcular los hashes antes de actuar. Un cambio de firmantes invalida aprobaciones previas; genera y revisa un nuevo plan cuando proceda.

Las llamadas del plan se especifican como `{module, method, args}` y se codifican con la ABI compilada. Esto permite conectar módulos, configurar operadores, pausar/reabrir, ajustar políticas, publicar perfiles o ejecutar acciones corporativas. La firma de gobierno sigue siendo necesaria; el CLI no la reemplaza.

## Firma de atestaciones

```bash
node scripts/attest.js nav deployments/my-fund.json FUND_ID input-nav.json signed-nav.json --keystore /secure/nav-signer.json
node scripts/attest.js custody deployments/my-fund.json FUND_ID input-custody.json signed-custody.json --keystore /secure/custody-signer.json
node scripts/attest.js identity deployments/my-fund.json FUND_ID input-identity.json signed-identity.json --keystore /secure/kyc-signer.json
```

El CLI consulta el nonce correcto y comprueba que el firmante sea el autorizado. Genera la firma y el payload; no los transmite automáticamente. Cualquier relayer puede presentar `submitSignedNav(encoded, reference)` o `submitSignedCustody(encoded, reference)`; el contrato verifica firma, generación, nonce, plazo y datos. Para identidad se utiliza `register(account, {data: payload}, deadline, signature)`.

Entradas NAV: `nav1e18`, `timestamp`, `epoch`, `validUntil`, `sigDeadline` y, opcionalmente, `localNonce`. Custodia: `totalUnderlyingAssets`, `asOfTimestamp`, `reportHash`, `sigDeadline` y `localNonce` opcional. Identidad: `account`, `payload` y `deadline`. Todas las cantidades enteras son cadenas decimales. Sin `localNonce`, el script crea 192 bits aleatorios y consulta la generación vigente del oráculo.

Los scripts Solidity de firma originales también comprueban los anchos de los enteros y obtienen la generación del oráculo. Para automatizaciones con claves cifradas se recomienda el CLI de Node. La API nunca necesita las claves de estos firmantes.

## Qué cubre esta capa

El kit cubre la integración con los contratos, la preparación de firmas y la ejecución verificable de su despliegue. La documentación de [SDK](../sdk/README.md) y [API](../api/README.md) detalla sus interfaces. La cadena de permisos no garantiza por sí misma que un activo exista, que una valoración sea correcta o que un informe de custodia sea veraz. Esas responsabilidades pertenecen al emisor, custodio y operadores del fondo.

No se incluye una web comercial, una base de datos de expedientes de inversores, un servicio que examine documentos KYC, un banco/custodio integrado ni un puente entre cadenas. La API tampoco convierte una aprobación administrativa en un servicio de firma alojado.

La capa operativa añadida posteriormente en `ops/` sí ofrece indexación y reproducción acotada de eventos, conciliación y persistencia JSON o PostgreSQL. Sus límites son 4.096 tramos de hasta 512 bloques cada uno, 100.000 eventos, 10.000 direcciones, 10.000 solicitudes y 64 MiB por historial serializado; no es un servicio de indexación histórica ilimitada. Consulta [INSTITUTIONAL_TESTNET.md](INSTITUTIONAL_TESTNET.md) y [OPERATIONAL_RESILIENCE.md](OPERATIONAL_RESILIENCE.md) para sus modelos de confianza, almacenamiento y recuperación.
