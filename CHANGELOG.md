# FundKit 3.0.0-rc.9 — Cross-Module Security & Fault Injection

- Add nine actual-contract cross-module tests with external custody vault, real compliance and freeze modules, queue, share token and NAV/custody oracles, including a 2,048-input fault-recovery fuzz campaign.
- Verify atomic rollback of balances, supply, fees, reserves, queue fields, allowances and flow/supply nonces after rejected operations; exercise stale oracles, eligibility changes, late holding caps, malformed/reverting dependencies, unsupported transfer tax, liquidity shortage and recovery.
- Extend the mandatory mutation catalog by four controls (custody freshness, NAV pause, payer recheck, escrow freeze).
- Add eight external-treasury/freeze/gate model obligations and controls and two bounded actual-bytecode Math512 division families.
- Bind exact cross-module suite identities, fuzz count and outcomes to all three original fork artifacts and add negative evidence fixtures.
- No production Solidity or dependency changes; no public deployment, external audit or production approval. All results require new exact-commit CI.

# FundKit 3.0.0-rc.8 — Advanced Formal Verification & Protocol Invariants

- Independent four-investor reference ledger across variable NAV, two settlement modes, locked fees, fee routing, request expiry/refunds and authorization; strict per-fork stateful evidence with deterministic 18-action reachability.
- Three-signer EIP-712 sequence fuzzing across approval, revocation, relaying, execution and epoch rotation.
- 56 SMT obligations/controls (50 positive, six countermodels); three new bounded Math512 symbolic checks.
- Eleven targeted mutation witnesses, including the mode/reserve guard and refund replay guard. Exact-source packet rejects missing strict campaigns, wrong suites and nonzero unexpected reverts.
- All production Solidity unchanged since rc.6. No public deployment, independent auditor sign-off or production approval.

# FundKit 3.0.0-rc.7 — Deep Adversarial Audit & Economic Security (internal)

- Add seven multi-actor economic Solidity scenarios, including NAV shock, pending cash isolation, fee locks, atomic settlement failure, expiry, rounding and differential fuzzing of split redemption.
- Correct queued SDK quotes to enforce the same uint256 gross redemption boundary as the Solidity manager.
- Add exact-integer pinned-block economic diagnostics to operational reconciliation; distinguish cash coverage, reported custody coverage, pending redemption and incompatible reserve states from independent solvency.
- Require five targeted Solidity mutations to be killed by specific executed tests in an isolated source copy; bind original and mutated source hashes and logs to the exact-commit Cancun artifact.
- Expand negative controls for evidence substitution and mutation outcomes. Keep the eleven-archive verified packet and all existing gates.
- Document residual economic risks and external audit scope. No changes to production Solidity, public deployment, independent audit opinion or production approval.

## rc.7 — governance mutation and economic stress extension

- Require four additional targeted governance mutations, each with a passing exact-test baseline and an expected security assertion failure in the isolated mutant.
- Strengthen the five economic mutation witnesses to reject unrelated failures and wrong suites. Verify both campaigns from the original Cancun archive.
- Add four hypothetical NAV/cash stress scenarios and per-request necessary redemption constraints. No change to technical readiness, valuation authority, fee policy or production Solidity.
- Keep package version rc.7 and bind all evidence to the exact reviewed main commit. Independent audit and production approval remain open.

# FundKit 3.0.0-rc.6 — Final Security Hardening

- Prevent off-chain signature replay after revocation, including preemptive revocation before relay. Direct on-chain reapproval is retained.
- Invalidate outstanding forced-transfer authorization hashes when the guardian or dual-control requirement changes.
- Add eight Solidity adversarial regression/fuzz tests and three bounded governance reference-model tests; EVM tests must pass on the exact commit.
- Record internal findings, scope boundaries and an external audit/remediation checklist; do not reuse the rc.3 Slither dispositions for changed production sources.
- Defer public deployment and production infrastructure milestones. No broadcast, external audit or production approval.

# Cambios FundKit 3.0.0-rc.3

## Main consolidation

- Consolidate the complete development history from the nine integration branches into `main` through a merge commit. The historical heads and pull requests are recorded in [Repository history](docs/REPOSITORY_HISTORY.md), so their provenance remains available after the integrated branch references are removed.
- Replace the root README with a complete English guide to the current 3.0 architecture, contracts, SDK, APIs, operational services, deployment tooling, verification workflows, and remaining approval requirements.
- Make active checkout instructions point to `main`, require reviewers to pin an exact commit, and label earlier milestone reports as historical evidence.
- Read the deployment manifest's `kitVersion` from `package.json` so generated manifests stay aligned with the installed kit.
- Keep the package version at `3.0.0-rc.3` and require fresh evidence for the consolidated `main` commit. This consolidation does not grant production approval or create a stable release. No production Solidity source changes are introduced by this consolidation update.

## Candidate engineering changes

- Recolección automática de los once ZIP originales de CI y verificación conjunta del commit, árbol, manifiesto y contenido; publicación create-only y sin propagar credenciales a almacenamiento.
- Cierre composicional de las identidades de comisiones al 25 % y al 100 % sobre todo el dominio `uint32`, con equivalencia de bytecode y dos lemas enteros independientes. Los timeouts históricos siguen registrados como resultados inconclusos.
- Diagnóstico acotado de fallos de proveedores Sepolia, validación canónica y reintentos limitados para errores transitorios; todos los proveedores configurados deben coincidir.
- Pruebas de integración del verificador completo y controles de manipulación, descarga incompleta, cambios de CI y publicación parcial. Sin cambios de Solidity en `src/`.

# Cambios FundKit 3.0.0-rc.2

- Verificación de ZIP originales por digest publicado en GitHub, inventario seguro, manifiesto de fuente, procedencia y contenidos esenciales de los once artefactos CI.
- Reproducción Sepolia por altura y hash revisados, bajo un quórum finalizado actual, con semántica explícita de evidencia histórica.
- Descomposición de la prueba amplia de comisión en equivalencia de bytecode y la obligación matemática FIN-01 existente, sin estrechar el dominio; la prueba monolítica histórica se conserva.
- No se modifican fuentes Solidity de producción ni se concede aprobación de producción.

# Cambios FundKit 3.0.0-rc.1

- Gate CI de commit exacto: consulta de ejecuciones, jobs y artefactos no caducados; rechaza omisiones, fallos, ejecuciones ajenas y árboles modificados.
- Revalidación Sepolia de solo lectura vinculada a commit, árbol, manifiesto de release, manifiesto de despliegue y diario aprobados por hash.
- Campaña Halmos amplia separada, con mayor presupuesto y bloqueo explícito ante ausencia, timeout o resultado desconocido.
- Candidata no aprobada: no se han cambiado los contratos productivos ni se presume despliegue público o auditoría externa.

# Cambios FundKit 2.7.0-rc.1

- Activo de liquidación test-only con red restringida, emisor y suministro máximo; fuera de src/.
- Verificador de ciclo institucional: 14 clones y templates exactos, fábrica/registro, recibos, gobernanza y conciliación por quórum.
- Ceremonia Sepolia de operaciones explícitas, autorizadas por hash, con finalidad y sin custodia automática de claves.
- Carga sintética y recuperación PostgreSQL para 250 y 1.000 inversores; expediente de evidencias locales y comparación pública de RPC.
- Sin cambios de Solidity de producción. Los timeouts simbólicos de comisiones de 2.6 siguen abiertos; auditoría independiente y ciclo público pendientes de evidencia.

# Cambios FundKit 2.6.0-rc.1

- Revisión incremental trazable de 158 hallazgos y sus fuentes/configuración exactas; 19 identidades reubicadas sin hallazgo semántico nuevo.
- Refuerzo del gate de Slither, procedencia de análisis y pruebas de mutación del gate.
- Migración PostgreSQL 003: hash de bloque, comprobaciones financieras completas y recuentos del historial obligatorios para readiness.
- Análisis simbólico acotado de Math512 con control negativo; el ensayo simultáneo de importe y tasa se conserva como exploratorio tras un timeout (sin contraejemplo reportado); dependencias y herramientas fijadas, SBOM, ZIP determinista y verificación de compilación reproducible.
- No modifica los contratos Solidity de producción; revisión externa y despliegue público siguen pendientes.

# Cambios FundKit 2.5.0-rc.1

- Persistencia PostgreSQL normalizada y validación de digest en base de datos, actualización de sufijos y fencing de escritores.
- Quórum RPC de sesión fijo, discrepancias no toleradas y fallo degradado explícito.
- Copia/restauración create-only, auditoría de incidentes, API de lectura y privilegios SQL separados.
- Pruebas unitarias, integración PostgreSQL, simulación de fallos y smoke opcional con contratos Anvil.
- Sin cambios de fuentes Solidity; revisión de seguridad histórica todavía pendiente.

# Cambios FundKit 2.4.0-rc.1

- Indexador por eventos, conciliación independiente de participaciones, solicitudes y reservas, persistencia y rollback controlado.
- Preflight de Sepolia sin firma, verificación de finalidad y repricing Amsterdam.
- API operativa de solo lectura con readiness, autenticación y métricas; playbook de incidentes.
- Pruebas unitarias y smoke de operaciones en los tres hard forks; no modifica contratos Solidity.

# Cambios FundKit 2.3.0-rc.1

- Obligaciones SMT con Z3, controles negativos y evidencias reproducibles.
- Vectores de aritmética de 512 bits, modelos diferenciales de contabilidad y dividendos.
- Monitor de privilegios persistente, campaña estricta y protección del destinatario de comisiones con solicitudes pendientes.
- Worklist de análisis estático y validación bajo tres hard forks.

# Cambios FundKit 2.2.0-rc.3

- Integración íntegra de contratos, SDK/API y despliegue de rc.2.
- Simulación del presupuesto de gas sobre contexto canónico, protección de la intención de firma y validación de cadena al terminar las lecturas.
- CI independiente de la aprobación de seguridad, que conserva como pendiente una revisión de fuentes modificadas.
- Evidencias de 2.1 conservadas como históricas; no se heredan como resultados nuevos.

# Cambios de FundKit 2.1.0-rc.1

Fecha de la iteración: 28 de noviembre de 2026.

## Base y compatibilidad

La base verificable es el ZIP original `01-ERC7943-FundKit.zip`. Esta entrega implementa y valida
las mejoras sobre esa base; no presupone que los cambios descritos en conversaciones anteriores
estuvieran guardados en el archivo original. FundKit es independiente de uAgri.

La migración usa Solidity 0.8.39, Foundry 1.10.1, forge-std 1.17.0 y objetivo Cancun. Los cambios
de estado y de seguridad requieren nuevos despliegues. Se preservan las interfaces internas donde
es posible y se añaden funciones explícitas; la interfaz ERC-7943 anunciada incluye la versión
vigente y la anterior como compatibilidad.

## Correcciones principales

- Reembolsos autorizados por el titular, incluyendo la variante con permit.
- Escrow separado del dinero disponible y recuperación final condicionada.
- Conversión explícita entre decimales y aritmética de precisión completa.
- Tarifas conservadas en solicitudes pendientes y cancelación por el pagador.
- Emisor financiero único, permisos de arranque retirados y protecciones del depósito del gestor.
- Dividendos con índices/fracciones y restos globales; cierres de snapshot inmutables.
- Reentrancia, respuestas ABI malformadas, pausa, antigüedad y reutilización de firmas revisadas.
- Revocación de identidad, cambios de proveedor y rotación de firmantes con generaciones de nonce.
- Adaptador de emergencia enlazado al núcleo: pausa operativa real y reanudación exclusiva del gobierno.

## Funciones implementadas

- Factoría atómica de catorce clones por fondo y registro de estados.
- Comisiones de períodos de oferta constante, custodia, perfiles de política, operaciones corporativas
  y consultas agregadas.
- SDK JavaScript con tipos, ABI verificada frente al código fuente y firmas EIP-712/EIP-2612.
- API HTTP sin custodia de claves, validación de cantidades, límites de recursos y transacciones sin firmar.
- Scripts de despliegue inicial, módulos opcionales, gobernanza, oráculos y simulación completa local.
- Informes de compilación, pruebas, fuzz, invariantes, cobertura, gas y análisis estático revisado.

Los informes de `docs/` detallan hallazgos y límites. `reports/verification.json` contiene los resultados
exactos del paquete, sin sumar ejecuciones repetidas ni pruebas de generaciones anteriores.
