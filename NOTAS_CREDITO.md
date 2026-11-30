# Notas crédito — plan y bitácora

> Documento vivo. Se actualiza a medida que avanza la implementación.
>
> - **Inicio:** 2026-11-29
> - **Estado:** implementación completa en desarrollo y verificada. **Producción aún no migrada ni desplegada.**
> - **Alcance:** nota crédito de **factura de compra** y de **factura de venta**.
> - **Fuera de alcance:** notas débito y notas crédito manuales (las ventas manuales con
>   `cufe IS NULL` se anulan con la opción existente "Eliminar venta").

---

## 1. Backup previo (obligatorio antes de tocar producción)

| Archivo | Formato | Tamaño | SHA-256 |
|---|---|---|---|
| `backups/dump-maxan_erp-202611290708.sql` | `pg_dump -Fc` (custom, binario) | 447 747 B | `CB1507F277AE2F1177A635726200D2A5B5FFEFDE11602634FBA407B4AF29E367` |
| `backups/dump-maxan_erp-202611290708-plain.sql` | SQL plano `--column-inserts` | 1 695 063 B | `AFA22A7F880492AF6B7B706928D7D8A5D7AD7CE45A2254F2C3EBCA0947C2F8AC` |
| `backups/dump-maxan_erp_dev-202611290713.sql` | `pg_dump -Fc` (custom, binario) | 234 752 B | `253EC6D4A212584ED03062BCF1E25BBCD2A60D1ECE45E6641AB57626681868B0` |
| `backups/dump-maxan_erp_dev-202611290713-plain.sql` | SQL plano `--column-inserts` | 607 499 B | `818B13D1B7D72D07A300D5352F2BF741EA59B0BFADC9C28B0CADA49CB43A7F66` |

- Origen producción: **`maxan_db`** en `149.130.171.164` (PostgreSQL 16.13), tomado el
  **2026-11-29 07:08**.
- Origen desarrollo: **`maxan_db_dev`** en Docker local, tomado el **2026-11-29 07:13**,
  después de levantar los contenedores.
- Verificación de producción: el dump `-Fc` lista **42 tablas con datos**; el plano contiene
  **1190 INSERT**. Los hashes locales coinciden con los del servidor.
- Al SQL plano se le quitaron los meta-comandos `\restrict` / `\unrestrict` de pg_dump 16
  (rompen DBeaver). Se conservó `ON DELETE RESTRICT` de las FKs.

### Estado de producción al momento del backup

| Tabla | Filas |
|---|---|
| `compras.facturas_compra` | 27 |
| `facturacion.ventas` | 97 (17 manuales, `cufe IS NULL`) |
| `facturacion.ventas_items` | 142 |
| `gastos.gastos` | 90 |
| `inventario.entradas` | 19 |
| `inventario.salidas` | 16 |
| `cartera.pagos` | 35 |
| `usuarios.permisos` | 28 (`MAX(id) = 2825`) |

No existe ninguna tabla de notas crédito.

---

## 2. Decisiones cerradas

| # | Decisión |
|---|---|
| 1 | **NC de compra ⇒ gastos negativos** en `gastos.gastos`. El trigger `inventario.fn_crear_entrada` genera la entrada negativa correspondiente. |
| 2 | **Factura referenciada no registrada ⇒** se guarda con `estado = 'sin_aplicar'`, sin efectos, hasta vincularla manualmente. |
| 3 | **Solo notas crédito.** Notas débito fuera de alcance (parser preparado, sin tablas ni UI). |
| 4 | **Sin NC manuales.** Ventas manuales se anulan con "Eliminar venta". |

**Principio rector:** *la NC revierte exactamente lo que hizo la factura original al registrarse.*

- Factura de compra → creó `gastos` + `inventario.entradas` ⇒ la NC crea gastos negativos + entradas negativas.
- Factura de venta (XML) → creó `ventas` + cartera y **no** consumió inventario ⇒ la NC reduce
  cartera e ingreso y **no** toca inventario. La devolución física se registra con el módulo
  actual "Nuevo ingreso" (`origen = 'otro'`, referencia `NC <numero>`).

---

## 3. Decisiones adicionales confirmadas

| # | Decisión | Estado |
|---|---|---|
| a | La NC de venta **no** revierte inventario automáticamente. La devolución física se registra con "Nuevo ingreso". | Confirmado |
| b | Un solo ítem de sidebar **"Notas crédito"** con pestañas Compra/Venta. | Confirmado |
| c | Corregir en este trabajo `anularPago` (retención) y `ventasController.update` (saldo). | Confirmado |
| d | Bloquear NC contra ventas manuales (`cufe IS NULL`); deben usar "Eliminar venta". | Implementado |

---

## 4. Cambios de esquema propuestos

### 4.1 Tablas nuevas

**`compras.notas_credito_compra`**

```
id, factura_compra_id (nullable), proveedor_id, receptor_id,
numero, cude (UNIQUE), tipo_nota_code (default '91'),
fecha_emision, hora_emision, moneda, motivo,
response_code, response_description,
ref_factura_numero, ref_factura_cude,
valor_subtotal, valor_impuestos, valor_total,
estado ('aplicada' | 'sin_aplicar' | 'anulada'),
gastos_generados integer[] (IDs de los gastos de reversión, para anular),
observaciones, created_at, updated_at
```

- `compras.notas_credito_compra_items`: `numero_linea`, `descripcion`, `codigo_producto`,
  `cantidad`, `unidad_medida`, `valor_unitario`, `valor_linea`, `producto_id`, `gasto_id`.
- `compras.notas_credito_compra_impuestos`: `tipo_impuesto`, `nombre_impuesto`,
  `porcentaje`, `base_gravable`, `valor`.
- `compras.notas_credito_compra_archivos`: `tipo_archivo`, `nombre_archivo`,
  `contenido_xml`, `hash_sha256`.

**`facturacion.notas_credito_venta`** — misma forma, con `venta_id` (nullable),
`emisor_id`, `receptor_id`, y `venta_item_id` en los ítems.

### 4.2 Columnas nuevas

```sql
ALTER TABLE facturacion.ventas      ADD COLUMN valor_notas_credito numeric(18,2) NOT NULL DEFAULT 0;
ALTER TABLE compras.facturas_compra ADD COLUMN valor_notas_credito numeric(18,2) NOT NULL DEFAULT 0;
```

`valor_a_pagar` **no se modifica** (sigue siendo el valor fiscal del documento).
Neto = `valor_a_pagar - valor_notas_credito`.

Ampliar el CHECK de `facturacion.ventas.estado` con `'nota_credito_total'`.

### 4.3 Funciones y triggers

- `cartera.fn_recalcular_saldo(p_venta_id int)`: función normal reutilizable que calcula
  `neto = valor_a_pagar - valor_notas_credito`, `saldo = GREATEST(neto - pagos - retención, 0)`
  y el estado (`nota_credito_total` / `pagada` / `pagada_parcial` / `pendiente_pago`).
- `cartera.fn_actualizar_saldo()` pasa a ser un wrapper que la llama.
- Trigger `AFTER INSERT/UPDATE/DELETE` en cada tabla de NC: recalcula
  `valor_notas_credito` en la factura padre y, en ventas, el saldo.

### 4.4 Vistas

| Vista | Cambio |
|---|---|
| `facturacion.vw_facturas_resumen` | `valor_notas_credito` + `valor_neto` |
| `facturacion.vw_utilidad_items` | `valor_linea` neto de NC |
| `inventario.vw_utilidad_productos` | `ingreso_ventas` neto de NC (costo sin cambios) |
| `cartera.vw_cartera_activa` | `valor_notas_credito`; `total_pagado` corregido; estado `'Nota crédito'` |
| `cartera.vw_pago_detalle` | `factura_valor` = neto |

### 4.5 Permisos

| ID | Código | Módulo |
|---|---|---|
| 520 | `notas_credito.ver` | Notas crédito |
| 521 | `notas_credito.gestionar` | Notas crédito |

Verificado: libres en producción (`MAX(id) = 2825`, sin colisión en 520/521).

---

## 5. Endpoints

| Método | Ruta | Permiso |
|---|---|---|
| POST | `/api/notas-credito/{compra\|venta}/parsear-xml` | `notas_credito.gestionar` |
| POST | `/api/notas-credito/{compra\|venta}` | `notas_credito.gestionar` |
| GET | `/api/notas-credito/{compra\|venta}` | `notas_credito.ver` |
| GET | `/api/notas-credito/{compra\|venta}/:id` | `notas_credito.ver` |
| POST | `/api/notas-credito/{compra\|venta}/:id/vincular` | `notas_credito.gestionar` |
| POST | `/api/notas-credito/{compra\|venta}/:id/anular` | `notas_credito.gestionar` |

---

## 6. Plan por fases

- [x] **Fase 0 — Base de datos**
  - [x] `29_notas_credito.sql` (tablas, columnas, triggers, función de saldo, vistas, CHECK)
  - [x] Actualizar `init/` (edición controlada; validado desde cero en PostgreSQL limpio)
  - [x] Seeds: permisos 520/521 y asignación a roles
  - [x] Aplicar en dev y verificar
- [x] **Fase 1 — Parser**
  - [x] `parseCreditNoteXML` + `extractCreditNoteLines` + extracción de `BillingReference`
  - [x] Leer solo el `CreditNote` interno (el `AttachedDocument` exterior tiene otro `cbc:ID`)
  - [x] Probar con `xml compras/ad090074605402826NCD00004830.xml`
- [x] **Fase 2 — Backend NC compra**
  - [x] `notasCreditoController` + rutas (parsear, guardar, vincular, anular, listar)
  - [x] Efectos: gastos negativos + entradas negativas + gastos de impuestos negativos
  - [x] Caso real: NCD4830 → POB42676 no registrada ⇒ `sin_aplicar`
- [x] **Fase 3 — Backend NC venta**
  - [x] Resolución por `cufe` / `numero_completo` + NIT del tercero, match de ítems
  - [x] Sin efecto en inventario
  - [x] Bloqueo de NC contra ventas manuales
- [x] **Fase 4 — Consultas y reportes**
  - [x] Vistas netas
  - [x] Dashboard (neto + filtro de estado + KPI de NC)
  - [x] Cartera y utilidad
- [x] **Fase 5 — Frontend**
  - [x] `NotasCredito.tsx` (pestañas Compra/Venta, "Pendientes de conciliar")
  - [x] `NuevaNotaCredito.tsx` (parsear → previsualizar → guardar)
  - [x] Sidebar, badges en `Compras.tsx` / `Facturas.tsx`, sección en `Factura.tsx`
  - [x] TypeScript y build de producción
- [x] **Fase 6 — QA y despliegue**
  - [x] Pruebas funcionales con XML real y datos sintéticos en dev
  - [x] Backup fresco de producción pre-despliegue (`dump-maxan_erp-202611300648-pre-notas-credito.dump`)
  - [x] Aplicar `29` en producción **antes** del backend (transacción única, sin errores)
  - [x] Verificar en producción tablas, vistas, triggers, permisos 520/521 y roles
  - [x] Prueba transaccional del trigger de cartera en producción (insert 1 000 → saldo 959 000; anular → restaurado; `ROLLBACK`)
  - [x] Deploy backend + frontend (`maxan-erp` commit `ff32d14`, `git pull` + build + `up -d`)
  - [x] Health post-deploy: backend `{"status":"ok","db":"connected"}`, frontend y `https://erp.maxansistemas.com` 200; endpoints NC responden `401` sin token
  - [ ] QA visual en navegador con usuario real
  - [ ] Cerrar sesión / volver a entrar (permisos viajan en el JWT)

---

## 6.1 Archivos implementados

**`maxan-db`**
- `29_notas_credito.sql`
- `init/00_core.sql`, `init/03_compras.sql`, `init/04_facturacion.sql`,
  `init/90_vistas.sql`, `init/99_fk_cross.sql`
- `seeds/01_permisos.sql`, `seeds/03_roles_permisos.sql`

**`maxan-erp/backend`**
- `src/services/xmlParser.js`
- `src/controllers/notasCreditoController.js`
- `src/routes/notasCredito.js`, registro en `src/index.js`
- Ajustes en `carteraController`, `dashboardController`, `facturacionController`,
  `ventasController` y `seed/permisos.js`

**`maxan-erp/frontend`**
- `src/lib/notasCredito.ts`
- `src/pages/NotasCredito.tsx`, `src/pages/NuevaNotaCredito.tsx`
- Rutas en `App.tsx`, ítem en `Layout.tsx`
- Integración en `Facturas.tsx`, `Factura.tsx`, `Compras.tsx`, `CompraDetalle.tsx`,
  `Cartera.tsx`, `Dashboard.tsx` y `Utilidad.tsx`

## 6.2 Pruebas realizadas

- Parser con el XML real `NCD4830`: número, CUDE, fecha, tipo 91, motivo, referencia
  `POB42676`, emisor/receptor, ítem e impuestos correctos.
- `parseInvoiceXML` sigue rechazando CreditNote; `parseCreditNoteXML` rechaza DebitNote.
- NC de compra real guardada como `sin_aplicar` (POB42676 no existe en dev).
- Ciclo completo de compra con datos sintéticos: factura + producto + gasto original;
  al vincular, gasto `-1.385.000`, entrada `-1`, stock `1 → 0` y costo `1.385.000 → 0`;
  al anular, se eliminaron el gasto y la entrada y se restauró stock/costo.
- Ciclo completo de venta: cartera `1.385.000 → 0`, estado `nota_credito_total`,
  `venta_item_id` vinculado; al anular, saldo y estado se restauraron.
- `vw_utilidad_items`: ingreso neto `30.000`, bruto `50.000`, NC `20.000`.
- Bloqueo de NC contra venta manual (`cufe IS NULL`).
- Endpoints de dashboard, cartera, utilidad y filtro `factura_id` respondiendo.
- `npx tsc -b` y `npm run build` sin errores.
- `init/` + `seeds/` aplicados desde cero en un PostgreSQL 16 temporal.
- Datos sintéticos eliminados al terminar las pruebas.

## 6.3 Drift de desarrollo detectado (no modificado fuera de la migración)

- `facturacion.ventas` no tenía PK; la tabla legacy `facturacion.facturas` conserva
  el índice `facturas_pkey`.
- `facturacion.ventas_items` no tenía PK; la tabla legacy `facturacion.factura_items`
  conserva `factura_items_pkey`.
- 49 de 50 ventas de dev apuntan a terceros que no existen en `generales.terceros`.
- `cartera.pago_aplicaciones` no tiene la FK a `ventas` en dev.
- `ventas_items` no tiene el cascade a `ventas` en dev.

La migración `29` incluye guardas para crear `ventas_pkey` / `ventas_items_pkey` si faltan,
lo que permite las FKs nuevas sin tocar las tablas legacy. El resto del drift queda
documentado para una limpieza futura.

---

## 7. Validaciones previstas

- CUDE duplicado → `409`.
- `valor_notas_credito + valor_total > valor_a_pagar` (tolerancia 1 COP) → bloquear
  "factura sobre-acreditada".
- Factura referenciada `anulada` / `rechazada` → bloquear.
- Ítem sin producto matcheado → gasto `Operacional` (no afecta stock) + aviso.
- NC de venta con ítem sin `venta_item_id` → afecta cartera e ingreso, no utilidad por línea.
- Anular NC: borra los gastos generados (cascade a entradas), recalcula y conserva el registro.

---

## 8. Bitácora

| Fecha | Avance |
|---|---|
| 2026-11-29 07:08–07:13 | Backups de producción y desarrollo tomados y verificados. Documento creado. |
| 2026-11-29 | Fase 0: migración `29` aplicada en dev; `init/` y seeds actualizados y validados desde cero. |
| 2026-11-29 | Fases 1–4: parser, backend de compra/venta, cartera, utilidad, dashboard y vistas netas implementados y probados. |
| 2026-11-29 | Fase 5: frontend implementado; TypeScript y build de producción pasan. Datos de prueba eliminados. |
| 2026-11-29 | Pendiente: QA visual, aplicación de migración en producción y despliegue. |
| 2026-11-30 06:48 | Backup pre-despliegue de producción `dump-maxan_erp-202611300648-pre-notas-credito.dump` (447 747 B, SHA256 `A91E6B66…2416`). Producción verificada antes: 97 ventas (17 manuales), 27 compras, sin objetos NC ni permisos 520/521. |
| 2026-11-30 06:50 | Migración `29` aplicada en producción en transacción única (`psql -1 -v ON_ERROR_STOP=1`), sin errores. Verificado: 4 tablas NC, `valor_notas_credito` en ventas/compras/vistas, 4 triggers, permisos 520 (`ver`) y 521 (`gestionar`) asignados (Admin/Operador gestionar, Consultor ver). |
| 2026-11-30 06:50 | Prueba transaccional del trigger de cartera en producción: insert NC 1 000 sobre venta 149 → saldo 960 000 → 959 000; anular → saldo restaurado; `ROLLBACK` sin residuos. |
| 2026-11-30 06:53 | Código `maxan-erp` commit `ff32d14` pusheado a `origin main` y desplegado en servidor (`git pull` + build + `up -d`). Backend healthy y `/health` OK; frontend y `https://erp.maxansistemas.com` responden 200; `/api/notas-credito/*` devuelve 401 sin token (rutas montadas). |
| 2026-11-30 | **Pendiente sólo QA funcional del usuario**: cerrar sesión / volver a entrar para refrescar el JWT con los permisos 520/521 y revisar el ítem "Notas crédito". |

---

## 9. Deuda técnica detectada

**Resuelta en este trabajo:**
1. `carteraController.anularPago` ahora limpia `valor_retencion_fuente` y recalcula el saldo.
2. `ventasController.update` ahora usa `cartera.fn_recalcular_saldo`.
3. `dashboardController` ahora excluye `anulada` / `rechazada`.

**Pendiente (no bloqueante):**
4. `vw_utilidad_items` resta la retención completa en **cada** línea (con varias líneas
   distorsiona el margen). Cambiarlo altera números históricos: tarea aparte.
5. `routes/compras.js`, `facturas.js`, `facturacion.js`, `cartera.js` sin `authorize` granular.
6. Tras restaurar un backup `--column-inserts` hay que re-sincronizar **todas** las secuencias.
7. Limpiar el drift de desarrollo descrito en §6.3 (PKs, FKs y terceros huérfanos).
