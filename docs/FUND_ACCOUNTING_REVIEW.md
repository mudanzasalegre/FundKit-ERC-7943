# Revisión de seguridad y contabilidad: FundManager y distribuciones

Fecha: 28 de noviembre de 2026. Alcance: `FundManager`, `SettlementQueue`, `YieldAccumulator`, `SnapshotModule` y `Math512`. Esta revisión de ingeniería acompaña las pruebas y el análisis estático del paquete; no representa una auditoría externa independiente.

## Hallazgos corregidos

| ID | Gravedad de ingeniería | Problema del código original | Corrección y evidencia |
| --- | --- | --- | --- |
| AC-01 | Crítica | Cualquier tercero podía utilizar la aprobación que un titular había dado al gestor y dirigir el reembolso a una dirección elegida por ese tercero. | `redeem` y `redeemWithPermit` exigen que el solicitante sea el titular. Una firma de `permit` únicamente autoriza una aprobación. Pruebas de rechazo de uso de una aprobación ajena, permiso válido del titular y repetición de nonce. |
| AC-02 | Alta | El saldo de tesorería incluía depósitos pendientes, por lo que un reembolso podía consumir dinero que todavía pertenecía a otro solicitante. | `totalEscrowAssets`, `totalEscrowShares` y `availableLiquidity`. Todas las salidas de tesorería respetan la reserva. Prueba con NAV duplicado: un reembolso de 200 no puede utilizar los 100 pendientes de otro inversor. |
| AC-03 | Alta | Las conversiones suponían que el activo y las participaciones tenían los mismos decimales. | Decimales comprobados al inicializar y escala explícita. Pruebas y fuzz de ida y vuelta con activo de 6 decimales y participaciones de 18. |
| AC-04 | Alta | Barridos administrativos podían retirar activos de los inversores, participaciones en depósito o reservas de dividendos. | Los barridos excluyen activo subyacente, participaciones y token de recompensa. La recuperación final de sobrantes exige pausa, oferta total cero y ausencia de depósitos pendientes. |
| AC-05 | Alta | La deuda de dividendos basada en redondear balances absolutos permitía acumular diferencias de redondeo al mover participaciones. | Índice de recompensa por cuenta y fracción acumulada a escala `1e36`. Un traslado sin recompensa nueva no genera derechos nuevos. Prueba de 100 movimientos de ida y vuelta y fuzz de conservación de fondos. |
| AC-06 | Alta | Finalizar un epoch sin avanzar permitía que posteriores transferencias modificaran los saldos usados para calcular dividendos ya finalizados. | Finalizar avanza el epoch. Los cierres son consecutivos, con oferta total y recompensa fijadas. Las reclamaciones usan una única división de precisión completa. |
| AC-07 | Media | Las donaciones directas podían desaparecer de la contabilidad al notificar una recompensa o al pagar una reclamación. | Notificar reconoce primero el saldo no contabilizado. Pagar reduce la reserva contabilizada, sin sobrescribirla con el saldo observado. Pruebas para ambos órdenes. |
| AC-08 | Media | Sincronizar una pérdida de tokens y después recapitalizar podía contar la recapitalización como nuevos dividendos. | Un déficit revierte; la restitución de tokens repara la reserva antes de reconocer ingresos nuevos. |
| AC-09 | Media | Un cierre parcial de la cola podía descartar el resto pendiente; cambiar el gestor o la cola rompía las reclamaciones existentes. | Finalizar exige consumir todo el resto. El gestor de una cola y la cola elegida por un gestor no son reemplazables. El gestor financiero liquida cada petición íntegramente. |
| AC-10 | Media | El pagador de una suscripción a favor de otra persona no podía cancelarla por sí mismo. | Cancelación a través de `FundManager.cancelDeposit`; el reembolso siempre vuelve al pagador original. Se conserva durante la pausa del gestor. |
| AC-11 | Media | Pausas de operaciones y del oráculo, timestamps inválidos y salida redondeada a cero podían producir comportamientos inconsistentes. | Validación de ambas pausas, oráculo pausado, timestamp no futuro, vencimiento, antigüedad y salida positiva antes de mover fondos. |
| AC-12 | Media | Tokens que descuentan comisiones al transferir podían crear participaciones por un importe superior al recibido. | Verificación del débito y el crédito exactos. Las transferencias con descuento, rebase o comportamiento incompatible revierten atómicamente. |
| AC-13 | Media | Configurar comisiones después de solicitar una operación podía cambiar sus condiciones. | `requestFeeBps` fija la comisión al crear la petición. Las condiciones de precio y límite siguen sometidas al NAV de ejecución y al mínimo firmado mediante la llamada del usuario. |
| AC-14 | Media | Cambiar la tesorería interna podía dejar fondos inaccesibles en el gestor anterior. | Cambio simple permitido sólo sin fondos internos ni depósitos pendientes; migración explícita, pausada y atómica con referencia documental. |
| AC-15 | Media | Un pago periódico de comisiones podía dejar disponible un NAV anterior a esa salida de caja. | Pago sólo por el módulo autorizado, pausado y sin escrow. El epoch usado queda invalidado hasta publicar un NAV posterior. |
| AC-16 | Media | Los inicializadores para clones no inicializaban necesariamente el guard de reentrancia. | El inicializador configura el guard de almacenamiento explícitamente. La factoría comprueba en sus pruebas el flujo completo con clones. |

## Convenciones contables explícitas

El NAV expresa el precio de **una participación completa en unidades completas del activo**, multiplicado por `1e18`. Los importes de transferencias ERC-20 son unidades mínimas. Con `assetDecimals = 6` y `shareDecimals = 18`, la escala de conversión es `1e30`:

```text
sharesOut = floor(netAssetUnits * 1e30 / nav1e18)
assetUnitsOut = floor(shareUnits * nav1e18 / 1e30)
```

Se admiten metadatos de decimales entre 0 y 18; no hay conversión implícita para tokens con más decimales. Los redondeos de suscripción y reembolso son hacia abajo. Una operación positiva que resulte en salida cero revierte. Las pruebas de vuelta completa comprueban que el redondeo no crea activos.

`YieldAccumulator` reconoce las recompensas en el momento de su notificación o sincronización. El índice y las fracciones por cuenta conservan derechos adquiridos cuando cambian los balances. Las recompensas recibidas con oferta cero se asignan a la primera emisión posterior. Esto es una política económica explícita: para evitar esa asignación, no se deben aportar dividendos antes de la emisión inicial. El residuo no asignado del índice global se conserva como numerador escalado para distribuciones posteriores, incluso con una oferta superior a `1e36`. Se conserva separado de las fracciones ya adquiridas por cada cuenta para evitar doble reparto. Un cambio de oferta puede atribuir ese polvo todavía no asignado a los titulares posteriores.

`SnapshotModule` distribuye conforme al balance **al cierre del epoch**. Un inversor que compra antes del cierre participa conforme a ese balance final, sin prorrateo temporal. Al calcular cada derecho se usa `floor(balanceAtClose * epochRewards / supplyAtClose)`. La suma no supera el importe distribuido; el polvo por división permanece en el módulo. `claimMax` y `pendingRange` limitan cada recorrido a 512 epochs. `pending` se mantiene como consulta completa, potencialmente costosa para historiales extensos.

Las comisiones de suscripción y reembolso son importes del activo de liquidación. Si el destinatario es la tesorería, la comisión permanece dentro del fondo de forma explícita. Las peticiones fijan los puntos básicos al crearse; el destinatario administrativo de las comisiones sigue siendo una configuración de gobierno.

## Reentrancia y llamadas a tokens

Todas las operaciones que transfieren tokens, pagan recompensas, procesan solicitudes o cambian el token de recompensas usan un guard compartido por contrato. Los hooks del token de participaciones también lo usan. Las reclamaciones consumen el derecho y reducen la reserva contabilizada antes de transferir. Los tests usan un token con callback que intenta volver a entrar durante suscripciones, notificaciones y reclamaciones, y comprueban que la entrada anidada falla sin alterar el pago correcto.

El débito y el crédito se comprueban usando balances anteriores y posteriores. Esta comparación es intencionada: el balance anterior no se usa como una disponibilidad de fondos sin reservas ni como una autorización. Se usa para rechazar una transferencia que no haya movido exactamente el importe acordado. El guard impide que otra entrada del gestor o del módulo cambie su contabilidad dentro de ese intervalo.

## Lectura de los avisos de Slither

La tabla recoge también patrones revisados durante iteraciones anteriores y comprobaciones manuales.
Los detectores citados sobre `Math512` no aparecen en el informe final de 158 alertas; no se cuentan
como alertas finales clasificadas. El listado exacto por identificador, incluyendo los 39 avisos del
alcance contable final, se conserva en `reports/slither-triage.json`.

| Detector | Clasificación en este alcance | Justificación |
| --- | --- | --- |
| `incorrect-exp` en `Math512` | Falso positivo comprobado | `(3*d) ^ 2` es la semilla binaria de cuatro bits de la inversa modular de Newton-Raphson. El XOR es intencional. No es una potencia. |
| `divide-before-multiply` en `Math512` | Falso positivo comprobado | El algoritmo resta el resto y factoriza potencias de dos para dividir exactamente un producto de 512 bits antes de aplicar la inversa modular. No es una secuencia de cálculo financiero con truncado intermedio. Hay fuzz del cociente mediante una multiplicación independiente de cuatro productos de 128 bits y comparación de ambas desigualdades de redondeo. |
| `reentrancy-balance` en comprobaciones ERC-20 | Patrón defensivo revisado | Se compara el movimiento exacto antes/después dentro del guard. Hay pruebas de tokens con descuento y callbacks. |
| `uninitialized-state` sobre `_balanceCkpts` | Falso positivo comprobado | El mapping de arrays comienza vacío conforme a Solidity; `_writeBalanceCheckpoint` modifica su referencia de almacenamiento mediante `push` y actualización del último elemento. Las pruebas verifican los balances finales de varios epochs. |
| `incorrect-equality` para cero de recompensas | Falso positivo comprobado | Las condiciones comprueban que no hay derecho o recompensa nueva que procesar. No imponen igualdad de un saldo externo con un objetivo que un tercero pueda bloquear mediante donaciones. |
| `reentrancy-no-eth` sobre saldo de recompensa tras pago | Corregido | La reserva se reduce antes de la transferencia. El cambio de token de recompensa también usa el guard. La entrada de recompensas requiere la interacción previa para verificar recepción; los efectos posteriores permanecen dentro del guard. |

## Límites que permanecen

- El NAV y las certificaciones de custodia proceden de actores autorizados. Las firmas y los controles de frescura no prueban el valor real ni garantizan liquidez bancaria.
- Los tokens de liquidación y recompensa deben tener balances y transferencias estándar. Un token malicioso que falsifique todos sus getters queda fuera de la confianza admisible; tampoco se admiten tokens con rebase o cargos de transferencia.
- Las distribuciones de dividendos y la cola de reembolsos no se combinan en este paquete. El escrow posee temporalmente participaciones y requeriría una contabilidad adicional de beneficiarios. El código rechaza esa combinación en lugar de asignarles dividendos incorrectamente.
- Las devoluciones de participaciones de reembolsos cancelados obedecen las restricciones y pausas del token. Una cuenta cuya identidad haya dejado de ser válida necesita que el gobierno resuelva su estado para recibir las participaciones. Las devoluciones de activos de suscripciones canceladas no requieren NAV ni una reactivación del gestor.
- Las comisiones periódicas pertenecen a un módulo separado, con una convención explícita por serie y límites frente a cambios de oferta. No se afirma que exista igualación individual de comisiones de rendimiento para un fondo abierto.
- Esta versión cambia almacenamiento y ciertas condiciones de operación. Se despliega como contratos nuevos; no debe instalarse sobre almacenamiento de una versión anterior mediante una actualización de proxy improvisada.

## Evidencia reproducible

Las regresiones principales están en `test/security/FundAccountingSecurity.t.sol`, `FundYieldSecurity.t.sol` y `FundMath512.t.sol`. Las integraciones originales de suscripción, cola y dividendos se han actualizado para comprobar la conducta corregida. El handler de `FundAccounting.t.sol` mantiene contadores de operaciones realmente ejecutadas; una prueba determinista recorre suscripción, reembolso, solicitudes, liquidación y cancelación para evitar una campaña de invariantes que sólo ejercite reverts.

La compilación, las cifras totales y los resultados de la ejecución final se registran en los informes de validación generales del paquete. Los avisos estáticos y los resultados de pruebas deben interpretarse con este alcance; no equivalen a una garantía de ausencia de vulnerabilidades.
