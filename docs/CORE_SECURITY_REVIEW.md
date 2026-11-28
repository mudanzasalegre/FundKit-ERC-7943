# Revisión de seguridad de núcleo, permisos e identidad

Fecha: 28 de noviembre de 2026. Alcance: `src/core`, `src/access`, `src/compliance`, `src/control`, `src/governance`, `src/oracle`, `src/registry`, sus interfaces y pruebas. Esta revisión es una revisión de ingeniería interna acompañada de pruebas ejecutadas; no sustituye una auditoría independiente ni una verificación formal.

## Cambios y motivos

| Hallazgo en el paquete inicial | Corrección | Evidencia principal |
| --- | --- | --- |
| La interfaz anunciada era una versión anterior de ERC-7943. `canTransfer` también rechazaba operaciones únicamente por falta de saldo. | Interfaz actual `0x3edbb4c4`, `canSend` y `canReceive`; se conserva la interfaz antigua y `canTransact` para compatibilidad. Una falta de saldo sin congelación se resuelve en ERC-20. | Conformance y `test_erc7943EligibilityIndependentOfBalanceAndPause`. |
| Un módulo podía devolver una palabra distinta de 0/1 y ser interpretado como `true`. Las llamadas de escritura y de consulta tenían presupuestos distintos. | Respuestas ABI exactas de 32 bytes; booleanos canónicos; llamadas estáticas acotadas y reserva de gas; la transferencia utiliza los mismos chequeos acotados. | Pruebas de módulo malformado, gas agotado, reversión y consulta con gas reducido. |
| Los hooks de cumplimiento podían reentrar en los movimientos del token. | Guarda compartida para transferencias, emisión, quema, incautación y congelación. | `test_transferHookReentrancyRollsBackEverything`: se revierten todos los balances. |
| Una incautación hacia la misma cuenta podía reducir la congelación sin retirar participaciones. | Rechazo de incautaciones hacia la misma dirección. | `test_forcedSelfTransferCannotUnlockFrozenBalance`. |
| El gestor podía recibir participaciones no asociadas a una solicitud, o sufrir congelaciones/incautaciones que rompieran el escrow. | Entradas al gestor solo iniciadas por él; prohibidos congelación e incautación del escrow. Los helpers administrativos de FreezeManager pasan por el token y emiten su evento canónico. | Pruebas de escrow y `test_freezeAdminPathEmitsCanonicalTokenEvent`. |
| Otros minters con rol podían saltarse la contabilidad del gestor explícito. | Cuando existe FundManager explícito es la única autoridad de emisión/quema. El fallback por rol solo existe si no hay gestor configurado. No se puede reemplazar un gestor reconocido, ni cambiarlo después de haber emitido participaciones. | `test_roleCannotBypassConfiguredManagerAccounting`, tests de integración de FM. |
| Cambiar o adjuntar un módulo de rentas con participaciones en circulación desincronizaba derechos. | Solo puede adjuntarse antes de la primera emisión; después no puede retirarse ni reemplazarse. No se adjunta a un gestor ya configurado en modo de cola. | Suite de contabilidad de rentas y pruebas de configuración. |
| La rotación del propietario conservaba el privilegio de administrador anterior. | RoleManager retira el DEFAULT_ADMIN_ROLE del propietario anterior y su grant pendiente. | `test_ownershipRotationRemovesOldDefaultAdmin`. |
| Un tercero podía consumir una aprobación de multisig pendiente. | Consumidores explícitos, configurables exclusivamente mediante la propia multisig; inicializador atómico para la factoría. | `test_approvalCannotBeGriefConsumed`. |
| La dirección cero abría cualquier rol de timelock. | Solo puede abrir EXECUTOR_ROLE. Programar, cancelar y administrar siguen requiriendo autorización. | `test_onlyExecutorCanBeOpen`. |
| Pausar y reanudar tenían la misma autoridad operativa. | Los guardianes/operadores pueden pausar; reanudar requiere propietario o administrador autorizado. | Prueba de separación de pausa/reanudación. |
| El helper EmergencyPause cambiaba indicadores locales sin detener realmente el token ni el gestor. | Se convierte en adaptador opcional con vínculo al núcleo inmutable tras configurarlo. Sus funciones solo propagan pausas y sus getters leen el estado real del núcleo. Sin vínculo, las operaciones y consultas de pausa revierten. | `EmergencyPauseLifecycleTest` verifica transferencias, suscripciones, pausa de oráculo, reanudación por gobernanza y rechazo de secuestro del vínculo. |
| Attestations de identidad preemitidas podían restaurar una identidad revocada o sobrescribir una decisión administrativa. | Nonce opaco dependiente de generaciones de cuenta y proveedor; revocación explícita; identidades administrativas fijadas hasta `clearAdminIdentity`. | Cuatro regresiones de identidad: replay, revocación, rotación de ida y vuelta y override. |
| Una clave de oráculo retirada y posteriormente restaurada podía volver a validar firmas antiguas no consumidas. | Nonces separados por generación de firmante; bits altos 64 para generación y bajos 192 para nonce local. Helper `signingNonce(uint192)`. | Regresiones de rotación de ambos oráculos. |
| Timestamps futuros/cero o una pausa de custodia podían ser interpretados como evidencia utilizable. | Rechazo al recibir NAV o reportes futuros/cero; reporte de custodia requiere hash no vacío; `isFresh` devuelve falso mientras esté pausado. | Pruebas de custodia/NAV y `test_futureZeroAndEmptyReportsRejectedAndPausedIsNotFresh`. |
| Transferirse a sí mismo duplicaba el saldo al comprobar límites; los contadores diarios podían truncarse a 224 bits. | El límite de tenencia se omite para transferencias a la misma cuenta; se comprueba el ancho del contador diario antes de almacenarlo. | Regresiones de autoconsumo y límites de representación. |
| El cálculo auxiliar de custodia asumía unidades iguales. | Nuevo `maxShareSupplyForDecimals`, con decimales explícitos y matemática de precisión completa compartida. | Prueba de 6 decimales y NAV de 2. |

El núcleo expone `supplyNonce` y `lastSupplyChangeTimestamp`, actualizados en cada emisión/quema no nula. Permiten comprobar tanto la actividad de emisión como su fecha, incluso cuando dos operaciones dejan el suministro total igual.

## Firmas y compatibilidad

El token incluye EIP-2612 con dominio ligado a nombre, versión `1`, cadena y dirección del token, nonces secuenciales, fecha límite y rechazo de firmas con `s` alta. **Una firma de permit autoriza gasto; no autoriza por sí sola un beneficiario de reembolso.** La autorización del reembolso se verifica en FundManager.

La firma de identidad mantiene el tipo `Register(address account,uint256 payload,uint32 providerId,uint256 nonce,uint256 deadline)`. El integrador debe leer `nonce(account,providerId)` y tratarlo como opaco; no debe calcularlo sumando uno. La firma NAV/custodia mantiene sus tipos EIP-712, pero tras una rotación debe obtener el nonce con `signingNonce(localNonce)`. Las firmas anteriores a esa rotación quedan invalidadas aunque se vuelva a instalar la misma clave.

Se trata de nuevas implementaciones para nuevos despliegues. Los contratos no tienen mecanismo UUPS de actualización. No se debe reutilizar este almacenamiento para una actualización de proxy existente sin análisis y migración específicos.

### Configuración del adaptador opcional EmergencyPause

La factoría sigue usando `MultisigGuardian` y no instala este adaptador. Si una integración necesita operadores dedicados a emergencias, su propietario debe ejecutar una única vez `bindCore(core)` y la gobernanza del núcleo debe conceder al adaptador únicamente `GUARDIAN_ROLE`. Si ese rol exige aceptación, la gobernanza debe ejecutar atómicamente la desactivación temporal del requisito, el grant y la restauración del requisito: el adaptador no ejecuta llamadas administrativas genéricas y no puede aceptar un grant pendiente. `bindCore` exige código y compatibilidad con la interfaz actual ERC-7943, pero no concede permisos por sí mismo. Un vínculo erróneo requiere desplegar otro adaptador.

Las tres operaciones `pauseTransfers(true)`, `pauseFundOps(true)` y `pauseOracle(true)` afectan realmente al núcleo. Su propietario y operadores no pueden usar el adaptador para reanudar: una llamada con `false` revierte. La reanudación se realiza directamente sobre el núcleo por su propietario o administrador autorizado; los getters del adaptador reflejan inmediatamente ese cambio. No se debe conceder `DEFAULT_ADMIN_ROLE` al adaptador. Su registro de aprobaciones de un solo uso conserva el comportamiento anterior y puede utilizarse sin vínculo al núcleo.

Esta corrección cambia la configuración y la disposición de almacenamiento del helper anterior: no se debe copiar sobre un proxy ya existente. Para migrar una integración anterior se despliega un adaptador nuevo, se enlaza y autoriza, se cambian las referencias operativas y se retiran los permisos del anterior. Las aprobaciones pendientes no se copian automáticamente y las operaciones consumidas continúan ligadas a su contrato original.

## Revisión de alertas Slither iniciales

Se conserva el informe bruto en `reports/slither-initial.json`. Las alertas automáticas se clasifican por su contexto; no se equipara una alerta de la herramienta a una vulnerabilidad confirmada.

| Detector / identificador inicial | Tratamiento y razonamiento |
| --- | --- |
| `arbitrary-send-eth`, `24f46355…` (MultisigGuardian.execute) | Comportamiento intencional: es un ejecutor genérico. El hash aprobado liga cadena, propia multisig, época, destino, valor, datos, caducidad y salt. Se exige umbral, se consume antes de llamar y hay guarda de reentrada. Se prueban falta de umbral y replay. |
| `reentrancy-eth`, `e831dd02…`, `fedab46e…` (Timelock execute/batch) | Endurecido: la operación se marca consumida antes de la interacción, además de la guarda global. Si un destino falla se revierte también el estado del timelock. |
| `uninitialized-state`, `94e48137…` (DocumentRegistry._history) | Falso positivo: el mapping de arrays tiene estado vacío por defecto; `recordDocument` hace `push` mediante una referencia storage al array correcto. No requiere una inicialización global de claves. |
| `incorrect-exp`, `64ce74d8…`, y `divide-before-multiply` en CustodyOracle | Se eliminó la duplicación y se utiliza `Math512`. El XOR de la semilla del inverso modular es intencionado; no es una exponenciación. La aritmética modular de 512 bits no debe sustituirse por multiplicación ordinaria. El helper público de custodia devuelve cero si el cociente no cabe. |
| `incorrect-equality`, `46f23d1e…`, `51f21c89…`, `e02c956f…` | Las comparaciones con cero y `type(uint64).max` identifican estados discretos de la operación. No son condiciones de llegada a un saldo exacto. Se prohíbe programar timestamps que colisionen con esos sentinelas. |
| `reentrancy-no-eth`, `adccd927…`, `ed6c6ad9…` (burn/forcedTransfer) | La actualización de congelación precede al movimiento para cumplir el orden de eventos del estándar. Todas las funciones que mueven saldos comparten la guarda. Los módulos externos son configuración privilegiada y deben verificarse; una consulta durante un hook puede observar estado transitorio y no debe usarse como oráculo independiente. |
| `uninitialized-local`, `3642cfef…`, `c58a2bd2…`, `af4ad1d0…`, `e241f74e…` | Variables escalares con valor cero por defecto o asignadas por la rama `try` antes del uso. Se hicieron explícitas las inicializaciones para facilitar la inspección. |
| `unused-return`, `02ed3851…`, `2d704106…` (FreezeManager admin helpers) | Se comprueba también el booleano devuelto por el token, además de propagar sus reversiones. |

Los identificadores corresponden al informe inicial y pueden cambiar cuando cambia el código o su ubicación. El informe final del paquete es la referencia para el estado de alertas posterior.

## Pruebas ejecutadas

En la ejecución de alcance propio conservada en `reports/core-tests.log`: **79 pruebas correctas, 0 fallos**, incluyendo dos pruebas de fuzzing con 512 casos por prueba y una campaña de permisos con tres propiedades de invariante, 256 ejecuciones y profundidad 64 (16.384 llamadas, sin reversiones del handler). También se ejecuta la suite completa en la validación final del paquete. El total global puede ser mayor por nuevas regresiones de contabilidad y módulos institucionales.

La ampliación conservada en `reports/governance-lifecycle-tests.log` añade **30 pruebas correctas, 0 fallos**: seis sobre pausas y su integración real con token/gestor, diez sobre firmas y administración por la propia multisig, seis de timelock, cuatro de gestión de roles y cuatro de registros. Se prueban expiración, replay, firma maleable, cadena/época equivocadas, consumo restringido, revocación, dependencias, reentrada, atomicidad de lotes fallidos, rotación de autoridad y conservación del historial. Esta ejecución utiliza Solidity 0.8.39 sin errores ni advertencias de compilación.

La ausencia de reversiones en vistas se prueba bajo llamadas con gas suficiente para entrar en la función y ejecutar su lógica de salida. Ningún contrato EVM puede garantizar terminar si el llamante aporta menos gas que el necesario para ejecutar cualquier instrucción.

## Límites y decisiones de confianza

- El propietario recomendado es el timelock; la multisig administra a sus propios signatarios. Los operadores de los oráculos pueden publicar valoraciones/reportes, pero solo el propietario rota claves y reanuda un oráculo pausado.
- La gobernanza puede cambiar módulos de cumplimiento y parámetros del fondo. Eso es autoridad real; revisar contratos nuevos, conservar los hashes de bytecode y monitorizar eventos sigue siendo necesario.
- Retirar el rol de administrador anterior no elimina automáticamente otros roles u operadores que se hubieran concedido explícitamente. La factoría entrega una configuración sin operadores heredados; las rotaciones posteriores requieren inventariar permisos existentes.
- Los datos KYC, valoraciones, derechos legales y activos custodiados fuera de la cadena no quedan demostrados solo por tener una firma o un hash. Este kit verifica autorización, integridad y antigüedad de evidencias.
- El motor de cumplimiento no incorpora una conclusión jurídica por país. El bit 136 exige caducidad no nula cuando el chequeo de caducidad está habilitado. El perfil de despliegue activa ambos.
- El perfil de servicio del gestor usa jurisdicción 0 y tier 255 para evitar que las políticas generales bloqueen accidentalmente el escrow; los perfiles jurídicos no pueden usar esos valores reservados para límites o bloqueos.
- Los snapshots de `FundLens` son lecturas de contratos configurados; NAV implícito y custodia declarada son datos distintos de la liquidez inmediatamente disponible.

Referencia normativa consultada: [ERC-7943 vigente](https://eips.ethereum.org/EIPS/eip-7943). Referencia de compilador: [Solidity 0.8.39](https://www.soliditylang.org/blog/2026/11/19/solidity-0.8.39-release-announcement/).
