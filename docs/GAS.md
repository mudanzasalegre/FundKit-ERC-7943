# Gas y tamaño de FundKit 2.1.0-rc.1

## Criterio de optimización

La versión usa Solidity 0.8.39, `viaIR`, objetivo Cancun y 200 iteraciones del optimizador.
El ajuste prioriza un tamaño desplegable y un coste razonable para una arquitectura modular.
No representa un mínimo global demostrado: el mejor ajuste depende de la frecuencia de uso
de cada función y del precio de ejecución y almacenamiento de la red seleccionada.

Las comprobaciones de saldo exacto, reservas, firmas y cumplimiento conservan su coste. No se
han eliminado para reducir una cifra de gas a costa de debilitar la contabilidad. Los totales de
escrow evitan recorrer solicitudes abiertas; los índices de dividendos actualizan las cuentas
afectadas sin recorrer todos los inversores. Las consultas por páginas limitan el trabajo de cada
llamada. Las operaciones por lotes siguen teniendo un coste proporcional al número de elementos.

## Comparación del mismo código con dos ajustes

Se compiló el mismo código propio con el mismo compilador y objetivo EVM, variando únicamente
las iteraciones del optimizador. Las cifras corresponden al **código que queda desplegado**:

| Contrato | 20.000 iteraciones | 200 iteraciones, entrega | Reducción de tamaño |
| --- | ---: | ---: | ---: |
| `CompliantFundShare` | 22.603 bytes | 17.744 bytes | 21,50 % |
| `FundManager` | 20.054 bytes | 16.720 bytes | 16,63 % |
| `FundFactory` | 11.428 bytes | 9.772 bytes | 14,49 % |
| `YieldAccumulator` | 11.291 bytes | 9.102 bytes | 19,39 % |
| `SnapshotModule` | 12.794 bytes | 10.367 bytes | 18,97 % |

Son reducciones de tamaño, **no porcentajes de ahorro del gas de todas las operaciones**.
Cambiar el optimizador puede reducir el coste de despliegue y aumentar el de algunas llamadas.
El informe de funciones se conserva en `reports/gas-report.log`; su alcance son las 64 pruebas
de integración que aparecen en ese archivo, no todas las 264 pruebas de la campaña final.

El artefacto propio de mayor tamaño ocupa 17.744 bytes, con 6.832 bytes de margen frente al
límite de 24.576 bytes. Los 27 artefactos propios con bytecode, incluidas bibliotecas, respetan
ese límite. No se ha aumentado `code_size_limit`. El tamaño del bytecode de creación también
se comprueba por separado; los argumentos del constructor se añaden en la transacción y los
despliegues reales del smoke se ejecutaron con los límites ordinarios de Anvil/Cancun.

## Gas de despliegues ejecutados

Medición final en Anvil, cadena 31337, con un activo de prueba de seis decimales:

| Operación | Gas utilizado | Interpretación |
| --- | ---: | --- |
| Implementaciones compartidas y factoría | 24.849.459 | Suma de varias transacciones; no es una única transacción |
| Primer fondo, catorce clones y configuración | 3.672.233 | Una llamada `createFund` |
| Segundo fondo sobre la misma factoría | 3.655.229 | Una llamada `createFund` |
| Siete componentes opcionales | 7.721.026 | Suma de despliegues independientes; el gobierno de conexión se ejecuta aparte |

Los clones EIP-1167 tienen 45 bytes de código desplegado y reutilizan la lógica de las
implementaciones bloqueadas, conservando almacenamiento independiente. La pequeña diferencia
entre ambos fondos refleja, entre otras cosas, el estado previo del registro; no se generaliza
como una tarifa fija para cualquier configuración.

Estas cifras no expresan euros, dólares ni ETH. El coste monetario depende del precio de gas y
de la red. Los datos, nombres, guardianes y parámetros elegidos pueden cambiar el consumo.

## Evidencias y reproducción

- `reports/contract-sizes.json`: tamaños por contrato y márgenes.
- `reports/gas-optimization.json`: comparación y mediciones estructuradas.
- `reports/build-final.log`: compilación y tabla de tamaños de la entrega.
- `reports/optimizer-20000.log`: compilación aislada de la comparación.
- `reports/optimizer-20000-snapshot.log`: recompilación de snapshots tras fijar el formato final; todos los hashes de fuente de la comparación se contrastaron con la entrega.
- `reports/local-smoke/results.json`: gas de las transacciones finales y comprobaciones.
- `reports/local-smoke/deployment.json`: recibos, direcciones y hashes de código locales.

```bash
forge build --sizes
forge test --match-path 'test/integration/*.t.sol' --gas-report
npm run smoke
```

Para comparar otro ajuste, usa un directorio de salida y caché independientes. No sustituyas
los artefactos del SDK sin regenerar las ABI y verificar su correspondencia con el código.
