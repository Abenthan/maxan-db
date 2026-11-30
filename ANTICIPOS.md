# Anticipos de clientes — plan y bitácora

> Documento vivo. Se actualiza a medida que avanza la implementación.
>
> - **Inicio:** 2026-11-30
> - **Estado actual:** implementación completa y probada en desarrollo. Build frontend validado.
>   **Pendiente:** backup y despliegue en producción.
> - **Alcance:** anticipos de clientes (cobros recibidos antes de facturar).
> - **Fuera de alcance:** anticipos a proveedores, notas débito y cambios al flujo de pagos normales.

---

## 1. Objetivo

Registrar un cobro recibido de un cliente que todavía no se aplica a una factura y
mantenerlo como saldo a favor. El anticipo se modela reutilizando `cartera.pagos` y
`cartera.pago_aplicaciones`, de modo que los triggers existentes de saldo sigan siendo
la única fuente de verdad.

**Invariante:**

```text
disponible = valor_total - SUM(pago_aplicaciones.valor_aplicado)
```

No se crea una tabla nueva de anticipos ni se duplica el ledger de cartera.

---

## 2. Decisiones cerradas

| # | Decisión |
|---|---|
| 1 | Un anticipo es un `cartera.pagos` con `es_anticipo = true`. |
| 2 | El disponible se deriva de las aplicaciones; no se almacena un saldo separado. |
| 3 | Se reutilizan los permisos `cartera.ver` y `cartera.gestionar`. No hay permisos nuevos. |
| 4 | Página propia **Anticipos** en el grupo CARTERA del sidebar. |
| 5 | En **Pagos**, los anticipos muestran badge **Anticipo**, el valor `sin_aplicar` y redirigen a Anticipos al hacer clic. |
| 6 | Estados derivados: `Disponible`, `Parcial`, `Aplicado`, `Anulado`. |
| 7 | Un anticipo con aplicaciones no puede anularse hasta desaplicarlas. |
| 8 | Solo se puede aplicar a facturas del mismo cliente. |
| 9 | No se permite aplicar más del disponible del anticipo ni más del saldo de la factura. |
| 10 | La anulación desde el endpoint histórico de pagos se bloquea para anticipos; se usa el endpoint específico. |

---

## 3. Cambios de esquema

Migración: `30_anticipos.sql` (idempotente).

### 3.1 `cartera.pagos`

Nueva columna:

```sql
es_anticipo boolean NOT NULL DEFAULT false
```

Índice parcial:

```sql
CREATE INDEX idx_pagos_anticipos
    ON cartera.pagos (cliente_id, fecha_pago)
    WHERE es_anticipo AND NOT anulado;
```

### 3.2 Vistas

- `cartera.vw_pagos_resumen`: conserva las columnas existentes y agrega `es_anticipo` al final.
- `cartera.vw_anticipos`: detalle derivado del anticipo, con disponible y estado.
- `cartera.vw_anticipos_cliente`: saldo a favor agregado por cliente.

Los mismos objetos están sincronizados en `init/07_cartera.sql` y `init/90_vistas.sql`
para instalaciones nuevas.

---

## 4. API

Todas las rutas están bajo `/api/cartera/anticipos`.

| Método | Ruta | Permiso | Descripción |
|---|---|---|---|
| GET | `/` | `cartera.ver` | Listar anticipos; filtros por cliente, estado y fechas |
| GET | `/:id` | `cartera.ver` | Detalle con aplicaciones |
| POST | `/` | `cartera.gestionar` | Crear anticipo |
| POST | `/:id/aplicar` | `cartera.gestionar` | Aplicar disponible a una o más facturas |
| DELETE | `/:id/aplicaciones/:aplicacion_id` | `cartera.gestionar` | Revertir una aplicación |
| POST | `/:id/anular` | `cartera.gestionar` | Anular anticipo sin aplicaciones |

### Validaciones de aplicación

- El anticipo existe y no está anulado.
- El total nuevo no supera el disponible.
- Cada factura existe.
- La factura pertenece al cliente del anticipo.
- La factura no está anulada ni rechazada.
- El monto no supera el saldo pendiente de la factura.

La operación usa transacción y bloqueos `FOR UPDATE` sobre anticipo y facturas para
evitar condiciones de carrera.

---

## 5. Frontend

Archivos nuevos:

- `frontend/src/lib/anticipos.ts`: tipos y formateadores.
- `frontend/src/pages/Anticipos.tsx`: listado, filtros, alta, aplicación, detalle, desaplicación y anulación.
- `frontend/src/pages/NuevoAnticipo.tsx`: formulario de nuevo anticipo.

Integración:

- `App.tsx`: rutas `cartera/anticipos` y `cartera/anticipos/nuevo`.
- `Layout.tsx`: ítem **Anticipos** en CARTERA.
- `Pagos.tsx`: badge, columna “Sin aplicar” y navegación a Anticipos.

La creación de anticipos usa los permisos existentes; no requiere cerrar sesión para
que aparezcan nuevos permisos.

---

## 6. Pruebas en desarrollo

Base de datos: `maxan_db_dev` (PostgreSQL 16, contenedor `maxan_db_dev`).
Migración `30_anticipos.sql` aplicada correctamente.

| Caso | Resultado |
|---|---|
| Crear anticipo de cliente | OK (`201`, estado `Disponible`) |
| Aplicar parcialmente a factura | OK (estado `Parcial`, saldo recalculado) |
| Aplicar por encima del disponible | Bloqueado (`409`) |
| Completar aplicación | OK (estado `Aplicado`, disponible `0`) |
| Anular con aplicaciones | Bloqueado (`409`) |
| Desaplicar | OK (disponible restaurado y saldo de factura incrementado) |
| Aplicar a factura de otro cliente | Bloqueado (`400`) |
| Anular sin aplicaciones | OK |
| Regresión: crear pago normal | OK (`es_anticipo = false`) |
| Regresión: anular pago normal | OK (saldo de factura restaurado) |
| Residuos de prueba | Eliminados |

Validaciones adicionales:

- `npx tsc -b`: OK.
- `npm run build`: OK.
- `init/` aplicado desde cero en PostgreSQL 16.15 temporal: OK.
- Verificadas en instalación nueva: columna `es_anticipo`, `vw_anticipos`,
  `vw_anticipos_cliente` y `vw_pagos_resumen`.

---

## 7. Despliegue en producción

### 7.1 Backup previo

| Archivo | Formato | Tamaño | SHA-256 |
|---|---|---|---|
| `backups/dump-maxan_erp-202611301331-pre-anticipos.dump` | `pg_dump -Fc` | 481 KB | `85A134BE7044CDA13295464833456707C0DAD33364D8062A3511F5336DB68855` |
| `backups/dump-maxan_erp-202611301331-pre-anticipos.sql` | SQL plano `--column-inserts` | 1.7 MB | `9BB379715348EB73F600564E1AB3723C807B773C6DE225BC38005E1394DFFCCD` |

- Origen: contenedor `maxan_db`, base `maxan_erp`, producción.
- Copia conservada en el servidor (`~/maxan-db/backups/`) y en el repositorio local.
- Hashes verificados localmente contra los calculados en el servidor.

### 7.2 Migración

- `30_anticipos.sql` aplicada en producción en una transacción única (`psql -1 -v ON_ERROR_STOP=1`).
- Verificado: columna `es_anticipo`, vistas `vw_anticipos` y `vw_anticipos_cliente`.
- Anticipos existentes antes de la migración: **0**.

### 7.3 Despliegue y verificación

- `maxan-erp` actualizado a `6dd09a8` y desplegado con `deploy.sh`.
- Backend: `200` y `{"status":"ok","db":"connected"}`.
- Frontend: `200` en `127.0.0.1:8084`.
- Dominio `https://erp.maxansistemas.com`: `200`.
- `GET /api/cartera/anticipos` sin token: `401`.
- `GET /api/cartera/anticipos` con JWT de prueba: `[]` (sin datos de prueba).
- `GET /api/cartera/pagos` incluye `es_anticipo: false` en pagos normales.
- Sin residuos de prueba en producción.

**Healthcheck del frontend resuelto:** el `Dockerfile` usaba `http://localhost:80/`, que
dentro del contenedor resuelve a IPv6 (`[::1]`) mientras nginx escucha en IPv4, por lo que
Docker marcaba `maxan-frontend` como `unhealthy` aunque servía `200`. Se cambió a
`http://127.0.0.1:80/` (commit `e8bf434`), se reconstruyó el contenedor en producción y
ahora aparece `healthy` con `FailingStreak: 0`. Backend y base de datos no se modificaron.

Producción: `maxan_db` en `149.130.171.164`. Contenedores ERP:
`maxan-backend` y `maxan-frontend`.

---

## 8. Riesgos y consideraciones

- Los pagos históricos quedan con `es_anticipo = false`; no se reinterpretan datos existentes.
- `pago_aplicaciones` tiene `UNIQUE(pago_id, venta_id)`. Para acumular una segunda
  aplicación a la misma factura se actualiza la fila existente y se llama manualmente
  a `cartera.fn_recalcular_saldo`, porque el trigger de saldo solo dispara en INSERT/DELETE.
- El disponible se calcula con `numeric`; la tolerancia de comparación es `0.01`.
- No se modifican inventario ni utilidad al crear o aplicar anticipos.
