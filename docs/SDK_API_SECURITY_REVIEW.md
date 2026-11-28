# Revisión de seguridad de SDK, API y despliegue

## Alcance

Revisión del código local de `sdk/`, `api/`, `scripts/` y de los dos scripts Solidity de firma. Se acompañó con pruebas unitarias, pruebas de tipos y una integración real contra Anvil. El informe global y los resultados finales de ejecución se entregan en la documentación principal. Esta revisión forma parte del desarrollo; no constituye una auditoría independiente.

## Controles incorporados y comprobaciones

| Área | Riesgo tratado | Implementación y evidencia |
| --- | --- | --- |
| Cantidades | Pérdida de precisión al usar `number` o convertir cantidades grandes | `uint/positive`, `bigint`, límites de anchos, cadenas decimales en JSON; tests de valores mayores que `2^53`, fracciones, desbordamientos y decimales del activo |
| Transacciones | Modificar calldata manteniendo un destino aparentemente válido | `checkPrepared` comprueba destino, selector, recodificación canónica, claves exactas, propietario del reembolso y spender; tests de autorizaciones a terceros, calldata añadida y selectors administrativos |
| Aprobaciones | Aprobaciones ilimitadas o dirigidas a otra cuenta | Aprobación únicamente al gestor del fondo; se rechaza `uint256.max`; el usuario elige un importe exacto o cero para revocar |
| Cadena | Firmar o consultar otro despliegue | Comprobación de chain ID y firmante; dominios EIP-712; tests de separación de cadena/contrato |
| Lecturas | Reorganización durante varias consultas paralelas | Número de bloque común y comprobación final de su hash; test de sustitución del bloque |
| ABI | Integración generada con artefactos anteriores a cambios de código | Exportador comprueba los hashes `keccak256` de todas las dependencias Solidity de cada artefacto antes de escribir la ABI |
| Firmas | Reutilizar nonces anteriores a rotaciones/revocaciones | CLI consulta `signingNonce` en oráculos y el nonce opaco de identidad. Scripts Solidity comprueban anchos antes de hacer casts |
| Arranque | Plantillas sin inicializar, permisos provisionales o cadena incorrecta | Constructores bloquean implementaciones; factoría configura atómicamente; CLI revisa propietarios, roles, retraso, recibos y código |
| API | Exponer firma, claves, RPC arbitrario o administración | API sólo lee y prepara operaciones de usuario permitidas; firmas y gobierno quedan en las carteras/CLI |
| API | Concurrencia ilimitada tras expirar una respuesta | Un trabajo sigue ocupando el límite hasta finalizar, aunque haya respondido 504; test de capacidad y recuperación |
| API | Tabla de límites de IP saturada sin posibilidad de recuperación | Limpieza de entradas expiradas al alcanzar el máximo; test con varias IP de loopback |
| API | Cuerpos/URLs excesivos, orígenes inesperados, filtración de errores | Límites explícitos, CORS exacto, token al exponer fuera de loopback, errores sanitizados y logs sin cuerpos/credenciales |
| Operación | Perder direcciones en despliegues parcialmente completados | Manifiestos/checkpoints con transacción, bloque, gas y hash de código; negativa a sobrescribir resultados existentes |

## Dependencias y límites

Las dependencias están fijadas en `package-lock.json`. `reports/npm-audit.json` contiene la respuesta de npm audit del momento de la verificación; cero alertas conocidas no demuestra ausencia de vulnerabilidades. Las herramientas de tipos son dependencias de desarrollo; la API usa el servidor HTTP nativo de Node y ethers.

La configuración del RPC, la procedencia del manifiesto y las carteras son responsabilidades del operador. Un RPC malicioso puede mentir sobre estado/recibos; la comparación de bloques evita mezclar lecturas por una reorganización observada, pero no autentica el proveedor ni sustituye la finalidad. Debe revisarse el contenido económico de cada transacción en la cartera: esta capa valida la forma y los permisos previstos, no la intención del inversor.

El servidor no almacena sesiones, documentos KYC ni claves. Si se publica, el operador debe suministrar TLS, controles de acceso y monitorización acordes con su infraestructura. El limitador no confía en `X-Forwarded-For`; detrás de un proxy se configura el control por cliente en el proxy.

Las cotizaciones no reservan precio o liquidez. Los contratos vuelven a comprobar el estado y el mínimo de salida cuando se ejecuta una operación. La API no añade automatizaciones bancarias, garantías de custodia o decisiones jurídicas.
