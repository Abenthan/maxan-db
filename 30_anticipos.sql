-- ============================================================
-- maxan-db - 30_anticipos.sql
-- Anticipos (saldos a favor) de clientes.
--
-- Un anticipo es un cobro recibido que todavía no se ha aplicado a
-- facturas. Se modela sobre cartera.pagos (es_anticipo = true) para
-- reutilizar el ledger y los triggers de saldo existentes:
--
--   disponible = valor_total - SUM(pago_aplicaciones.valor_aplicado)
--
-- Aplicar sobre una BD existente (dev/producción) DESPUÉS de 29_*.
-- Para instalaciones nuevas, los mismos objetos están en init/.
--
-- Idempotente: se puede ejecutar varias veces sin error.
-- ============================================================

SET statement_timeout = 0;
SET lock_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SET check_function_bodies = false;
SET client_min_messages = warning;

-- ------------------------------------------------------------
-- 0. Marca de anticipo en cartera.pagos
-- ------------------------------------------------------------

ALTER TABLE cartera.pagos
    ADD COLUMN IF NOT EXISTS es_anticipo boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN cartera.pagos.es_anticipo IS
    'true = cobro recibido sin aplicar a facturas (anticipo / saldo a favor)';

CREATE INDEX IF NOT EXISTS idx_pagos_anticipos
    ON cartera.pagos USING btree (cliente_id, fecha_pago)
    WHERE (es_anticipo AND NOT anulado);

-- ------------------------------------------------------------
-- 1. cartera.vw_pagos_resumen (+ es_anticipo)
--    Se conserva el orden de columnas existente y se agrega la
--    nueva al final para que CREATE OR REPLACE sea válido.
-- ------------------------------------------------------------

CREATE OR REPLACE VIEW cartera.vw_pagos_resumen AS
 SELECT p.id,
    p.fecha_pago,
    p.valor_total,
    p.referencia,
    p.anulado,
    mp.nombre AS medio_pago,
    t.id AS cliente_id,
    t.razon_social AS cliente,
    t.numero_documento AS nit_cliente,
    COALESCE(pa.facturas_aplicadas, (0)::bigint) AS facturas_aplicadas,
    COALESCE(pa.total_aplicado, (0)::numeric) AS total_aplicado,
        CASE
            WHEN (COALESCE(pa.total_aplicado, (0)::numeric) < p.valor_total) THEN (p.valor_total - COALESCE(pa.total_aplicado, (0)::numeric))
            ELSE (0)::numeric
        END AS sin_aplicar,
    p.es_anticipo
   FROM (((cartera.pagos p
     JOIN generales.terceros t ON ((t.id = p.cliente_id)))
     LEFT JOIN cartera.medios_pago mp ON ((mp.id = p.medio_pago_id)))
     LEFT JOIN ( SELECT pago_aplicaciones.pago_id,
            count(*) AS facturas_aplicadas,
            sum(pago_aplicaciones.valor_aplicado) AS total_aplicado
           FROM cartera.pago_aplicaciones
          GROUP BY pago_aplicaciones.pago_id) pa ON ((pa.pago_id = p.id)))
  ORDER BY p.fecha_pago DESC, p.id DESC;

-- ------------------------------------------------------------
-- 2. cartera.vw_anticipos
-- ------------------------------------------------------------

CREATE OR REPLACE VIEW cartera.vw_anticipos AS
 SELECT p.id,
    p.fecha_pago,
    p.valor_total,
    p.referencia,
    p.observaciones,
    p.anulado,
    p.medio_pago_id,
    mp.nombre AS medio_pago,
    t.id AS cliente_id,
    t.razon_social AS cliente,
    t.numero_documento AS nit_cliente,
    COALESCE(pa.facturas_aplicadas, (0)::bigint) AS facturas_aplicadas,
    COALESCE(pa.total_aplicado, (0)::numeric) AS total_aplicado,
        CASE
            WHEN p.anulado THEN (0)::numeric
            ELSE (p.valor_total - COALESCE(pa.total_aplicado, (0)::numeric))
        END AS disponible,
        CASE
            WHEN p.anulado THEN 'Anulado'::text
            WHEN COALESCE(pa.total_aplicado, (0)::numeric) <= (0)::numeric THEN 'Disponible'::text
            WHEN COALESCE(pa.total_aplicado, (0)::numeric) < p.valor_total THEN 'Parcial'::text
            ELSE 'Aplicado'::text
        END AS estado
   FROM (((cartera.pagos p
     JOIN generales.terceros t ON ((t.id = p.cliente_id)))
     LEFT JOIN cartera.medios_pago mp ON ((mp.id = p.medio_pago_id)))
     LEFT JOIN ( SELECT pago_aplicaciones.pago_id,
            count(*) AS facturas_aplicadas,
            sum(pago_aplicaciones.valor_aplicado) AS total_aplicado
           FROM cartera.pago_aplicaciones
          GROUP BY pago_aplicaciones.pago_id) pa ON ((pa.pago_id = p.id)))
  WHERE p.es_anticipo;

-- ------------------------------------------------------------
-- 3. cartera.vw_anticipos_cliente
-- ------------------------------------------------------------

CREATE OR REPLACE VIEW cartera.vw_anticipos_cliente AS
 SELECT cliente_id,
    cliente,
    nit_cliente,
    COALESCE(sum(disponible), (0)::numeric) AS total_disponible,
    count(*) FILTER (WHERE (disponible > (0)::numeric)) AS anticipos_disponibles,
    max(fecha_pago) AS ultimo_anticipo
   FROM cartera.vw_anticipos
  WHERE (NOT anulado)
  GROUP BY cliente_id, cliente, nit_cliente;
