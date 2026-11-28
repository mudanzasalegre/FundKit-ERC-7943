# Pruebas de FundKit

Esta guía describe las pruebas incluidas en FundKit y cómo reproducirlas desde la raíz del proyecto. Cubren los contratos Solidity, su integración y escenarios de seguridad y contabilidad. El SDK, la API y el despliegue local tienen comprobaciones adicionales, explicadas al final.

Las pruebas aportan evidencia sobre los casos ejecutados y el modelo explorado. No constituyen una demostración matemática de corrección ni una auditoría independiente. Las decisiones de diseño, supuestos y limitaciones se documentan en la [revisión de seguridad](../docs/SECURITY_REVIEW.md) y en la [revisión contable](../docs/FUND_ACCOUNTING_REVIEW.md).

## Resultado de la entrega

La ejecución registrada para esta entrega utiliza Foundry **1.10.1**, el perfil `ci` y la semilla **7943212026**:

| Comprobación | Resultado registrado |
| --- | --- |
| Solidity | **264 resultados aprobados en 27 suites**, sin fallos ni pruebas omitidas |
| Fuzzing de funciones | **9 pruebas**, con **2.048 ejecuciones cada una**: 18.432 casos |
| Invariantes con estado | **2 campañas agrupadas**, que comprueban **7 propiedades** |
| Exploración de estado | 512 secuencias por campaña, de profundidad 128: **131.072 llamadas** entre ambas |
| SDK y API, mediante Node | **27 pruebas aprobadas**, contabilizadas por separado |
| Integración local con Anvil | **25 comprobaciones aprobadas**, contabilizadas por separado |

En esta versión de Foundry, las propiedades de un mismo contrato de invariantes aparecen agrupadas en una campaña. Los 264 resultados ya incluyen esas campañas y las nueve pruebas de fuzzing; no deben sumarse de nuevo sus casos generados. El fichero `NoRevertViews.t.sol` contiene una prueba de fuzzing de vistas, no una tercera campaña de invariantes con estado.

La evidencia detallada está en [foundry-summary.json](../reports/foundry-summary.json), [foundry-tests.json](../reports/foundry-tests.json), [foundry-tests.log](../reports/foundry-tests.log) y [los resultados de Anvil](../reports/local-smoke/results.json). Son resultados de la revisión entregada: cualquier cambio posterior requiere volver a ejecutar las comprobaciones pertinentes.

## Entorno y configuración

Se utiliza Foundry **1.10.1** y Solidity **0.8.39**, fijado en [foundry.toml](../foundry.toml). La compilación tiene el optimizador activado con **200 ejecuciones**, `via_ir = true` y destino EVM **Cancun**. `forge-std` está incluido en `lib/`.

| Parámetro | Perfil `default` | Perfil `ci` |
| --- | --- | --- |
| Ejecuciones por prueba de fuzzing | 512 | 2.048 |
| Secuencias por campaña de invariantes | 256 | 512 |
| Profundidad de cada secuencia | 64 | 128 |
| `fail_on_revert` | `false` | `false` |
| Semilla de la ejecución de referencia | Se fija mediante CLI | `7943212026`, fijada mediante CLI |

El perfil cambia la intensidad de las pruebas; mantiene el compilador y los ajustes de compilación. La semilla no está implícita en `foundry.toml`: debe pasarse con `--fuzz-seed` para reproducir la ejecución registrada.

Para las comprobaciones de JavaScript se necesita Node.js **22 o posterior** y npm. Para el recorrido local completo se necesita también `anvil` disponible en `PATH`, o indicar su ruta mediante `ANVIL_BIN`.

## Ejecutar las pruebas de Solidity

Todos los comandos siguientes se ejecutan desde la raíz del repositorio, no desde `test/`.

```bash
forge build
forge test -vv
```

Para reproducir el perfil y la semilla de la entrega:

```bash
FOUNDRY_PROFILE=ci forge test --fuzz-seed 7943212026 -vv
```

La selección de perfil se hace mediante `FOUNDRY_PROFILE`; los límites de invariantes se configuran en `foundry.toml`. No es necesario añadir opciones CLI de invariantes que no correspondan a esta versión de Foundry.

Puede ejecutarse un grupo o contrato concreto:

```bash
forge test --match-path 'test/conformance/*.t.sol' -vv
forge test --match-path 'test/integration/*.t.sol' -vv
forge test --match-path 'test/security/*.t.sol' -vv
forge test --match-path 'test/institutional/*.t.sol' -vv

FOUNDRY_PROFILE=ci forge test --match-contract FundAccountingInvariantTest --fuzz-seed 7943212026 -vv
FOUNDRY_PROFILE=ci forge test --match-contract NoPrivilegeEscalationInvariant --fuzz-seed 7943212026 -vv
```

Las comillas de `--match-path` evitan que el shell expanda el patrón antes de que lo reciba Forge.

El flujo automatizado completo está en [verify.yml](../.github/workflows/verify.yml): comprueba formato, compilación y tamaños, ejecuta Solidity, regenera y contrasta las ABI, ejecuta SDK/API y tipos, despliega en Anvil y revisa el análisis estático. Las nuevas ejecuciones de CI guardan su evidencia en `reports/ci/`.

## Alcance de las suites

| Directorio o fichero | Casos principales |
| --- | --- |
| `conformance/` | Interfaz ERC-7943, transferencias, congelaciones y políticas de cumplimiento; respuestas conservadoras ante módulos que revierten, consumen gas o devuelven datos inválidos |
| `integration/InstantMode.t.sol` | Suscripción y reembolso inmediatos, mínimos de salida, permisos, modo y pausas |
| `integration/RequestProcessMode.t.sol` | Solicitudes, reservas de activos y participaciones, liquidación, comisiones, cancelación y devolución |
| `integration/NavOracleEIP712.t.sol` y `OracleAndCustody.t.sol` | Firmas y dominios EIP-712, nonces, repetición de mensajes, rotación de firmantes, orden temporal, vigencia y consumo de NAV/custodia |
| `integration/YieldAccumulator.t.sol` | Distribución de rendimientos, notificación, donaciones, transferencias y reclamaciones |
| `security/CoreSecurity.t.sol` | Autorización, validación de datos externos, identidades, permisos ERC-2612 y defensas del token y módulos centrales |
| `security/GovernanceLifecycle.t.sol` | Multisig, timelock, revocación de permisos, registros, pausas de emergencia y sus transiciones |
| `security/FundAccountingSecurity.t.sol` | Regresiones contables, decimales, reservas, liquidez, NAV, reembolsos y tokens adversarios |
| `security/FundYieldSecurity.t.sol` | Precisión del acumulador y snapshots, remanentes, conservación de recompensas, déficit y callbacks |
| `security/FundMath512.t.sol` | División de un producto de 512 bits, comparación con un cálculo independiente y casos límite |
| `institutional/` | Factoría y conexión real de contratos, módulos opcionales, condiciones de operación y reversión íntegra ante fallos |
| `invariant/` | Campañas de contabilidad y privilegios, más fuzzing de consultas de solo lectura |

`mocks/` y `utils/FundKitTestBase.t.sol` proporcionan activos, actores y módulos controlados para las pruebas. `test/sdk/SDKFixtures.sol` contiene contratos auxiliares utilizados por la integración local del SDK; su ubicación no convierte las pruebas de Node en pruebas de Forge.

### Seguridad financiera y contabilidad

Las regresiones verifican las conversiones entre activos de **6 decimales** y participaciones de **18 decimales**, además de escenarios de 18 decimales, diferentes NAV y operaciones con redondeo. Se comprueban salidas nulas, mínimos de salida y que un ciclo de suscripción/reembolso no cree activos de liquidación por redondeo.

El reembolso debe iniciarlo el titular de las participaciones. Una aprobación al gestor, incluso mediante `permit`, **no autoriza a un tercero a redirigir el importe de un reembolso**. Las pruebas comprueban el permiso firmado válido, la repetición de firmas y los intentos de operar en nombre de otro titular.

Las solicitudes mantienen reservas separadas de la liquidez disponible. Se comprueban agregados y saldos por solicitud, el pagador original cuando difiere del beneficiario, la devolución tras cancelar, las comisiones fijadas al crear una solicitud y los bloqueos al cambiar modo o tesorería con reservas pendientes. Hay casos de reembolso de solicitudes canceladas mientras el gestor está pausado y de NAV elevado que no permite gastar depósitos pendientes ajenos.

Los activos admitidos deben transferir el importe exacto y mantener sus decimales. Los mocks con comisiones de transferencia y callbacks comprueban rechazo, conservación de saldos y reversión de los cambios de estado. Estos casos verifican amenazas concretas; no certifican compatibilidad con cualquier ERC-20 ni con activos que cambian de saldo por rebases.

### Rendimientos, snapshots y callbacks

Se ejercitan donaciones directas, notificaciones, reclamaciones, cambios de titular y suministro, oferta inicialmente nula, déficit de fondos y recapitalización. En el acumulador se comprueba la conservación de fracciones por cuenta y del remanente global de precisión, incluso con una oferta superior a la escala interna y recompensas de una unidad mínima. En snapshots se comprueban el avance de período, la inmutabilidad de períodos cerrados y que las reclamaciones agregadas no excedan la recompensa asignada.

Los tests con callbacks intentan reentrar durante movimientos de activos y pagos de recompensas. Comprueban tanto la negativa a la operación reentrante como los saldos y derechos resultantes. La combinación de participaciones en reserva de reembolso con distribución de rendimientos no está habilitada: las pruebas verifican esa restricción, sin atribuirle al kit un reparto de derechos en cola que no implementa.

### Módulos institucionales y gobierno

[Institutional.t.sol](institutional/Institutional.t.sol) utiliza la factoría real, con sus catorce clones, configuración atómica, entrega de propiedad y retirada de permisos de arranque. Incluye fondos independientes, conexión de módulos, activación y operaciones financieras. [InstitutionalBoundaries.t.sol](institutional/InstitutionalBoundaries.t.sol) añade **47 casos** centrados en restricciones y reversión ante fallos:

| Módulo | Límites y fallos comprobados |
| --- | --- |
| `CustodyVault` | Permisos y pausas, financiación exacta, revocación y recuperación de la aprobación del gestor, aprobaciones inválidas, reservas pendientes y callbacks |
| `FeeManager` | Inicialización única, autoridad, fondo cerrado y pausado, suministro constante, ausencia de reservas, falta de liquidez, NAV caducado, período repetido y redondeo con seis decimales |
| `JurisdictionProfiles` | Versiones y referencias, listas ordenadas sin duplicados, límites de políticas, retirada de límites anteriores al sustituir un perfil y conservación de excepciones por cuenta |
| `CorporateActions` | Cancelación definitiva, vencimiento, financiación real, token de recompensa correcto, época NAV esperada y reversión de saldos, aprobaciones y estado si falla la ejecución |

El módulo de comisiones periódicas tiene una convención limitada a intervalos de suministro constante; no se presenta como un sistema de igualación individual de comisiones para fondos abiertos. Las acciones de distribución de principal pagan efectivo: las pruebas no las equiparan a una amortización jurídica ni a una quema automática de participaciones.

El gobierno se prueba además en `GovernanceLifecycle.t.sol`: umbrales del multisig, invalidación de aprobaciones tras cambios, consumidores autorizados, retrasos y dependencias del timelock, cancelación, repetición de operaciones y autoridad del adaptador de pausa de emergencia.

### Aritmética `Math512`

Las pruebas calculan el producto de forma independiente, mediante multiplicación por bloques de 128 bits. Para las muestras cuyo cociente cabe en `uint256`, comprueban que el resultado `q` cumple `q * d <= x * y < (q + 1) * d`, comparando los productos completos de 512 bits. También contrastan operandos pequeños con la división nativa y ejercitan operandos máximos, divisores potencia de dos, división por cero y desbordamiento del resultado.

Son comprobaciones deterministas y por muestreo, con un cálculo de referencia distinto de la implementación; no una verificación formal para todos los enteros posibles.

## Qué exploran las invariantes

### Campaña de contabilidad: cuatro propiedades

[FundAccounting.t.sol](invariant/FundAccounting.t.sol) genera secuencias de suscripciones, reembolsos, solicitudes, liquidaciones, cancelaciones, devoluciones, avances de tiempo y cambios autorizados de configuración. Comprueba:

1. Que la oferta total coincide con la suma de saldos de los actores seguidos por el modelo.
2. Que las participaciones del gestor coinciden con las reservas de reembolso por solicitud y con su agregado.
3. Que el tipo, estado e importe restante de cada solicitud son coherentes con sus reservas, sin residuos tras procesarla.
4. Que la tesorería del modelo cubre el valor de las participaciones más las reservas de depósitos pendientes.

Esta campaña utiliza un **conjunto cerrado de actores**, NAV fijo de `1e18`, activo de 18 decimales y tesorería interna en el gestor. Son supuestos de esta campaña, no de todas las pruebas ni de cualquier fondo desplegado. En particular, su cuarta propiedad no garantiza liquidez o solvencia ante una valoración externa creciente, pérdidas de activos reales o una tesorería gestionada fuera del modelo.

El handler dispone de los permisos que necesitan sus operaciones administrativas. `test_handlerExecutesNonVacuousLifecycle` ejecuta un recorrido determinista y comprueba contadores de operaciones exitosas: suscripción, reembolso, solicitudes, liquidación y devolución. Esto verifica que el modelo alcanza esos estados, en lugar de limitarse a llamadas que fallan.

### Campaña de privilegios: tres propiedades

[NoPrivilegeEscalation.t.sol](invariant/NoPrivilegeEscalation.t.sol) genera llamadas de actores sin privilegios. Comprueba que no adquieren roles críticos ni permisos de operador, que la propiedad y las conexiones principales de los contratos permanecen intactas y que no pueden pausar los componentes protegidos.

El modelo usa atacantes y acciones enumerados en su handler. No simula el compromiso de las claves autorizadas, todos los contratos externos posibles ni todas las combinaciones de gobernanza. Los cambios legítimos de gobierno se ejercitan en pruebas separadas.

### Interpretación de los rechazos

`fail_on_revert = false` permite continuar tras rechazos esperados, por ejemplo al intentar cambiar de modo con reservas pendientes. Algunas llamadas adversarias son capturadas dentro del handler. Por ello, los contadores de llamadas y reverts describen la exploración, pero no equivalen al número de operaciones financieras exitosas ni a vulnerabilidades encontradas. Deben interpretarse junto con las propiedades, los contadores del handler y las pruebas de regresión.

## SDK, API y despliegue local

Estas comprobaciones son independientes de las 264 pruebas de Solidity. Desde la raíz del proyecto:

```bash
npm ci
forge build
npm run build:abis
npm test
npm run test:types
npm run smoke
```

Para ejecutar solo las pruebas unitarias de una capa:

```bash
npm run test:sdk
npm run test:api
```

Las pruebas de Node cubren precisión con `bigint`, validación de cantidades, cadena y dominio de firma, transacciones preparadas, destino y selector, permisos de reembolso, lectura consistente de bloques y límites/errores HTTP. `npm run test:types` comprueba los contratos de tipos del SDK; no ejecuta operaciones en cadena. El exportador de ABI verifica la correspondencia de los artefactos con las fuentes compiladas.

`npm run smoke` inicia y detiene una instancia Anvil propia en loopback, cadena **31337**, puerto **18545** por defecto. Puede ajustarse con `FUNDKIT_TEST_PORT` y `ANVIL_BIN`. Usa cuentas locales y un activo de seis decimales creado para la prueba; no envía transacciones a una cadena pública. Comprueba despliegue y configuración, firmas verificadas por Solidity, multisig/timelock, operaciones financieras, permisos, cola, módulos opcionales y lecturas de la API contra contratos reales de esa cadena local.

Los resultados se guardan en `reports/local-smoke/`. La [guía de SDK, API y despliegue](../docs/SDK_API_DEPLOYMENT.md) y la [revisión de esta capa](../docs/SDK_API_SECURITY_REVIEW.md) detallan su alcance y sus supuestos sobre RPC, carteras y operación.

## Cobertura, gas y reproducción de fallos

### Cobertura de código

La medición entregada, limitada a `src/`, registra **87,57 % de líneas**, **88,25 % de funciones** y **49,94 % de ramas**. Véanse [coverage-summary.json](../reports/coverage-summary.json), [coverage.lcov](../reports/coverage.lcov) y [coverage.log](../reports/coverage.log).

Para generar una nueva medición:

```bash
forge coverage --ir-minimum --report lcov
```

Foundry genera el fichero LCOV de esa ejecución. La cobertura utiliza `viaIR` con optimización mínima para poder instrumentar y mapear las fuentes; no es la misma compilación optimizada a 200 ejecuciones usada en las pruebas normales y en el despliegue. Los mapas de fuentes pueden ser imperfectos, especialmente alrededor de ensamblador y código transformado por el compilador. Los porcentajes indican qué rutas instrumentadas se ejercitaron: no cuantifican seguridad, cobertura exhaustiva del bytecode ni validez de las valoraciones o activos externos. La cobertura de ramas pendiente sigue siendo una limitación de esta entrega.

### Gas

```bash
forge test --gas-report --fuzz-seed 7943212026
forge snapshot --fuzz-seed 7943212026
```

Para comparar cambios, conserva versión de herramientas, perfil, semilla, ajustes de compilación y escenarios. El gas de una prueba incluye las operaciones de su escenario; no debe interpretarse sin más como el coste de una única operación de usuario ni como una promesa de coste en todas las redes.

### Fallos reproducibles

Conserva el perfil, la semilla, los argumentos y la secuencia de llamadas que muestre Foundry. Aumenta la verbosidad y filtra el contrato o test afectado, sin reducir de entrada la profundidad de una secuencia que pudiera ser necesaria para reproducirlo:

```bash
FOUNDRY_PROFILE=ci forge test --match-contract FundAccountingInvariantTest --fuzz-seed 7943212026 -vvvv
FOUNDRY_PROFILE=ci forge test --rerun --fuzz-seed 7943212026 -vvvv
```

Para un fallo con otra semilla, sustituye `7943212026` por la registrada y conserva el perfil original. `--rerun` utiliza los fallos que Foundry haya guardado localmente; no sustituye conservar la evidencia al compartir un incidente. Una corrección debe acompañarse de un caso que reproduzca el problema y de las comprobaciones de integración afectadas.
