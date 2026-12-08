-- ============================================================
-- 33_pagos_ventas_sin_factura.sql   (script de DATOS, una sola vez)
-- Registra el pago de contado de las ventas sin factura que quedaron
-- pendientes, para que salgan de Cartera y sumen en Ingresos.
--
-- Contexto:
--   Hasta ahora, al crear una venta sin factura (cufe IS NULL, número VEN…)
--   el ERP la dejaba en 'pendiente_pago' y nadie registraba el pago, aunque
--   todas se cobraron de contado. Desde este cambio el formulario de venta
--   registra el pago automáticamente (forma de pago "Contado").
--
-- Qué hace:
--   1. Recalcula saldo/estado de las ventas sin factura (corrige saldos viejos
--      desalineados con sus pagos).
--   2. A cada venta sin factura con saldo > 0 le crea un pago en cartera.pagos:
--        medio      = 'Transferencia Bancaria'
--        fecha_pago = fecha de la venta
--        valor      = saldo pendiente
--        referencia = 'Contado <numero>'  (la misma que usa el ERP, así la
--                     edición de la venta reconoce el pago como "de contado")
--      y lo aplica a la venta (el trigger deja saldo 0 y estado 'pagada').
--   Es idempotente: si se corre otra vez no encuentra ventas pendientes.
--
-- Cómo correrlo (SQL normal: sirve en DBeaver o en psql):
--   1) Hacer backup de la base de datos.
--   2) SIMULAR: ejecutar el script completo tal como está
--      (DBeaver: "Ejecutar script", Alt+X, con Auto-commit activado).
--      Termina en ROLLBACK, así que no guarda nada. Revisar los resultados:
--        - lista de ventas a pagar, y cantidad / total
--        - "números repetidos" y "siguen con saldo" deben salir vacíos
--   3) APLICAR: cambiar la última línea  ROLLBACK;  por  COMMIT;  y ejecutar
--      el script completo otra vez.
--   Si algo falla a mitad, ejecutar  ROLLBACK;  antes de reintentar.
-- ============================================================

BEGIN;

-- El medio de pago debe existir (se busca por nombre, no por id).
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM cartera.medios_pago WHERE nombre = 'Transferencia Bancaria') THEN
    RAISE EXCEPTION 'No existe el medio de pago "Transferencia Bancaria" en cartera.medios_pago';
  END IF;
END $$;

-- 1. Saldos al día
SELECT count(*) AS ventas_sin_factura_recalculadas
FROM (
  SELECT cartera.fn_recalcular_saldo(v.id)
  FROM facturacion.ventas v
  WHERE v.cufe IS NULL AND v.estado NOT IN ('anulada', 'rechazada')
) x;

-- 2. Ventas a pagar
CREATE TEMP TABLE _ventas_contado ON COMMIT DROP AS
SELECT v.id, v.numero_completo, v.fecha_emision, v.receptor_id, v.saldo_pendiente
FROM facturacion.ventas v
WHERE v.cufe IS NULL
  AND v.estado NOT IN ('anulada', 'rechazada', 'nota_credito_total')
  AND COALESCE(v.saldo_pendiente, 0) > 0;

-- Resultado: ventas sin factura a las que se les registrará el pago
SELECT c.id AS venta_id, c.numero_completo, c.fecha_emision, t.razon_social AS cliente, c.saldo_pendiente AS valor
FROM _ventas_contado c
LEFT JOIN generales.terceros t ON t.id = c.receptor_id
ORDER BY c.fecha_emision, c.id;

-- Resultado: cantidad y total
SELECT count(*) AS cantidad, COALESCE(sum(saldo_pendiente), 0) AS total FROM _ventas_contado;

-- 3. Pagos + aplicaciones (uno por venta; se enlaza por id de venta, no por número,
--    porque el número VEN… podría estar repetido si la secuencia se desfasó)
DO $$
DECLARE
  r        record;
  v_medio  integer;
  v_pago   integer;
BEGIN
  SELECT id INTO v_medio FROM cartera.medios_pago WHERE nombre = 'Transferencia Bancaria' ORDER BY id LIMIT 1;
  FOR r IN SELECT * FROM _ventas_contado ORDER BY id LOOP
    INSERT INTO cartera.pagos (cliente_id, medio_pago_id, referencia, fecha_pago, valor_total, observaciones)
    VALUES (r.receptor_id, v_medio, 'Contado ' || r.numero_completo, r.fecha_emision, r.saldo_pendiente,
            'Pago de contado registrado por script (33_pagos_ventas_sin_factura)')
    RETURNING id INTO v_pago;
    INSERT INTO cartera.pago_aplicaciones (pago_id, venta_id, valor_aplicado)
    VALUES (v_pago, r.id, r.saldo_pendiente);
  END LOOP;
END $$;

-- 4. Verificación
-- Resultado: números de venta repetidos (debe estar vacío; si no, re-sincronizar facturacion.ventas_manual_seq)
SELECT numero_completo, count(*) AS veces
FROM facturacion.ventas WHERE cufe IS NULL GROUP BY 1 HAVING count(*) > 1;

-- Resultado: ventas sin factura que siguen con saldo (debe estar vacío)
SELECT v.id, v.numero_completo, v.estado, v.saldo_pendiente
FROM facturacion.ventas v
WHERE v.cufe IS NULL AND v.estado NOT IN ('anulada', 'rechazada') AND COALESCE(v.saldo_pendiente, 0) > 0;

-- ============================================================
-- SIMULACIÓN por defecto: no guarda nada.
-- Para APLICAR cambie la siguiente línea por:   COMMIT;
-- ============================================================
ROLLBACK;
