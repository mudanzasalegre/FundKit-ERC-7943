# API de FundKit

Servidor HTTP de lectura y preparación de transacciones sin firmar. No recibe claves privadas, no firma, no envía transacciones, no expone administración y no reenvía llamadas RPC arbitrarias. Los fondos y la URL RPC se configuran al iniciar el proceso.

## Inicio

```bash
npm ci
export FUNDKIT_MANIFEST=deployments/fundkit.json
export FUNDKIT_RPC_URL=http://127.0.0.1:8545
npm run api
```

Por defecto escucha en `127.0.0.1:8787`. Para escuchar fuera de loopback exige `FUNDKIT_API_TOKEN` de al menos 32 caracteres; úsalo mediante `Authorization: Bearer ...`. Si se expone públicamente, termina TLS en un proxy y conserva las restricciones de acceso. `FUNDKIT_CORS_ORIGINS` acepta orígenes exactos separados por comas; no admite `*`. CORS no reemplaza la autenticación.

No confía en `X-Forwarded-For`: detrás de un proxy, el límite por IP se aplica al proxy. Para distribuir límites por cliente, configura el control en el proxy; no basta con añadir una cabecera desde el navegador.

## Rutas

| Ruta | Resultado |
| --- | --- |
| `GET /healthz` | Proceso activo; público, sin direcciones o configuración |
| `GET /readyz` | RPC accesible y cadena correcta |
| `GET /v1/funds` | Fondos configurados |
| `GET /v1/funds/{id}` | Suministro, NAV, custodia, liquidez, reservas y pausas |
| `GET /v1/funds/{id}/investors/{address}` | Saldos, importes congelados, elegibilidad y autorizaciones |
| `GET /v1/funds/{id}/requests/{requestId}` | Solicitud, pagador, beneficiario, comisión pactada y reservas |
| `GET /v1/funds/{id}/requests/{requestId}/quote` | Salida de liquidación usando la comisión fijada al crear la solicitud |
| `GET /v1/funds/{id}/quote?action=deposit&amount=1000000` | Cotización indicativa; también admite `redeem` |
| `POST /v1/funds/{id}/transactions` | Transacción sin firmar para la cartera |

Contrato de integración: [`openapi.yaml`](openapi.yaml). Tipos completos de las lecturas: [`../sdk/src/index.d.ts`](../sdk/src/index.d.ts).

## Ejemplo de transacción

```json
{
  "action": "redeem",
  "parameters": {
    "sender": "0x1111111111111111111111111111111111111111",
    "receiver": "0x2222222222222222222222222222222222222222",
    "shares": "1000000000000000000",
    "minAssetsOut": "990000"
  }
}
```

La respuesta contiene `chainId`, `from`, `to`, `data` y `value: "0"`, junto con `requiresWalletSignature: true` y `simulated: false`. El cliente comprueba la cadena y el fondo, muestra el contenido, simula y solicita la firma a la cartera. Todos los importes financieros de JSON son cadenas decimales, incluidas las respuestas.

Acciones permitidas: aprobación de activos/participaciones, suscripción, reembolso, solicitud, cancelación, devolución, transferencia de participaciones y reclamación de rendimientos cuando el manifiesto incluya el módulo. El procesamiento de solicitudes y las operaciones de gobierno se hacen con el SDK o CLI autenticado en cadena. Las firmas EIP-712 se preparan en el SDK/CLI; no se introducen en esta API.

## Límites y errores

El servidor limita cada cuerpo a 16 KiB, la URL a 2048 caracteres, las cabeceras a 50, las solicitudes activas a 64 y el ritmo a 60 solicitudes/minuto por IP. Tiene plazos de transporte RPC y solicitud HTTP. Un trabajo que agota el plazo conserva su hueco de concurrencia hasta finalizar; no puede eludir el límite creando operaciones en segundo plano. Los cuerpos que quedan incompletos se cierran tras la respuesta de error.

Los fallos de validación devuelven 400; autenticación 401; origen no autorizado 403; exceso de tamaño 413; tipo de cuerpo 415; ritmo 429; servicio ocupado/RPC fallido 503; plazo 504. Los registros contienen método, estado e identificador aleatorio; no incluyen cuerpos, claves, tokens, credenciales RPC o trazas. Las respuestas financieras llevan `Cache-Control: no-store`.

Las lecturas comprueban el hash del bloque al acabar. No implementan persistencia, reconciliación con registros bancarios, eventos históricos, colas de transacciones ni reintentos de escritura. Son una interfaz verificable al estado actual de los contratos.
