# Arquitectura de FundKit

## Operación del fondo

```mermaid
flowchart TB
    W["Cartera del inversor"] --> S["SDK y transacciones"]
    S --> M["FundManager"]
    S --> T["Participaciones ERC-7943"]
    M --> Q["Cola y depósitos pendientes"]
    M --> C["Tesorería o CustodyVault"]
    M --> O["NAV y custodia firmados"]
    M --> T
    T --> P["Reglas e identidad"]
    T --> Y["Dividendos o cierres de período"]
    A["API de consultas"] --> L["Lecturas de un bloque"]
    L --> M
    L --> T
```

La API no firma ni envía órdenes con una clave del servicio. La firma de la cartera identifica quién
actúa. El activo de liquidación, el contrato de participaciones y la cadena se obtienen del manifiesto
del fondo; no se aceptan destinos arbitrarios suministrados en una petición HTTP.

### Contabilidad

`NAV` expresa el precio de una participación entera con escala `1e18`. Si `dS` son los decimales de
las participaciones y `dA` los de la moneda, la conversión usa `scale = 10^(18 + dS - dA)`:

- `participaciones = floor(activosNetos × scale / NAV)`.
- `activosBrutos = floor(participaciones × NAV / scale)`.
- `liquidezDisponible = saldoTesorería − depósitosPendientes` cuando el gestor custodia ambos saldos.

Con una moneda de 6 decimales, participaciones de 18 y NAV de 2 unidades, una aportación de
`100 × 10^6` unidades mínimas recibe `50 × 10^18` participaciones mínimas, antes de comisiones.

Una solicitud pendiente todavía no aporta capital al fondo: el pagador conserva su derecho a la
devolución. Procesar una suscripción libera su reserva y emite participaciones de manera atómica.
Procesar un reembolso quema las participaciones reservadas y entrega dinero disponible. El gestor
liquida solicitudes completas; la cola genérica tiene estados parciales, pero no se usan para prometer
liquidaciones parciales en `FundManager`.

## Creación y control

```mermaid
flowchart TB
    F["Factoría con implementaciones fijadas"] --> B["Crear e inicializar 14 clones"]
    B --> R["Registro de fondos"]
    B --> H["Entregar propiedad y retirar permisos iniciales"]
    G["Multisig de guardianes"] --> TL["Timelock"]
    H --> TL
    TL --> M["Gestor, token y módulos"]
    G --> PA["Pausa de emergencia"]
    G --> FT["Aprobación de transferencia forzosa"]
    PA --> M
    FT --> M
```

Las implementaciones no se actualizan mediante proxy. Cada clon tiene su propia contabilidad y
configuración. La factoría solo crea fondos para su creador autorizado; una vez creado el fondo,
el creador no obtiene un permiso implícito sobre sus activos. El timelock conserva facultades
administrativas explícitas y el multisig puede proponer operaciones.

`FundRegistry` proporciona descubrimiento y estados consecutivos: Configuring → Active → WindDown
→ Closed. Comprueba condiciones mínimas al cambiar de estado. La restricción de suscripciones,
la pausa y la liquidación se ejecutan en el gestor; la etiqueta del registro no sustituye esos controles.

## Componentes opcionales

| Módulo | Función | Condición operativa |
| --- | --- | --- |
| `YieldAccumulator` | Recompensa continua a los titulares al ingreso | Se conecta antes de emitir; modo inmediato |
| `SnapshotModule` | Recompensa según saldos al cerrar cada período | Cierres explícitos y consecutivos; modo inmediato |
| `FeeManager` | Comisiones de intervalos de serie cerrada | Oferta constante, gestor pausado, NAV posterior a cambios |
| `CustodyVault` | Tesorería y salida documentada al custodio | Gobierno, pausa y ausencia de reclamaciones pendientes |
| `CorporateActions` | Repartos financiados y avisos | Nueva valoración y pago exacto; no permite repetición |
| `JurisdictionProfiles` | Configuraciones versionadas de reglas | Memorando externo, autoridad explícita y pausa |
| `FundLens` | Lecturas agregadas | Consulta; no declara por sí solo solvencia |

Los oráculos firman datos externos y los registros guardan hashes. Ninguno puede verificar por sí
solo que un inmueble, un bono, una cuenta bancaria o el documento legal correspondiente existan
y sean recuperables. Esa relación pertenece al diseño del producto financiero y a sus integraciones.
