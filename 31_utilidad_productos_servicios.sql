-- ============================================================
-- 31_utilidad_productos_servicios.sql
-- Corrige inventario.vw_utilidad_productos para servicios y
-- productos no inventariables (caso AB745 / AB787).
--
-- Problema detectado:
--   - ingreso_ventas se calculaba solo desde inventario.salidas,
--     así que las líneas de servicio sin consumo FIFO (dominios,
--     licencias, soporte, etc.) no sumaban ingreso.
--   - otros_costos excluía toda clasificación 'Suministros'. En un
--     producto NO inventariable el trigger fn_crear_entrada() no crea
--     entrada, así que ese costo no aparecía en ningún reporte.
--   - los gastos vinculados a una línea de venta (venta_item_id)
--     tampoco se atribuían al producto de esa línea.
--
-- Solución:
--   - ingreso_ventas = ventas_items con producto_id (neto de NC
--     aplicadas, sin facturas anuladas/rechazadas). Ya no depende de
--     que exista una salida de inventario.
--   - otros_costos = gastos con producto_id (los que NO son Suministros,
--     más los Suministros cuyo producto no es inventariable) + gastos
--     vinculados a líneas de venta, atribuidos al producto de la línea.
--     No hay doble conteo: un gasto con venta_item_id nunca tiene
--     producto_id ni genera entrada de inventario (CHECK gastos_check).
--
-- Aplicar en BD existentes (dev y prod):
--   psql -U maxan_user -d maxan_erp -f 31_utilidad_productos_servicios.sql
-- ============================================================

CREATE OR REPLACE VIEW inventario.vw_utilidad_productos AS
 SELECT p.id AS producto_id,
    p.codigo,
    p.nombre,
    p.categoria,
    COALESCE(compras.costo_adquisiciones, 0::numeric) AS costo_adquisiciones,
    COALESCE(ventas.ingreso_ventas, 0::numeric) AS ingreso_ventas,
    COALESCE(gastos_extra.otros_costos, 0::numeric) AS otros_costos,
    ((COALESCE(ventas.ingreso_ventas, 0::numeric) - COALESCE(compras.costo_adquisiciones, 0::numeric)) - COALESCE(gastos_extra.otros_costos, 0::numeric)) AS utilidad
   FROM (((inventario.productos p
     LEFT JOIN ( SELECT e.producto_id,
            sum((e.cantidad * e.costo_unitario)) AS costo_adquisiciones
           FROM inventario.entradas e
          GROUP BY e.producto_id) compras ON ((compras.producto_id = p.id)))
     LEFT JOIN ( SELECT vi.producto_id,
            (sum(vi.valor_linea) - COALESCE(sum(nc.valor_linea), 0::numeric)) AS ingreso_ventas
           FROM ((facturacion.ventas_items vi
             JOIN facturacion.ventas v ON ((v.id = vi.venta_id)))
             LEFT JOIN ( SELECT nci.venta_item_id,
                    sum(nci.valor_linea) AS valor_linea
                   FROM (facturacion.notas_credito_venta_items nci
                     JOIN facturacion.notas_credito_venta n ON (((n.id = nci.nota_credito_id) AND ((n.estado)::text = 'aplicada'::text))))
                  WHERE (nci.venta_item_id IS NOT NULL)
                  GROUP BY nci.venta_item_id) nc ON ((nc.venta_item_id = vi.id)))
          WHERE ((vi.producto_id IS NOT NULL) AND ((v.estado)::text <> ALL ((ARRAY['anulada'::character varying, 'rechazada'::character varying])::text[])))
          GROUP BY vi.producto_id) ventas ON ((ventas.producto_id = p.id)))
     LEFT JOIN ( SELECT costo.producto_id,
            sum(costo.valor_total) AS otros_costos
           FROM ( SELECT g.producto_id,
                    g.valor_total
                   FROM gastos.gastos g
                     JOIN inventario.productos gp ON ((gp.id = g.producto_id))
                  WHERE ((g.venta_item_id IS NULL) AND ((((g.clasificacion)::text <> 'Suministros'::text)) OR (NOT gp.inventariable)))
                UNION ALL
                 SELECT vi.producto_id,
                    g.valor_total
                   FROM (gastos.gastos g
                     JOIN facturacion.ventas_items vi ON ((vi.id = g.venta_item_id)))
                  WHERE (vi.producto_id IS NOT NULL)) costo
          GROUP BY costo.producto_id) gastos_extra ON ((gastos_extra.producto_id = p.id)))
  ORDER BY p.nombre;
