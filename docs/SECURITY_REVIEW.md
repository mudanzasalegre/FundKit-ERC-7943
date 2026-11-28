# Revisión de seguridad de FundKit 2.1.0-rc.1

**Fecha:** 28 de noviembre de 2026. **Naturaleza:** revisión interna de ingeniería, revisión cruzada,
pruebas ejecutadas y análisis estático. No es una auditoría externa independiente ni una prueba formal
de ausencia de vulnerabilidades. El resultado se refiere a los archivos identificados por el manifiesto
de esta entrega; los contratos desplegados con otra configuración requieren su propia validación.

## 1. Alcance y base comprobable

Se trabajó sobre el archivo original `01-ERC7943-FundKit.zip`, cuyo SHA-256 es
`abfa5bf148a1853d4e19f6e4323c08a88bf6f48c79c92a1cb5fbc4d340d17045`.
No se supuso que las ampliaciones descritas anteriormente estuvieran materializadas en ese ZIP.

Se revisaron token y módulos de autorización, cumplimiento, identidad, oráculos, custodia, cola,
repartos, registros, gobernanza y factoría; también los componentes institucionales añadidos,
el SDK, el servidor HTTP y los scripts. La revisión incluye controles de emisión/reembolso,
integridad del escrow, firmas, generación de nonce, redondeo, estados de pausa, reentrancia,
inicialización de clones, traspaso de propiedad y preparación de transacciones.

Fuera del alcance técnico verificable están la realidad de los activos externos, el cálculo económico
del NAV, las cuentas bancarias, el proveedor KYC, la custodia operativa de claves, la adecuación legal
de un producto o un país y una infraestructura de producción que todavía no se ha seleccionado.

## 2. Resultado de la implementación

El código propio usa Solidity 0.8.39, versión estable publicada el 19 de noviembre de 2026.
La versión está fijada y se comprobó el hash oficial de su ejecutable. Se compila con objetivo
Cancun y `viaIR`; no se utiliza el objetivo experimental Amsterdam ni se amplía el límite de
tamaño para ocultar un contrato que no se pueda desplegar.

Los resultados definitivos y sus cantidades están en `reports/verification.json`. La sección de
resultados de este informe se genera a partir de esos registros y no suma pruebas repetidas de
iteraciones intermedias. Los archivos de salida permiten contrastar el resultado local.

<!-- VERIFIED_RESULTS_START -->
| Comprobación ejecutada | Resultado |
| --- | --- |
| Compilación nativa Solidity 0.8.39 | 0 errores y 0 advertencias del compilador |
| Suite Solidity, perfil CI | 264 pruebas/campañas correctas, 0 fallos y 0 omitidas; 27 suites |
| Fuzz | 9 funciones × 2.048 casos = 18.432 casos |
| Invariantes de estado | 2 campañas agrupadas, 512 ejecuciones × profundidad 128 cada una: 131.072 llamadas; 7 propiedades |
| SDK, API y validación del despliegue | 27 pruebas correctas, 0 fallos; tipos TypeScript comprobados |
| Integración real local | 25 comprobaciones en Anvil, 2 fondos y 7 componentes opcionales |
| Cobertura de contratos propios | Líneas: 2.974/3.396 (87,57 %); funciones: 503/570 (88,25 %); ramas: 428/857 (49,94 %) |
| Dependencias npm | 0 vulnerabilidades conocidas notificadas por npm audit, tanto producción como conjunto completo |
| Tamaño máximo de código desplegado | 17.744 bytes (`CompliantFundShare`), por debajo del límite de 24.576 bytes |
| Análisis Slither 0.11.6 | 158 avisos revisados individualmente, con 44 archivos Solidity propios identificados por hash |

Los 158 avisos automáticos se distribuyen en 21 High, 15 Medium, 73 Low, 48 Informational y
1 Optimization. La revisión clasifica 51 como falsos positivos, 85 como comportamiento intencional
y 22 como limitaciones documentadas. No se confirmó una vulnerabilidad crítica o alta pendiente
en esta revisión; el resultado del analizador **no** es «cero alertas» ni una garantía de seguridad.
Las limitaciones incluyen lecturas transitorias durante callbacks privilegiados, costes de lotes y
consultas extensas y dependencia de módulos, administradores y tokens configurados.

Las campañas de invariantes se cuentan una vez por campaña, aunque cada una agrupe varias
propiedades. Las llamadas que revierten forman parte de esas cifras y están desglosadas en
`reports/foundry-summary.json`. No se suman de nuevo las ejecuciones de cobertura, gas o suites
parciales. La cobertura usa `viaIR` con optimización mínima y sus mapas de fuente pueden ser
imperfectos; el 49,94 % de ramas impide presentar la campaña como cobertura exhaustiva.

La creación de un fondo de catorce clones consumió 3.672.233 unidades de gas en la primera
ejecución local y 3.655.229 en la segunda. El despliegue de las implementaciones compartidas y
la factoría sumó 24.849.459 unidades repartidas entre varias transacciones. Las mediciones y la
comparación de tamaños con 20.000 iteraciones del optimizador se detallan en `docs/GAS.md`.
<!-- VERIFIED_RESULTS_END -->

## 3. Hallazgos materiales corregidos

La gravedad indicada es una valoración de ingeniería del comportamiento anterior, no una declaración
de que se haya producido un ataque ni una calificación emitida por un auditor externo.

| Hallazgo | Gravedad anterior | Corrección y comprobación |
| --- | --- | --- |
| Un tercero podía reutilizar el allowance dado al gestor para dirigir un reembolso a su propia dirección. | Crítica | Reembolso y variante permit exigen al titular como solicitante. Regresiones de allowance ajeno, firma válida y replay. |
| Los depósitos aún pendientes podían contarse como liquidez del fondo. | Alta | Reservas agregadas, liquidez libre y chequeos en todas las salidas. Prueba de subida de NAV con fondos pendientes de otro inversor. |
| Las conversiones suponían decimales iguales. | Alta | Escala explícita y multiplicación/división completas. Pruebas de 6/18 decimales y propiedad de no creación de dinero al hacer ida y vuelta. |
| Emisiones alternativas, cambios de gestor o entradas de participaciones sin solicitud podían saltarse la contabilidad. | Alta | Gestor operativo exclusivo y vinculación protegida, protección de su escrow y rechazo de beneficiarios internos no válidos. |
| Los redondeos de deuda absoluta podían fabricar derechos de recompensa al mover participaciones. | Alta | Índices por cuenta, fracciones individuales y resto global separado. Fuzz de conservación y ciclos de transferencias sin ingresos nuevos. |
| Un período de snapshot finalizado podía modificarse con transferencias posteriores. | Alta | Cierre que avanza el período; oferta y recompensa final fijadas. Distribución con una sola división. |
| Barridos o cambios de tesorería podían desproteger reservas. | Alta | Prohibición de barrer subyacente/participaciones/recompensas; migración atómica y recuperación de sobrantes solo con oferta y escrow nulos. |
| Hooks o tokens externos podían reentrar durante una operación sensible. | Alta | Guardas comunes, efectos antes de pagos, reversiones atómicas y pruebas con callbacks maliciosos. |
| Un administrador anterior, un consumidor de aprobaciones no autorizado o un rol abierto podían mantener u obtener autoridad indebida. | Alta | Revocación del administrador al rotar propietario; consumidores explícitos; apertura únicamente del ejecutor de operaciones ya maduras. |
| Revocaciones y rotaciones podían dejar válidas firmas antiguas todavía no utilizadas. | Alta | Generaciones en nonce de cuenta/proveedor y de firmante; pruebas de rotación de ida y vuelta. |
| Datos futuros, caducados, pausados o respuestas ABI malformadas podían interpretarse como admisibles. | Media/alta | Timestamps, caducidad y respuestas canónicas; fallos restrictivos y presupuestos de gas. |
| El auxiliar de emergencia podía cambiar su propio estado sin detener las operaciones reales. | Alta | Vínculo único al núcleo y rol de guardián explícito; propagación de pausas, getters del estado real y reapertura reservada al gobierno. Pruebas Solidity e integración Anvil. |
| Las condiciones de una solicitud podían cambiar antes de su liquidación; el pagador distinto del beneficiario carecía de cancelación propia. | Media | Comisión fijada al solicitar; cancelación del pagador y devolución a su dirección original. |
| Una comisión periódica podía usar una oferta o una fecha ajenas al período que se cobraba. | Media/alta | Intervalos de oferta constante; nonce y fecha de emisión; nueva valoración después de flujos; renuncia explícita a cobros del período anterior. |
| Un reparto podía usar un NAV fechado antes de su fecha efectiva. | Media | Se exige una nueva época y una fecha de valoración igual o posterior a la fecha efectiva. |
| El SDK podía aceptar calldata modificada para un contrato conocido, incluyendo un spender distinto en approve. | Alta | Comprobación de destino, selector, argumentos y codificación canónica; aprobaciones al gestor; titular de reembolso ligado al firmante. |
| El servidor podía agotar capacidad de forma persistente o soltar su contador mientras una operación vencida seguía ejecutándose. | Media | Limpieza de límites al alcanzar capacidad, conservación de slots hasta terminar el trabajo pendiente y límites de tiempo/cuerpo. Regresiones HTTP. |

Los informes `CORE_SECURITY_REVIEW.md` y `FUND_ACCOUNTING_REVIEW.md` desarrollan los casos,
los contratos y las pruebas concretas. Las incidencias encontradas durante esta revisión se corrigieron
antes de generar la evidencia final; no se presentan los avisos automáticos como si todos fueran fallos.

## 4. Modelo económico comprobado

### Dinero y participaciones

El NAV tiene escala `1e18` por participación entera. Los decimales del activo y del token se leen
al inicializar y se limitan a 0–18. Las conversiones usan `Math512` y redondean hacia abajo.
Los mínimos elegidos por el inversor protegen contra condiciones distintas de las aceptadas;
un resultado monetario o de participaciones igual a cero se rechaza para una operación no nula.

Las suscripciones pendientes pertenecen a su pagador hasta que se procesan. Los reembolsos en
cola conservan participaciones bajo el gestor, asociadas a solicitudes. El dinero disponible excluye
las reservas y la suma de balances se comprueba frente a sus obligaciones. No se admite convertir
un fill parcial en un cierre que borre el remanente.

La prueba de integridad de tokens compara balances anteriores y posteriores del origen y el
destino. Esto detecta numerosos ERC-20 incompatibles, pero no convierte en confiable un contrato
arbitrariamente malicioso que mienta de forma coordinada en sus getters. La moneda se selecciona
como parte de la configuración confiable del fondo.

### Repartos

El acumulador conserva por separado derechos enteros, fracciones por cuenta y precisión global
todavía no asignada. No arrastra dinero ya adjudicado como si fuera una recompensa nueva.
Las donaciones directas no desaparecen al notificar otro ingreso ni al pagar una reclamación.
Un déficit exige reparación antes de reconocer ingresos adicionales.

En snapshots, los derechos se fijan al cerrar el período. Cada división por cuenta puede dejar
polvo inferior a una unidad mínima; esa reserva no se retira arbitrariamente. El módulo se instala
antes de emitir participaciones. El kit bloquea su combinación con reembolsos en cola mientras
no exista una contabilidad individual de derechos sobre participaciones depositadas.

### Comisiones y operaciones corporativas

Las comisiones periódicas tienen un ámbito limitado y explícito: serie cerrada, oferta constante,
AUM al cierre y convención de días reales/365, con períodos máximos de 366 días. La marca de
máximo se calcula neta de las comisiones reconocidas y no se reduce automáticamente por pérdidas.
No hay igualación por inversor para un fondo abierto, ni ajuste automático por distribuciones de
capital. Un cambio de oferta obliga a reiniciar con evidencia y renuncia al cobro aún no liquidado.

Pagar una comisión de tesorería invalida la valoración utilizada para nuevas operaciones hasta
que llegue una época posterior. La corrección del NAV posterior sigue siendo responsabilidad de
su firmante. En los repartos corporativos se exige caja aportada, nueva valoración y ejecución
única. La fecha efectiva no es una fecha histórica de adquisición de derechos. Un aviso de
vencimiento no liquida por sí solo todas las posiciones de un fondo.

## 5. Gobernanza, despliegue y operación

La factoría inicializa catorce clones en una operación atómica, entrega la propiedad al timelock y
retira sus roles temporales. Las implementaciones de referencia están bloqueadas; las direcciones
de implementación no cambian. El fondo nace pausado y con inversores no habilitados hasta recibir
identidades válidas. El despliegue genera un manifiesto de red, direcciones, transacciones, gas y
hashes de código. El SDK comprueba la red antes de operar y genera ABI a partir de artefactos cuyo
código fuente coincide con los archivos actuales.

Los guardianes pueden detener operaciones mediante las funciones del núcleo. El adaptador opcional
`EmergencyPause` exige vinculación al núcleo y un rol de guardián concedido expresamente; no sustituye
la multisig. Su estado consultado procede del núcleo real. Solo el gobierno autorizado reabre.
El timelock puede seguir modificando módulos y parámetros: esa autoridad es
deliberada y no equivale a descentralización sin administradores. Los roles concedidos expresamente
a otros operadores deben inventariarse al hacer una rotación; retirar el administrador anterior no
borra automáticamente todas las delegaciones independientes existentes.

La custodia externa puede recibir fondos mediante `CustodyVault` bajo gobierno, pausa y ausencia
de escrow. Una salida registrada no prueba que el custodio pueda devolverla. La liquidez disponible,
la valoración del fondo y el importe declarado por el custodio son magnitudes distintas.

## 6. SDK, API y servicio

El SDK evita `number` para dinero, usa `bigint`, exige límites de anchura y rechaza cantidades
negativas o mal formadas. Las firmas incluyen su dominio y nonce correcto; las lecturas agregadas
usan un mismo bloque y se comprueba su hash al terminar para detectar una reorganización.

La API no contiene claves de inversión ni firma transacciones. Solo ofrece consultas y payloads
sin firmar de operaciones enumeradas. Se vincula a loopback por defecto; abrir una interfaz de
red requiere un token de acceso. Aplica orígenes explícitos, límites de tasa, concurrencia, cuerpo
y tiempo. No confía en cabeceras de IP aportadas por el cliente y no expone el RPC en errores.

En producción siguen siendo necesarias decisiones de servicio reales: TLS, autenticación por
usuario si corresponde, custodia del token administrativo, redundancia de RPC, indexación,
monitorización y gestión de incidentes. No se simulan esas integraciones como si ya existieran.

## 7. Análisis estático y límites de la verificación

Slither se ejecuta con los detectores de todas las gravedades sobre una copia de los contratos
propios verificada por hash y con la misma configuración del compilador; se
excluyen dependencias y pruebas del listado de hallazgos de producción. El informe completo y
su clasificación están en `reports/slither.json` y `reports/slither-triage.json`. El aislamiento evita
una incompatibilidad de crytic-compile con los archivos virtuales de ayuda de Foundry 1.10; no
cambia los contratos analizados ni elimina contratos de producción del alcance.

Hay patrones que requieren interpretación: un ejecutor multisig debe poder llamar a un destino
aprobado; una comparación de saldo antes/después es deliberada. En la revisión manual de `Math512`
también se comprobó que el XOR de Newton en `mulDiv` no es una confusión con exponenciación;
el informe final no contiene alertas sobre esa biblioteca. Se conserva una explicación por cada alerta final. El control de CI
rechaza alertas sin revisar o cambios en el código de producción posteriores a esa revisión.
Ese control no convierte una explicación en demostración matemática de seguridad.

La cobertura procede de mapas de fuente de compilación con `viaIR` y optimización mínima.
Foundry advierte que esos mapas pueden ser imperfectos. El porcentaje mide ejecución de código
en esta campaña, no probabilidad de ausencia de fallos. Los invariantes cubren propiedades
concretas y los actores del modelo; no abarcan todos los estados posibles de la EVM.

Quedan decisiones de producto: ventanas y plazos de liquidez, procedimientos ante pérdida de
claves, recuperación de reclamaciones de cuentas que pierdan su elegibilidad, integración KYC,
contabilidad oficial del NAV, reglas jurídicas y obligaciones del custodio. El paquete documenta
estas dependencias sin presentarlas como implementaciones bancarias o legales automáticas.

## 8. Referencias primarias

- [Anuncio oficial de Solidity 0.8.39](https://www.soliditylang.org/blog/2026/11/19/solidity-0.8.39-release-announcement/).
- [Consideraciones de seguridad de Solidity](https://docs.soliditylang.org/en/v0.8.39/security-considerations.html).
- [ERC-7943: Universal Real World Asset Interface](https://eips.ethereum.org/EIPS/eip-7943).
- [EIP-2612: permit](https://eips.ethereum.org/EIPS/eip-2612).
- [EIP-712: datos estructurados firmados](https://eips.ethereum.org/EIPS/eip-712).
- [EIP-1167: clones mínimos](https://eips.ethereum.org/EIPS/eip-1167).
- [Slither, repositorio oficial de Trail of Bits](https://github.com/crytic/slither).
- [Foundry, repositorio oficial](https://github.com/foundry-rs/foundry).
