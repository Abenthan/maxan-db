-- ============================================================
-- 34_reparar_consumos_inventario_perdidos.sql   (script de DATOS, una sola vez)
-- Vuelve a registrar el consumo de inventario de ventas sin factura que se
-- "perdió" al editarlas, para que dejen de mostrar margen 100 %.
--
-- Contexto:
--   inventario.salidas.factura_item_id -> ventas_items(id) es ON DELETE CASCADE.
--   Hasta el commit c1049f4 del ERP, editar una venta sin factura borraba y
--   recreaba sus ítems: la cascada borraba la salida (y su salida_detalle) pero
--   la entrada quedaba con cantidad_disponible descontada y nadie volvía a
--   consumir. Resultado: venta sin costo y unidad "desaparecida" del stock.
--   Desde c1049f4 el ERP devuelve y vuelve a consumir el stock al editar/eliminar.
--
-- Casos encontrados (2026-12-10):
--   VEN24  ítem 182  producto 49 (Licencia Kaspersky SOS 8)  <- entrada 37  $228.650,00
--   VEN8   ítem 75   producto 10 (Hub USB-C ORICO 8 en 1)    <- entrada 15  $29.411,76
--   Entrada 11 (disco Kingston NV3, $273.109,24): se vendió en una venta que ya
--   no existe (eliminada). Confirmado por el usuario: NO está en inventario, se
--   deja como está (consumida, sin salida).
--
-- Qué hace:
--   Por cada caso inserta la salida y su salida_detalle apuntando a la MISMA
--   entrada y costo. NO cambia cantidad_disponible (esas unidades ya figuran
--   descontadas). Valida antes que el ítem no tenga salida, que la entrada esté
--   consumida sin detalle y que el producto coincida; si algo no cuadra, aborta.
--   Es idempotente: si ya se reparó, no inserta nada.
--
-- Cómo correrlo (SQL normal: DBeaver o psql):
--   1) Backup de la base.
--   2) SIMULAR: ejecutar tal como está (termina en ROLLBACK). Revisar el
--      resultado final: costo_inventario debe ser 228650.00 (ítem 182) y
--      29411.76 (ítem 75).
--   3) APLICAR: cambiar el ROLLBACK final por COMMIT y ejecutar otra vez.
-- ============================================================

BEGIN;

CREATE TEMP TABLE reparar (item_id int, entrada_id int) ON COMMIT DROP;
INSERT INTO reparar VALUES (182, 37), (75, 15);

-- Validaciones: aborta si algún caso no está como se diagnosticó
DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT rp.item_id, rp.entrada_id, fi.producto_id AS prod_item, e.producto_id AS prod_entrada,
           fi.cantidad, e.cantidad AS cant_entrada, e.cantidad_disponible,
           EXISTS (SELECT 1 FROM inventario.salidas s WHERE s.factura_item_id = rp.item_id) AS ya_tiene_salida,
           COALESCE((SELECT SUM(sd.cantidad_consumida) FROM inventario.salida_detalle sd WHERE sd.entrada_id = rp.entrada_id), 0) AS consumido_registrado
    FROM reparar rp
    JOIN facturacion.ventas_items fi ON fi.id = rp.item_id
    JOIN inventario.entradas e ON e.id = rp.entrada_id
  LOOP
    IF r.ya_tiene_salida THEN
      RAISE NOTICE 'Ítem % ya tiene salida: se omite (ya reparado)', r.item_id;
      DELETE FROM reparar WHERE item_id = r.item_id;
      CONTINUE;
    END IF;
    IF r.prod_item IS DISTINCT FROM r.prod_entrada THEN
      RAISE EXCEPTION 'Ítem %: producto % no coincide con la entrada % (producto %)', r.item_id, r.prod_item, r.entrada_id, r.prod_entrada;
    END IF;
    IF r.cant_entrada - r.consumido_registrado - r.cantidad_disponible < r.cantidad THEN
      RAISE EXCEPTION 'Entrada %: no tiene % unidad(es) consumidas sin detalle (cantidad %, registrado %, disponible %)',
        r.entrada_id, r.cantidad, r.cant_entrada, r.consumido_registrado, r.cantidad_disponible;
    END IF;
  END LOOP;
  IF (SELECT COUNT(*) FROM reparar) <> (SELECT COUNT(*) FROM reparar rp JOIN facturacion.ventas_items fi ON fi.id = rp.item_id) THEN
    RAISE EXCEPTION 'Algún ítem a reparar no existe';
  END IF;
END $$;

-- Insertar salida + detalle (mismo costo de la entrada; no toca cantidad_disponible)
WITH nuevas AS (
  INSERT INTO inventario.salidas (factura_item_id, producto_id, cantidad, costo_total)
  SELECT fi.id, fi.producto_id, fi.cantidad, ROUND(fi.cantidad * e.costo_unitario, 2)
  FROM reparar rp
  JOIN facturacion.ventas_items fi ON fi.id = rp.item_id
  JOIN inventario.entradas e ON e.id = rp.entrada_id
  RETURNING id, factura_item_id, cantidad
)
INSERT INTO inventario.salida_detalle (salida_id, entrada_id, cantidad_consumida, costo_unitario)
SELECT n.id, rp.entrada_id, n.cantidad, e.costo_unitario
FROM nuevas n
JOIN reparar rp ON rp.item_id = n.factura_item_id
JOIN inventario.entradas e ON e.id = rp.entrada_id;

-- Resultado
SELECT v.numero_completo, ui.venta_item_id, ui.descripcion, ui.valor_linea,
       ui.costo_inventario, ui.costo_directo, ui.utilidad
FROM facturacion.vw_utilidad_items ui
JOIN facturacion.ventas_items fi ON fi.id = ui.venta_item_id
JOIN facturacion.ventas v ON v.id = fi.venta_id
WHERE ui.venta_item_id IN (182, 75);

-- Entradas consumidas sin detalle que quedan (debe quedar solo la 11, el disco vendido en una venta eliminada)
SELECT e.id, e.producto_id, e.cantidad, e.cantidad_disponible
FROM inventario.entradas e
WHERE e.cantidad - e.cantidad_disponible
      <> COALESCE((SELECT SUM(sd.cantidad_consumida) FROM inventario.salida_detalle sd WHERE sd.entrada_id = e.id), 0);

ROLLBACK;
