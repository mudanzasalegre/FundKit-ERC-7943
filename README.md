# FundKit 3.0.0-rc.3 — Evidence Closure & Audit Handoff

The current candidate adds automatic collection and verification of all eleven original CI artifact archives. The `FundKit verified audit packet` workflow waits for the four required exact-commit workflows, downloads bounded archives without forwarding GitHub credentials to storage, and publishes a packet only after source, digest and semantic verification. See [the rc.3 verification and handoff guide](docs/EVIDENCE_CLOSURE.md) for commands, compositional fee proof scope, failure diagnostics and remaining public deployment requirements.

The report is engineering evidence. Public lifecycle verification, independent audit and production approval remain separate gates.

Kit independiente para emitir y administrar participaciones de fondos y otros activos financieros
tokenizados. Incluye contratos Solidity, gobernanza, herramientas de despliegue, SDK JavaScript con
tipos TypeScript, API HTTP y pruebas reproducibles. No contiene dependencias ni lógica de uAgri.

**Estado:** candidata a auditoría independiente, sin aprobación de producción. La validación pública y el dominio simbólico amplio siguen pendientes de evidencia nueva. Los resultados de 2.1.0-rc.1 son históricos y no validan las fuentes modificadas.
Las evidencias históricas resumidas de 2.1 están en [`reports/verification.json`](reports/verification.json)
y el alcance de la revisión en [`docs/SECURITY_REVIEW.md`](docs/SECURITY_REVIEW.md).

## Qué hace, en pocas palabras

Un inversor identificado aporta una moneda ERC-20 aceptada por el fondo y recibe participaciones.
El gestor calcula cuántas corresponden usando un valor liquidativo firmado, llamado NAV. Las
participaciones solo se mueven entre cuentas admitidas por las reglas del fondo. Los reembolsos
queman participaciones y entregan dinero disponible. Cuando el fondo trabaja por ventanas, las
solicitudes permanecen separadas en depósito hasta que se procesan o se devuelven.

La tecnología registra movimientos, permisos y documentos. La existencia, valoración y recuperación
de los activos financieros externos dependen del vehículo, el administrador y el custodio que se
integren con cada fondo.

## Contenido

| Carpeta | Contenido |
| --- | --- |
| `src/core`, `src/fund` | Token ERC-20/ERC-7943, permit EIP-2612 y suscripciones/reembolsos |
| `src/compliance`, `src/control` | Identidades, reglas, congelaciones, ejecución forzosa y pausa |
| `src/oracle`, `src/registry` | NAV y custodia firmados, documentos y pruebas |
| `src/settlement`, `src/yield` | Cola, dividendos acumulados y repartos por cierre de período |
| `src/governance`, `src/access` | Multisig, timelock y permisos |
| `src/factory` | Creación atómica de fondos aislados y registro de su ciclo de vida |
| `src/fees`, `src/custody` | Comisiones de períodos cerrados y tesorería de custodia |
| `src/corporate`, `src/policy`, `src/reporting` | Operaciones corporativas, perfiles versionados y consultas |
| `sdk` | Cliente, validación, firmas estructuradas y ABI generada del código compilado |
| `api` | Consultas HTTP y preparación de transacciones sin firmar |
| `scripts`, `script` | Despliegue, gobierno, firmas, componentes opcionales y prueba local completa |
| `test`, `ci`, `reports` | Pruebas Solidity/JS, controles de integración y evidencias |

## Entorno reproducible

- Solidity **0.8.39**, fijado en los contratos y en `foundry.toml`.
- Foundry **1.10.1** y `forge-std` **1.17.0**; este último viene incluido con sus licencias.
- Objetivo EVM **Cancun**, optimizador **200** iteraciones, compilación **via IR**.
- Node.js **22 o superior**. Las dependencias npm están fijadas en `package-lock.json`.

La ejecución histórica de 2.1 usó Node.js **24.22.3** y npm **11.19.1**; las versiones y
los hashes de las herramientas se conservan en `reports/toolchain-provenance.json`.

La entrega conserva los límites de tamaño de contrato de Cancun; no aumenta artificialmente
`code_size_limit`. No usa instrucciones de la EVM experimental de Amsterdam. La selección de
Cancun debe contrastarse con la red concreta antes de desplegar.

## Empezar

Después de extraer el ZIP, puedes comprobar los archivos entregados contra su manifiesto:

```bash
python3 ci/check_release.py
```

En Linux, macOS o WSL2 con Foundry instalado:

```bash
foundryup --install v1.10.1
npm ci
forge build
npm run build:abis
forge test
npm test
npm run test:types
npm run smoke
```

`npm run smoke` arranca una Anvil aislada, despliega un activo de prueba y ejecuta el ciclo completo.
No necesita claves de producción ni despliega en una red pública. Si `anvil` no está en `PATH`,
se puede indicar su ruta mediante `ANVIL_BIN`.

En Windows se recomienda ejecutar estos comandos dentro de **WSL2/Ubuntu**. La API y el SDK también
funcionan en Node.js para Windows; los comandos de Foundry de esta guía usan el entorno Unix.

### Pruebas ampliadas

```bash
FOUNDRY_PROFILE=ci forge test -vv
forge snapshot
forge coverage --ir-minimum --report lcov
python3 -m pip install -r ci/requirements-audit.txt
python3 ci/run_static_analysis.py
python3 ci/check_slither.py reports/slither.json reports/slither-triage.json
```

El perfil CI realiza **2.048 casos por prueba de fuzz** y configura los invariantes con **512
ejecuciones de profundidad 128**. Las transacciones que revierten se contabilizan; los escenarios
de contabilidad incluyen además un ciclo determinista para comprobar que sus operaciones sí
se ejecutan y que los invariantes no pasan únicamente por rechazar todas las llamadas.

## Despliegue y activación

La guía completa es [`docs/SDK_API_DEPLOYMENT.md`](docs/SDK_API_DEPLOYMENT.md). El flujo es:

1. Preparar la configuración con la red, moneda, firmantes, multisig, plazos y documento del fondo.
2. Validar el archivo y desplegar las implementaciones bloqueadas y la factoría.
3. Crear el fondo: catorce clones se inicializan y entregan su propiedad al timelock en una sola
   transacción. La factoría pierde todos sus permisos administrativos de arranque sobre ese fondo.
4. Publicar NAV y custodia válidos, registrar inversores y configurar operadores concretos.
5. Aprobar la activación por multisig y ejecutar la operación después del plazo del timelock.

Cada fondo nace **pausado**, con KYC obligatorio y sin inversores habilitados por defecto. La
factoría exige al menos dos firmantes, un umbral de al menos dos y un timelock de entre uno y
treinta días. La ejecución de una operación ya aprobada y madura puede hacerla cualquier cuenta;
eso no concede el derecho a programarla ni modificarla.

Los contratos clonados son **inmutables**. Esta versión requiere nuevos despliegues; no es una
actualización de almacenamiento compatible para introducirla sobre proxies antiguos.

## SDK y API

El SDK usa enteros `bigint` y cantidades en unidades mínimas. Una moneda de 6 decimales representa
1 unidad con `1000000n`; una participación de 18 decimales usa `1000000000000000000n`. No se debe
convertir dinero a `number` ni calcularlo con decimales de coma flotante.

El cliente prepara y envía transacciones con la cartera que le proporcione la aplicación. La API
solo consulta datos y construye transacciones **sin firmar**: no guarda claves ni dispone del dinero
de los inversores. Documentación, ejemplos y OpenAPI: [`docs/SDK_API_DEPLOYMENT.md`](docs/SDK_API_DEPLOYMENT.md).

## Decisiones de seguridad y contabilidad

- Un `permit` autoriza un gasto; no autoriza a otra persona a elegir el beneficiario de un reembolso.
  El titular debe solicitar su propio reembolso. La dirección configurada como gestor es el único
  emisor y quemador operativo de participaciones.
- Los depósitos pendientes se restan de la liquidez disponible. Sus devoluciones van al pagador
  original, aunque el beneficiario de la futura suscripción sea otra persona.
- Las solicitudes conservan su comisión al crearse. Un cambio posterior de tarifas no modifica
  retrospectivamente las condiciones de solicitudes abiertas.
- Se comprueba cuánto dinero sale y cuánto llega. Los tokens con comisión de transferencia,
  cambios automáticos de saldo o comportamiento ERC-20 incompatible no son activos admitidos.
- Las transferencias libres al gestor, la congelación de su saldo y los traslados forzosos de su
  depósito de participaciones están bloqueados para preservar las reclamaciones de la cola.
- El redondeo de suscripciones y reembolsos es hacia abajo y se rechazan resultados cero. Los
  dividendos conservan fracciones por cuenta y restos globales de precisión sin crear deuda ficticia.
- Las claves rotadas invalidan firmas antiguas; los nonce, cadena y dirección verificadora forman
  parte de la protección contra repetición. Los módulos de control fallan de forma restrictiva.
- Un guardián u operador puede detener su ámbito operativo. El adaptador opcional `EmergencyPause`
  debe enlazarse y recibir un rol de guardián; entonces propaga las pausas al núcleo real. La reapertura exige la autoridad
  de gobierno correspondiente. La reserva de recompensas y el dinero de inversores no son barribles.

## Límites funcionales explícitos

**Dividendos y cola.** Los módulos de dividendos se conectan antes de la primera emisión. No se
permite combinar participaciones en cola de reembolso con un módulo de dividendos: atribuir el
reparto al saldo agregado del gestor dañaría los derechos individuales. Se elige el modo apropiado
o se desarrolla una capa de derechos de depósito específica antes de combinar ambos productos.

**Comisiones periódicas.** `FeeManager` sirve para intervalos de una serie cerrada sin cambios de
oferta. Usa AUM al cierre, días reales/365 y una marca de máximo anterior, después de comisiones.
Un cambio de oferta invalida el período; un reinicio explícito renuncia a las comisiones aún no
liquidadas y exige un NAV posterior al último cambio. No implementa igualación por inversor de
comisiones de éxito para un fondo abierto con entradas y salidas continuas.

**Operaciones corporativas.** Los repartos están financiados y son ejecutables una sola vez.
La fecha efectiva establece cuándo pueden ejecutarse; no crea derechos sobre una fecha de registro
histórica. `YieldAccumulator` remunera a los titulares actuales al ingresar la recompensa.
`SnapshotModule` usa los saldos al cerrar el período y necesita ese cierre explícito. Un reparto de
principal entrega efectivo; no modifica automáticamente un contrato financiero externo.

**Custodia y regulación.** Un informe firmado acredita quién declaró un dato, no la solvencia del
custodio. Los perfiles de jurisdicción son parámetros y hashes de documentos aportados por el
operador; no incluyen una determinación jurídica sobre España, la UE ni Centroamérica. No hay
conector bancario, KYC externo, bridge desplegado ni mercado secundario automático en este kit.

**Gobernanza.** El timelock mantiene facultades sobre módulos y política. El multisig reduce la
dependencia de una sola clave, pero no elimina la confianza en los administradores ni verifica el
valor económico de activos externos. Las pausas, caducidad del KYC o falta de efectivo pueden
retrasar pagos. Una devolución de participaciones canceladas sigue sometida a los controles del token.

## Documentación y evidencias

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md): componentes y flujos.
- [`docs/MIGRATION.md`](docs/MIGRATION.md): cambios de integración y despliegues anteriores.
- [`docs/SECURITY_REVIEW.md`](docs/SECURITY_REVIEW.md): hallazgos, alcance, pruebas y riesgos restantes.
- [`docs/FUND_ACCOUNTING_REVIEW.md`](docs/FUND_ACCOUNTING_REVIEW.md): detalles económicos y de precisión.
- [`docs/CORE_SECURITY_REVIEW.md`](docs/CORE_SECURITY_REVIEW.md): firmas, permisos, oráculos y estándar.
- [`docs/GAS.md`](docs/GAS.md): tamaños, mediciones de despliegue y decisiones de optimización.
- [`reports/verification.json`](reports/verification.json): resultados de esta entrega.
- [`reports/slither-triage.json`](reports/slither-triage.json): valoración de avisos concretos del analizador.
- [`reports/local-smoke/results.json`](reports/local-smoke/results.json): operaciones reales en Anvil.

El código propio usa licencia MIT. Las dependencias conservan sus licencias respectivas. Esta
entrega es una base de integración verificable; la revisión realizada aquí no es una certificación
ni una auditoría externa independiente.

## Validación de Glamsterdam

Ejecutar `npm run test:glamsterdam` para validar las tres EVM. El objetivo portable continúa siendo Cancun. Véase [estado de la release](docs/RELEASE_STATUS.md). Los scripts no autorizan mainnet en esta candidata.

## Verificación formal y diferencial (2.3)

Consulta [alcance, hipótesis y propiedades](docs/FORMAL_VERIFICATION.md). Ejecuta `python3 -m pip install -r formal/requirements.txt`, `python3 formal/verify.py`, `python3 formal/vectors.py --check` y `forge test --match-path 'test/formal/*.t.sol'`. La revisión estática anterior no aprueba las nuevas fuentes.

## Operación institucional de testnet (2.4)

Indexador financiero de solo lectura, conciliación por bloque canónico, checkpoints persistentes y recuperables, verificación de reservas y participaciones, API local de operaciones y métricas Prometheus. `npm run test:ops` valida el núcleo; `npm run ops:preflight -- config/deployment.sepolia.example.json` comprueba una configuración de testnet editada. `npm run ops:sync -- /private/deployment.json`, `npm run ops:watch -- /private/deployment.json` y `npm run ops:serve` utilizan el directorio privado `FUNDKIT_OPS_DIR`. Consulta [procedimiento, límites y respuesta a incidentes](docs/INSTITUTIONAL_TESTNET.md). Sin auditoría aprobada, sin despliegue público certificado ni autorización de producción.

## Resiliencia operativa (2.5)

Persistencia PostgreSQL con tablas normalizadas de checkpoints/eventos, escritura atómica con concesión temporal y generación, verificación de hashes, quórum RPC fijo por sesión, incidentes persistentes, API de lectura, copia y restauración sin sobrescritura. Consulta [Operational Security & Resilience](docs/OPERATIONAL_RESILIENCE.md). Ejecuta `npm run test:resilience` y, solo con dos bases PostgreSQL de prueba aisladas, `npm run test:postgres`. Sin aprobación de producción ni despliegue público certificado.

## Audit & Release Engineering (2.6)

Revisión interna incremental de los 158 avisos de Slither con evidencia individual y bloqueo por fuente/configuración, análisis simbólico acotado de Math512, comprobaciones SQL de readiness, política de dependencias, SBOM CycloneDX y ZIP reproducible con huellas de compilación. Ejecuta `npm run test:release`, `npm run release:check` y `npm run release:bundle`. Consulta [Audit & Release Engineering](docs/AUDIT_RELEASE_ENGINEERING.md). El resultado sigue siendo una candidata no firmada y no aprobada para producción.

## Institutional Validation & Deployment (2.7)

Ciclo financiero demostrable con activo de liquidación exclusivo de pruebas, diario de recibos, verificación de fábrica y clones contra artefactos de compilación, aprobación multisig/timelock y conciliación a un bloque canónico común. Ceremonia Sepolia explícita por operación, sin secretos en CI. Pruebas de carga sintética y recuperación contra PostgreSQL real. Consulta [Institutional Validation](docs/INSTITUTIONAL_VALIDATION.md). `npm run test:validation` ejecuta controles negativos; `npm run validation:ceremony` prepara, ejecuta con autorización explícita o verifica el ciclo. Ningún despliegue público, auditoría independiente ni certificación de producción se presume por generar evidencias locales.

## Public Validation & Audit Candidate (3.0)

Consulta [procedimiento y gates](docs/PUBLIC_AUDIT_CANDIDATE.md). Ejecuta `npm run test:candidate`, `npm run candidate:ci -- /private/ci-gates.json` y `npm run validation:public-audit -- /private/manifest.json /private/journal.json /private/public-evidence.json`. El último comando vuelve a consultar Sepolia y no firma ni transmite transacciones. El comprobador CI consulta GitHub para el commit exacto, no acepta como aprobación un JSON suministrado por terceros. Ningún comando concede permiso de producción.

## Public Testnet & Audit Readiness (3.0-rc.2)

La [guía rc.2](docs/AUDIT_READINESS.md) describe el control de contenido de artefactos de CI, la reproducción histórica por bloque finalizado y la descomposición de la prueba de comisiones. `npm run test:packet` y `npm run test:checkpoint` ejecutan los nuevos controles. `npm run candidate:packet -- /private/raw-artifacts /private/audit-packet.json` consulta GitHub y contrasta los ZIP originales con el árbol exacto. La revalidación Sepolia acepta `--checkpoint NUMBER HASH`; no afirma readiness actual si el bloque es histórico. No autoriza mainnet.
