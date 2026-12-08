-- ============================================================
-- 32_utilidad_retencion_por_linea.sql
-- Corrige facturacion.vw_utilidad_items: la retención en la fuente
-- se descontaba una vez POR LÍNEA.
--
-- Problema detectado:
--   - utilidad = valor_linea - costos - v.valor_retencion_fuente, donde
--     v.valor_retencion_fuente es el valor de TODA la factura. Una factura
--     con N líneas descontaba la retención N veces (ej. AB748: 7 líneas,
--     retención $20.400 → utilidad $687.200 en vez de $809.600).
--
-- Solución:
--   - La retención de la factura se prorratea entre sus líneas según el
--     valor bruto de cada línea (valor_linea / suma de la factura). Si la
--     factura suma 0 se reparte por partes iguales.
--   - El reparto usa sumas acumuladas redondeadas (round(acum) - round(acum
--     anterior)), así la suma de las líneas da EXACTAMENTE la retención de la
--     factura, sin diferencias de centavos.
--   - La columna valor_retencion_fuente ahora es la porción de la línea
--     (antes repetía el total de la factura en cada línea).
--
-- Aplicar en BD existentes (dev y prod):
--   psql -U maxan_user -d maxan_erp -f 32_utilidad_retencion_por_linea.sql
-- ============================================================

CREATE OR REPLACE VIEW facturacion.vw_utilidad_items AS
 SELECT fi.id AS venta_item_id,
    fi.descripcion,
    (fi.valor_linea - COALESCE(nc.valor_linea, (0)::numeric))::numeric(18,2) AS valor_linea,
    fi.producto_id,
    COALESCE(ret.retencion_linea, (0)::numeric) AS valor_retencion_fuente,
    COALESCE(sal.costo_inventario, (0)::numeric) AS costo_inventario,
    COALESCE(gd.costo_directo, (0)::numeric) AS costo_directo,
    ((((fi.valor_linea - COALESCE(nc.valor_linea, (0)::numeric)) - COALESCE(sal.costo_inventario, (0)::numeric)) - COALESCE(gd.costo_directo, (0)::numeric)) - COALESCE(ret.retencion_linea, (0)::numeric)) AS utilidad,
    fi.valor_linea AS valor_linea_bruto,
    COALESCE(nc.valor_linea, (0)::numeric) AS valor_notas_credito
   FROM (((((facturacion.ventas_items fi
     JOIN facturacion.ventas v ON ((v.id = fi.venta_id)))
     LEFT JOIN ( SELECT p.id,
            (CASE WHEN (p.total = (0)::numeric)
                  THEN (round(((p.retencion * (p.n_acum)::numeric) / (p.n)::numeric), 2) - round(((p.retencion * ((p.n_acum - 1))::numeric) / (p.n)::numeric), 2))
                  ELSE (round(((p.retencion * p.acum) / p.total), 2) - round(((p.retencion * (p.acum - p.valor_linea)) / p.total), 2))
             END)::numeric(18,2) AS retencion_linea
           FROM ( SELECT i.id,
                    i.valor_linea,
                    COALESCE(vv.valor_retencion_fuente, (0)::numeric) AS retencion,
                    sum(i.valor_linea) OVER (PARTITION BY i.venta_id) AS total,
                    sum(i.valor_linea) OVER (PARTITION BY i.venta_id ORDER BY i.numero_linea, i.id) AS acum,
                    count(*) OVER (PARTITION BY i.venta_id) AS n,
                    row_number() OVER (PARTITION BY i.venta_id ORDER BY i.numero_linea, i.id) AS n_acum
                   FROM (facturacion.ventas_items i
                     JOIN facturacion.ventas vv ON ((vv.id = i.venta_id)))
                  WHERE (COALESCE(vv.valor_retencion_fuente, (0)::numeric) <> (0)::numeric)) p) ret ON ((ret.id = fi.id)))
     LEFT JOIN ( SELECT salidas.factura_item_id,
            sum(salidas.costo_total) AS costo_inventario
           FROM inventario.salidas
          GROUP BY salidas.factura_item_id) sal ON ((sal.factura_item_id = fi.id)))
     LEFT JOIN ( SELECT gastos.venta_item_id,
            sum(gastos.valor_total) AS costo_directo
           FROM gastos.gastos
          WHERE (gastos.venta_item_id IS NOT NULL)
          GROUP BY gastos.venta_item_id) gd ON ((gd.venta_item_id = fi.id)))
     LEFT JOIN ( SELECT nci.venta_item_id,
            sum(nci.valor_linea) AS valor_linea
           FROM (facturacion.notas_credito_venta_items nci
             JOIN facturacion.notas_credito_venta n ON (((n.id = nci.nota_credito_id) AND ((n.estado)::text = 'aplicada'::text))))
          WHERE (nci.venta_item_id IS NOT NULL)
          GROUP BY nci.venta_item_id) nc ON ((nc.venta_item_id = fi.id)));
