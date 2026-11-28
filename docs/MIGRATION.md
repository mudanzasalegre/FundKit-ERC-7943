# Integración y migración desde el kit original

Esta entrega está pensada para **nuevos despliegues**. Se han añadido variables, alterado permisos
y corregido semánticas contables. No ofrece un upgrade UUPS ni una garantía de compatibilidad
de slots de almacenamiento con contratos anteriores.

## Cambios que debe conocer una integración

| Antes | Esta versión |
| --- | --- |
| Suposición de decimales iguales | Conversión explícita de 0–18 decimales; cantidades mínimas en bigint |
| Nonce simple de identidad | Leer `nonce(account,providerId)`; tratarlo como valor opaco |
| Nonce de oráculo elegido libremente | Leer `signingNonce(localNonce)`; el nonce local tiene 192 bits |
| Una aprobación permitía que otro iniciara un reembolso | El titular solicita el reembolso y firma desde su propia cuenta |
| Emisión por rol alternativo con gestor configurado | Solo el gestor explícito puede emitir/quemar |
| Posibilidad de sustituir un gestor activo | Vinculación del gestor financiero protegida; desplegar un nuevo sistema para una migración |
| Módulo de rentas conectado con balances existentes | Debe conectarse antes de la primera emisión |
| Repartos y cola sin separación de derechos | Combinación bloqueada hasta implementar derechos individuales de escrow |
| Finalizar snapshot sin cambiar período | Finalizar avanza automáticamente al siguiente período |
| Comisiones de solicitudes leídas al procesar | Se fijan al crear cada solicitud |
| Cambiar tesorería a pesar de reservas existentes | Sin escrow; migración interna explícita, atómica y pausada |
| Barrer dinero reservado | Prohibido; cierre residual solo sin participaciones ni reclamaciones |
| Banderas locales de EmergencyPause | Vínculo único al núcleo, rol de guardián explícito y pausas reales; gobierno reanuda en el núcleo |

## EmergencyPause opcional

La factoría utiliza `MultisigGuardian` y las funciones de pausa del propio token. El adaptador
`EmergencyPause` solo se necesita cuando se quiere delegar capacidad de **detención** a operadores
adicionales. El script de componentes opcionales genera el plan de enlace y concesión de rol.

El helper no recibe `DEFAULT_ADMIN_ROLE`. El gobierno mantiene la reapertura y los cambios de
configuración. Sus getters leen el estado real del token para que una reanudación directa no deje
un estado local obsoleto. Los módulos de aprobación de este helper no sustituyen a la multisig
de producción ni se usan por defecto para incautaciones.

## Si ya existe un despliegue con usuarios

El kit no intenta mover sus activos automáticamente. Una migración necesita inventario de
balances, congelaciones, solicitudes, dividendos pendientes, identidades y delegaciones, junto
con un procedimiento de financiación y conciliación del sistema nuevo. No se puede importar
únicamente `balanceOf` y dar por trasladadas todas las obligaciones.

Los manifiestos y hashes de la entrega permiten identificar la versión que se va a desplegar.
Regenerar las ABI y volver a ejecutar la simulación local es parte del procedimiento; los scripts
rechazan artefactos cuyo código fuente ya no coincide con el compilado.
