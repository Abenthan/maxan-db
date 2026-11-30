-- ============================================================
-- maxan-db - 29_notas_credito.sql
-- Notas crédito de facturas de compra y de facturación (venta).
--
-- Aplicar sobre una BD existente (dev/producción) DESPUÉS de 28_*.
-- Para instalaciones nuevas, los mismos objetos están en init/.
--
-- Idempotente: se puede ejecutar varias veces sin error.
--
-- Principio: la NC revierte exactamente lo que hizo la factura original.
--   - Compra  -> gastos negativos (el trigger fn_crear_entrada genera
--                entradas negativas de inventario).
--   - Venta   -> reduce cartera e ingreso; NO toca inventario.
--
-- Alcance: solo notas crédito. Sin notas débito, sin NC manuales.
-- ============================================================

SET statement_timeout = 0;
SET lock_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SET check_function_bodies = false;
SET client_min_messages = warning;

-- ------------------------------------------------------------
-- 0. Totales de notas crédito en las facturas padre
-- ------------------------------------------------------------

ALTER TABLE facturacion.ventas
    ADD COLUMN IF NOT EXISTS valor_notas_credito numeric(18,2) NOT NULL DEFAULT 0;

ALTER TABLE compras.facturas_compra
    ADD COLUMN IF NOT EXISTS valor_notas_credito numeric(18,2) NOT NULL DEFAULT 0;

-- Una factura no puede quedar sobre-acreditada.
ALTER TABLE facturacion.ventas DROP CONSTRAINT IF EXISTS ventas_valor_nc_check;
ALTER TABLE facturacion.ventas ADD CONSTRAINT ventas_valor_nc_check
    CHECK (valor_notas_credito <= valor_a_pagar);

ALTER TABLE compras.facturas_compra DROP CONSTRAINT IF EXISTS facturas_compra_valor_nc_check;
ALTER TABLE compras.facturas_compra ADD CONSTRAINT facturas_compra_valor_nc_check
    CHECK (valor_notas_credito <= valor_a_pagar);

-- Estado adicional: factura totalmente acreditada por nota crédito.
ALTER TABLE facturacion.ventas DROP CONSTRAINT IF EXISTS ventas_estado_check;
ALTER TABLE facturacion.ventas ADD CONSTRAINT ventas_estado_check
    CHECK ((estado)::text = ANY (ARRAY[
        'recibida'::character varying,
        'pendiente_pago'::character varying,
        'pagada_parcial'::character varying,
        'pagada'::character varying,
        'anulada'::character varying,
        'rechazada'::character varying,
        'nota_credito_total'::character varying
    ]::text[]));

-- Dev perdió la PK de ventas en algún restore; producción e init/ sí la tienen
-- (con el nombre histórico 'facturas_pkey'). Aseguramos unicidad de id para poder
-- crear FKs nuevas sin romper instalaciones existentes.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM pg_constraint
         WHERE conrelid = 'facturacion.ventas'::regclass
           AND contype IN ('p', 'u')
           AND pg_get_constraintdef(oid) IN ('PRIMARY KEY (id)', 'UNIQUE (id)')
    ) THEN
        -- En dev existe la tabla legacy facturacion.facturas y su índice
        -- facturas_pkey, así que usamos el nombre ventas_pkey para evitar
        -- la colisión de nombres de índice en el schema.
        ALTER TABLE facturacion.ventas ADD CONSTRAINT ventas_pkey PRIMARY KEY (id);
    END IF;
END;
$$;

-- Mismo caso con ventas_items: dev conserva facturacion.factura_items legacy
-- (factura_items_pkey) y ventas_items quedó sin PK.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM pg_constraint
         WHERE conrelid = 'facturacion.ventas_items'::regclass
           AND contype IN ('p', 'u')
           AND pg_get_constraintdef(oid) IN ('PRIMARY KEY (id)', 'UNIQUE (id)')
    ) THEN
        ALTER TABLE facturacion.ventas_items ADD CONSTRAINT ventas_items_pkey PRIMARY KEY (id);
    END IF;
END;
$$;

-- ------------------------------------------------------------
-- 1. compras.notas_credito_compra
-- ------------------------------------------------------------

CREATE SEQUENCE IF NOT EXISTS compras.notas_credito_compra_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE IF NOT EXISTS compras.notas_credito_compra (
    id                   integer NOT NULL DEFAULT nextval('compras.notas_credito_compra_id_seq'::regclass),
    factura_compra_id    integer,
    proveedor_id         integer NOT NULL,
    receptor_id          integer NOT NULL,
    numero               character varying(30) NOT NULL,
    cude                 character varying(100),
    tipo_nota_code       character varying(5) DEFAULT '91'::character varying,
    fecha_emision        date NOT NULL,
    hora_emision         character varying(20),
    moneda               character varying(3) DEFAULT 'COP'::character varying,
    motivo               text,
    response_code        character varying(5),
    response_description text,
    ref_factura_numero   character varying(30),
    ref_factura_cude     character varying(100),
    valor_subtotal       numeric(18,2) DEFAULT 0,
    valor_impuestos      numeric(18,2) DEFAULT 0,
    valor_total          numeric(18,2) NOT NULL,
    estado               character varying(20) NOT NULL DEFAULT 'sin_aplicar'::character varying,
    gastos_generados     integer[] DEFAULT '{}'::integer[] NOT NULL,
    observaciones        text,
    created_at           timestamp without time zone DEFAULT now(),
    updated_at           timestamp without time zone DEFAULT now(),
    CONSTRAINT notas_credito_compra_pkey PRIMARY KEY (id),
    CONSTRAINT notas_credito_compra_cude_key UNIQUE (cude),
    CONSTRAINT notas_credito_compra_estado_check
        CHECK ((estado)::text = ANY (ARRAY['aplicada'::text, 'sin_aplicar'::text, 'anulada'::text]))
);

ALTER TABLE compras.notas_credito_compra
    ADD COLUMN IF NOT EXISTS gastos_generados integer[] DEFAULT '{}'::integer[] NOT NULL;

ALTER SEQUENCE compras.notas_credito_compra_id_seq
    OWNED BY compras.notas_credito_compra.id;

CREATE SEQUENCE IF NOT EXISTS compras.notas_credito_compra_items_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE IF NOT EXISTS compras.notas_credito_compra_items (
    id              integer NOT NULL DEFAULT nextval('compras.notas_credito_compra_items_id_seq'::regclass),
    nota_credito_id integer NOT NULL,
    numero_linea    integer NOT NULL,
    descripcion     text,
    codigo_producto character varying(50),
    cantidad        numeric(18,6) NOT NULL,
    unidad_medida   character varying(10),
    valor_unitario  numeric(18,2) NOT NULL,
    valor_linea     numeric(18,2) NOT NULL,
    producto_id     integer,
    gasto_id        integer,
    CONSTRAINT notas_credito_compra_items_pkey PRIMARY KEY (id),
    CONSTRAINT notas_credito_compra_items_linea_key UNIQUE (nota_credito_id, numero_linea)
);

ALTER SEQUENCE compras.notas_credito_compra_items_id_seq
    OWNED BY compras.notas_credito_compra_items.id;

CREATE SEQUENCE IF NOT EXISTS compras.notas_credito_compra_impuestos_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE IF NOT EXISTS compras.notas_credito_compra_impuestos (
    id              integer NOT NULL DEFAULT nextval('compras.notas_credito_compra_impuestos_id_seq'::regclass),
    nota_credito_id integer NOT NULL,
    tipo_impuesto   character varying(10),
    nombre_impuesto character varying(50),
    porcentaje      numeric(5,2) DEFAULT 0,
    base_gravable   numeric(18,2) DEFAULT 0,
    valor           numeric(18,2) DEFAULT 0,
    CONSTRAINT notas_credito_compra_impuestos_pkey PRIMARY KEY (id)
);

ALTER SEQUENCE compras.notas_credito_compra_impuestos_id_seq
    OWNED BY compras.notas_credito_compra_impuestos.id;

CREATE SEQUENCE IF NOT EXISTS compras.notas_credito_compra_archivos_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE IF NOT EXISTS compras.notas_credito_compra_archivos (
    id              integer NOT NULL DEFAULT nextval('compras.notas_credito_compra_archivos_id_seq'::regclass),
    nota_credito_id integer NOT NULL,
    tipo_archivo    character varying(20) NOT NULL DEFAULT 'xml_nota_credito'::character varying,
    nombre_archivo  character varying(255),
    contenido_xml   text,
    hash_sha256     character varying(64),
    created_at      timestamp without time zone DEFAULT now(),
    CONSTRAINT notas_credito_compra_archivos_pkey PRIMARY KEY (id)
);

ALTER SEQUENCE compras.notas_credito_compra_archivos_id_seq
    OWNED BY compras.notas_credito_compra_archivos.id;

CREATE INDEX IF NOT EXISTS idx_nc_compra_factura
    ON compras.notas_credito_compra (factura_compra_id);
CREATE INDEX IF NOT EXISTS idx_nc_compra_estado
    ON compras.notas_credito_compra (estado);
CREATE INDEX IF NOT EXISTS idx_nc_compra_items_nc
    ON compras.notas_credito_compra_items (nota_credito_id);
CREATE INDEX IF NOT EXISTS idx_nc_compra_items_producto
    ON compras.notas_credito_compra_items (producto_id);
CREATE INDEX IF NOT EXISTS idx_nc_compra_impuestos_nc
    ON compras.notas_credito_compra_impuestos (nota_credito_id);
CREATE INDEX IF NOT EXISTS idx_nc_compra_archivos_nc
    ON compras.notas_credito_compra_archivos (nota_credito_id);

-- FKs locales
ALTER TABLE compras.notas_credito_compra
    DROP CONSTRAINT IF EXISTS notas_credito_compra_factura_compra_id_fkey;
ALTER TABLE compras.notas_credito_compra
    ADD CONSTRAINT notas_credito_compra_factura_compra_id_fkey
    FOREIGN KEY (factura_compra_id) REFERENCES compras.facturas_compra(id) ON DELETE SET NULL;

ALTER TABLE compras.notas_credito_compra_items
    DROP CONSTRAINT IF EXISTS notas_credito_compra_items_nota_credito_id_fkey;
ALTER TABLE compras.notas_credito_compra_items
    ADD CONSTRAINT notas_credito_compra_items_nota_credito_id_fkey
    FOREIGN KEY (nota_credito_id) REFERENCES compras.notas_credito_compra(id) ON DELETE CASCADE;

ALTER TABLE compras.notas_credito_compra_impuestos
    DROP CONSTRAINT IF EXISTS notas_credito_compra_impuestos_nota_credito_id_fkey;
ALTER TABLE compras.notas_credito_compra_impuestos
    ADD CONSTRAINT notas_credito_compra_impuestos_nota_credito_id_fkey
    FOREIGN KEY (nota_credito_id) REFERENCES compras.notas_credito_compra(id) ON DELETE CASCADE;

ALTER TABLE compras.notas_credito_compra_archivos
    DROP CONSTRAINT IF EXISTS notas_credito_compra_archivos_nota_credito_id_fkey;
ALTER TABLE compras.notas_credito_compra_archivos
    ADD CONSTRAINT notas_credito_compra_archivos_nota_credito_id_fkey
    FOREIGN KEY (nota_credito_id) REFERENCES compras.notas_credito_compra(id) ON DELETE CASCADE;

-- FKs cross-schema
ALTER TABLE compras.notas_credito_compra
    DROP CONSTRAINT IF EXISTS notas_credito_compra_proveedor_id_fkey;
ALTER TABLE compras.notas_credito_compra
    ADD CONSTRAINT notas_credito_compra_proveedor_id_fkey
    FOREIGN KEY (proveedor_id) REFERENCES generales.terceros(id);

ALTER TABLE compras.notas_credito_compra
    DROP CONSTRAINT IF EXISTS notas_credito_compra_receptor_id_fkey;
ALTER TABLE compras.notas_credito_compra
    ADD CONSTRAINT notas_credito_compra_receptor_id_fkey
    FOREIGN KEY (receptor_id) REFERENCES generales.terceros(id);

ALTER TABLE compras.notas_credito_compra_items
    DROP CONSTRAINT IF EXISTS notas_credito_compra_items_producto_id_fkey;
ALTER TABLE compras.notas_credito_compra_items
    ADD CONSTRAINT notas_credito_compra_items_producto_id_fkey
    FOREIGN KEY (producto_id) REFERENCES inventario.productos(id);

ALTER TABLE compras.notas_credito_compra_items
    DROP CONSTRAINT IF EXISTS notas_credito_compra_items_gasto_id_fkey;
ALTER TABLE compras.notas_credito_compra_items
    ADD CONSTRAINT notas_credito_compra_items_gasto_id_fkey
    FOREIGN KEY (gasto_id) REFERENCES gastos.gastos(id) ON DELETE SET NULL;

-- ------------------------------------------------------------
-- 2. facturacion.notas_credito_venta
-- ------------------------------------------------------------

CREATE SEQUENCE IF NOT EXISTS facturacion.notas_credito_venta_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE IF NOT EXISTS facturacion.notas_credito_venta (
    id                   integer NOT NULL DEFAULT nextval('facturacion.notas_credito_venta_id_seq'::regclass),
    venta_id             integer,
    emisor_id            integer NOT NULL,
    receptor_id          integer NOT NULL,
    numero               character varying(30) NOT NULL,
    cude                 character varying(100),
    tipo_nota_code       character varying(5) DEFAULT '91'::character varying,
    fecha_emision        date NOT NULL,
    hora_emision         character varying(20),
    moneda               character varying(3) DEFAULT 'COP'::character varying,
    motivo               text,
    response_code        character varying(5),
    response_description text,
    ref_factura_numero   character varying(30),
    ref_factura_cude     character varying(100),
    valor_subtotal       numeric(18,2) DEFAULT 0,
    valor_impuestos      numeric(18,2) DEFAULT 0,
    valor_total          numeric(18,2) NOT NULL,
    estado               character varying(20) NOT NULL DEFAULT 'sin_aplicar'::character varying,
    observaciones        text,
    created_at           timestamp without time zone DEFAULT now(),
    updated_at           timestamp without time zone DEFAULT now(),
    CONSTRAINT notas_credito_venta_pkey PRIMARY KEY (id),
    CONSTRAINT notas_credito_venta_cude_key UNIQUE (cude),
    CONSTRAINT notas_credito_venta_estado_check
        CHECK ((estado)::text = ANY (ARRAY['aplicada'::text, 'sin_aplicar'::text, 'anulada'::text]))
);

ALTER SEQUENCE facturacion.notas_credito_venta_id_seq
    OWNED BY facturacion.notas_credito_venta.id;

CREATE SEQUENCE IF NOT EXISTS facturacion.notas_credito_venta_items_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE IF NOT EXISTS facturacion.notas_credito_venta_items (
    id              integer NOT NULL DEFAULT nextval('facturacion.notas_credito_venta_items_id_seq'::regclass),
    nota_credito_id integer NOT NULL,
    venta_item_id   integer,
    numero_linea    integer NOT NULL,
    descripcion     text,
    codigo_producto character varying(50),
    cantidad        numeric(18,6) NOT NULL,
    unidad_medida   character varying(10),
    valor_unitario  numeric(18,2) NOT NULL,
    valor_linea     numeric(18,2) NOT NULL,
    producto_id     integer,
    CONSTRAINT notas_credito_venta_items_pkey PRIMARY KEY (id),
    CONSTRAINT notas_credito_venta_items_linea_key UNIQUE (nota_credito_id, numero_linea)
);

ALTER SEQUENCE facturacion.notas_credito_venta_items_id_seq
    OWNED BY facturacion.notas_credito_venta_items.id;

CREATE SEQUENCE IF NOT EXISTS facturacion.notas_credito_venta_impuestos_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE IF NOT EXISTS facturacion.notas_credito_venta_impuestos (
    id              integer NOT NULL DEFAULT nextval('facturacion.notas_credito_venta_impuestos_id_seq'::regclass),
    nota_credito_id integer NOT NULL,
    tipo_impuesto   character varying(10),
    nombre_impuesto character varying(50),
    porcentaje      numeric(5,2) DEFAULT 0,
    base_gravable   numeric(18,2) DEFAULT 0,
    valor           numeric(18,2) DEFAULT 0,
    CONSTRAINT notas_credito_venta_impuestos_pkey PRIMARY KEY (id)
);

ALTER SEQUENCE facturacion.notas_credito_venta_impuestos_id_seq
    OWNED BY facturacion.notas_credito_venta_impuestos.id;

CREATE SEQUENCE IF NOT EXISTS facturacion.notas_credito_venta_archivos_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE IF NOT EXISTS facturacion.notas_credito_venta_archivos (
    id              integer NOT NULL DEFAULT nextval('facturacion.notas_credito_venta_archivos_id_seq'::regclass),
    nota_credito_id integer NOT NULL,
    tipo_archivo    character varying(20) NOT NULL DEFAULT 'xml_nota_credito'::character varying,
    nombre_archivo  character varying(255),
    contenido_xml   text,
    hash_sha256     character varying(64),
    created_at      timestamp without time zone DEFAULT now(),
    CONSTRAINT notas_credito_venta_archivos_pkey PRIMARY KEY (id)
);

ALTER SEQUENCE facturacion.notas_credito_venta_archivos_id_seq
    OWNED BY facturacion.notas_credito_venta_archivos.id;

CREATE INDEX IF NOT EXISTS idx_nc_venta_factura
    ON facturacion.notas_credito_venta (venta_id);
CREATE INDEX IF NOT EXISTS idx_nc_venta_estado
    ON facturacion.notas_credito_venta (estado);
CREATE INDEX IF NOT EXISTS idx_nc_venta_items_nc
    ON facturacion.notas_credito_venta_items (nota_credito_id);
CREATE INDEX IF NOT EXISTS idx_nc_venta_items_venta_item
    ON facturacion.notas_credito_venta_items (venta_item_id);
CREATE INDEX IF NOT EXISTS idx_nc_venta_items_producto
    ON facturacion.notas_credito_venta_items (producto_id);
CREATE INDEX IF NOT EXISTS idx_nc_venta_impuestos_nc
    ON facturacion.notas_credito_venta_impuestos (nota_credito_id);
CREATE INDEX IF NOT EXISTS idx_nc_venta_archivos_nc
    ON facturacion.notas_credito_venta_archivos (nota_credito_id);

-- FKs locales
ALTER TABLE facturacion.notas_credito_venta
    DROP CONSTRAINT IF EXISTS notas_credito_venta_venta_id_fkey;
ALTER TABLE facturacion.notas_credito_venta
    ADD CONSTRAINT notas_credito_venta_venta_id_fkey
    FOREIGN KEY (venta_id) REFERENCES facturacion.ventas(id) ON DELETE SET NULL;

ALTER TABLE facturacion.notas_credito_venta_items
    DROP CONSTRAINT IF EXISTS notas_credito_venta_items_nota_credito_id_fkey;
ALTER TABLE facturacion.notas_credito_venta_items
    ADD CONSTRAINT notas_credito_venta_items_nota_credito_id_fkey
    FOREIGN KEY (nota_credito_id) REFERENCES facturacion.notas_credito_venta(id) ON DELETE CASCADE;

ALTER TABLE facturacion.notas_credito_venta_items
    DROP CONSTRAINT IF EXISTS notas_credito_venta_items_venta_item_id_fkey;
ALTER TABLE facturacion.notas_credito_venta_items
    ADD CONSTRAINT notas_credito_venta_items_venta_item_id_fkey
    FOREIGN KEY (venta_item_id) REFERENCES facturacion.ventas_items(id) ON DELETE SET NULL;

ALTER TABLE facturacion.notas_credito_venta_impuestos
    DROP CONSTRAINT IF EXISTS notas_credito_venta_impuestos_nota_credito_id_fkey;
ALTER TABLE facturacion.notas_credito_venta_impuestos
    ADD CONSTRAINT notas_credito_venta_impuestos_nota_credito_id_fkey
    FOREIGN KEY (nota_credito_id) REFERENCES facturacion.notas_credito_venta(id) ON DELETE CASCADE;

ALTER TABLE facturacion.notas_credito_venta_archivos
    DROP CONSTRAINT IF EXISTS notas_credito_venta_archivos_nota_credito_id_fkey;
ALTER TABLE facturacion.notas_credito_venta_archivos
    ADD CONSTRAINT notas_credito_venta_archivos_nota_credito_id_fkey
    FOREIGN KEY (nota_credito_id) REFERENCES facturacion.notas_credito_venta(id) ON DELETE CASCADE;

-- FKs cross-schema
ALTER TABLE facturacion.notas_credito_venta
    DROP CONSTRAINT IF EXISTS notas_credito_venta_emisor_id_fkey;
ALTER TABLE facturacion.notas_credito_venta
    ADD CONSTRAINT notas_credito_venta_emisor_id_fkey
    FOREIGN KEY (emisor_id) REFERENCES generales.terceros(id);

ALTER TABLE facturacion.notas_credito_venta
    DROP CONSTRAINT IF EXISTS notas_credito_venta_receptor_id_fkey;
ALTER TABLE facturacion.notas_credito_venta
    ADD CONSTRAINT notas_credito_venta_receptor_id_fkey
    FOREIGN KEY (receptor_id) REFERENCES generales.terceros(id);

ALTER TABLE facturacion.notas_credito_venta_items
    DROP CONSTRAINT IF EXISTS notas_credito_venta_items_producto_id_fkey;
ALTER TABLE facturacion.notas_credito_venta_items
    ADD CONSTRAINT notas_credito_venta_items_producto_id_fkey
    FOREIGN KEY (producto_id) REFERENCES inventario.productos(id);

-- ------------------------------------------------------------
-- 3. Recálculo del saldo de cartera (con notas crédito)
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION cartera.fn_recalcular_saldo(p_venta_id integer)
RETURNS void
LANGUAGE plpgsql
AS $$
DECLARE
    v_valor      numeric(18,2);
    v_nc         numeric(18,2);
    v_pagado     numeric(18,2);
    v_retencion  numeric(18,2);
    v_neto       numeric(18,2);
BEGIN
    SELECT v.valor_a_pagar,
           COALESCE(v.valor_notas_credito, 0),
           COALESCE(v.valor_retencion_fuente, 0)
      INTO v_valor, v_nc, v_retencion
      FROM facturacion.ventas v
     WHERE v.id = p_venta_id;

    IF NOT FOUND THEN
        RETURN;
    END IF;

    SELECT COALESCE(SUM(pa.valor_aplicado), 0)
      INTO v_pagado
      FROM cartera.pago_aplicaciones pa
     WHERE pa.venta_id = p_venta_id;

    v_neto := v_valor - v_nc;

    UPDATE facturacion.ventas
       SET saldo_pendiente = GREATEST(v_neto - v_pagado - v_retencion, 0),
           estado = CASE
               WHEN v_nc > 0 AND v_neto <= 0 THEN 'nota_credito_total'
               WHEN v_pagado + v_retencion >= v_neto THEN 'pagada'
               WHEN v_pagado > 0 THEN 'pagada_parcial'
               ELSE 'pendiente_pago'
           END
     WHERE id = p_venta_id
       AND estado NOT IN ('anulada', 'rechazada');
END;
$$;

-- El trigger de pago_aplicaciones pasa a delegar en la función anterior.
CREATE OR REPLACE FUNCTION cartera.fn_actualizar_saldo()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM cartera.fn_recalcular_saldo(COALESCE(NEW.venta_id, OLD.venta_id));
    RETURN COALESCE(NEW, OLD);
END;
$$;

-- ------------------------------------------------------------
-- 4. Triggers de totales por nota crédito
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION compras.fn_recalcular_total_nc()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_ids integer[] := '{}';
BEGIN
    IF TG_OP <> 'DELETE' AND NEW.factura_compra_id IS NOT NULL THEN
        v_ids := array_append(v_ids, NEW.factura_compra_id);
    END IF;
    IF TG_OP <> 'INSERT' AND OLD.factura_compra_id IS NOT NULL THEN
        v_ids := array_append(v_ids, OLD.factura_compra_id);
    END IF;

    UPDATE compras.facturas_compra f
       SET valor_notas_credito = (
               SELECT COALESCE(SUM(nc.valor_total), 0)
                 FROM compras.notas_credito_compra nc
                WHERE nc.factura_compra_id = f.id
                  AND nc.estado = 'aplicada'
           )
     WHERE f.id = ANY (v_ids);

    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION facturacion.fn_recalcular_total_nc()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_ids integer[] := '{}';
    v_id  integer;
BEGIN
    IF TG_OP <> 'DELETE' AND NEW.venta_id IS NOT NULL THEN
        v_ids := array_append(v_ids, NEW.venta_id);
    END IF;
    IF TG_OP <> 'INSERT' AND OLD.venta_id IS NOT NULL THEN
        v_ids := array_append(v_ids, OLD.venta_id);
    END IF;

    UPDATE facturacion.ventas v
       SET valor_notas_credito = (
               SELECT COALESCE(SUM(nc.valor_total), 0)
                 FROM facturacion.notas_credito_venta nc
                WHERE nc.venta_id = v.id
                  AND nc.estado = 'aplicada'
           )
     WHERE v.id = ANY (v_ids);

    FOREACH v_id IN ARRAY v_ids LOOP
        PERFORM cartera.fn_recalcular_saldo(v_id);
    END LOOP;

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_nc_compra_total ON compras.notas_credito_compra;
CREATE TRIGGER trg_nc_compra_total
    AFTER INSERT OR UPDATE OR DELETE ON compras.notas_credito_compra
    FOR EACH ROW EXECUTE FUNCTION compras.fn_recalcular_total_nc();

DROP TRIGGER IF EXISTS trg_nc_compra_updated_at ON compras.notas_credito_compra;
CREATE TRIGGER trg_nc_compra_updated_at
    BEFORE UPDATE ON compras.notas_credito_compra
    FOR EACH ROW EXECUTE FUNCTION facturacion.fn_set_updated_at();

DROP TRIGGER IF EXISTS trg_nc_venta_total ON facturacion.notas_credito_venta;
CREATE TRIGGER trg_nc_venta_total
    AFTER INSERT OR UPDATE OR DELETE ON facturacion.notas_credito_venta
    FOR EACH ROW EXECUTE FUNCTION facturacion.fn_recalcular_total_nc();

DROP TRIGGER IF EXISTS trg_nc_venta_updated_at ON facturacion.notas_credito_venta;
CREATE TRIGGER trg_nc_venta_updated_at
    BEFORE UPDATE ON facturacion.notas_credito_venta
    FOR EACH ROW EXECUTE FUNCTION facturacion.fn_set_updated_at();

-- ------------------------------------------------------------
-- 5. Vistas con montos netos
-- ------------------------------------------------------------

CREATE OR REPLACE VIEW facturacion.vw_facturas_resumen AS
 SELECT v.id,
    v.numero_completo,
    v.cufe,
    v.fecha_emision,
    v.fecha_vencimiento,
    e.razon_social AS emisor,
    e.numero_documento AS nit_emisor,
    r.razon_social AS receptor,
    r.numero_documento AS nit_receptor,
    v.valor_a_pagar,
    v.estado,
    v.codigo_respuesta_dian,
    v.estado_validacion_dian,
    v.observaciones,
    COALESCE(v.valor_notas_credito, 0::numeric) AS valor_notas_credito,
    (v.valor_a_pagar - COALESCE(v.valor_notas_credito, 0::numeric)) AS valor_neto
   FROM ((facturacion.ventas v
     JOIN generales.terceros e ON ((e.id = v.emisor_id)))
     JOIN generales.terceros r ON ((r.id = v.receptor_id)));

CREATE OR REPLACE VIEW facturacion.vw_utilidad_items AS
 SELECT fi.id AS venta_item_id,
    fi.descripcion,
    (fi.valor_linea - COALESCE(nc.valor_linea, 0::numeric))::numeric(18,2) AS valor_linea,
    fi.producto_id,
    COALESCE(v.valor_retencion_fuente, 0::numeric) AS valor_retencion_fuente,
    COALESCE(sal.costo_inventario, 0::numeric) AS costo_inventario,
    COALESCE(gd.costo_directo, 0::numeric) AS costo_directo,
    ((((fi.valor_linea - COALESCE(nc.valor_linea, 0::numeric)) - COALESCE(sal.costo_inventario, 0::numeric)) - COALESCE(gd.costo_directo, 0::numeric)) - COALESCE(v.valor_retencion_fuente, 0::numeric)) AS utilidad,
    fi.valor_linea AS valor_linea_bruto,
    COALESCE(nc.valor_linea, 0::numeric) AS valor_notas_credito
   FROM ((((facturacion.ventas_items fi
     JOIN facturacion.ventas v ON ((v.id = fi.venta_id)))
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
     LEFT JOIN ( SELECT s.producto_id,
            (sum(vi.valor_linea) - COALESCE(sum(nc.valor_linea), 0::numeric)) AS ingreso_ventas
           FROM ((inventario.salidas s
             JOIN facturacion.ventas_items vi ON ((vi.id = s.factura_item_id)))
             LEFT JOIN ( SELECT nci.venta_item_id,
                    sum(nci.valor_linea) AS valor_linea
                   FROM (facturacion.notas_credito_venta_items nci
                     JOIN facturacion.notas_credito_venta n ON (((n.id = nci.nota_credito_id) AND ((n.estado)::text = 'aplicada'::text))))
                  GROUP BY nci.venta_item_id) nc ON ((nc.venta_item_id = vi.id)))
          GROUP BY s.producto_id) ventas ON ((ventas.producto_id = p.id)))
     LEFT JOIN ( SELECT g.producto_id,
            sum(g.valor_total) AS otros_costos
           FROM gastos.gastos g
          WHERE ((g.producto_id IS NOT NULL) AND (g.venta_item_id IS NULL) AND ((g.clasificacion)::text <> 'Suministros'::text))
          GROUP BY g.producto_id) gastos_extra ON ((gastos_extra.producto_id = p.id)))
  ORDER BY p.nombre;

CREATE OR REPLACE VIEW cartera.vw_cartera_activa AS
 SELECT v.id AS venta_id,
    v.numero_completo,
    v.fecha_emision,
    v.fecha_vencimiento,
    v.fecha_vencimiento_pago,
    v.valor_a_pagar,
    v.valor_retencion_fuente,
    ((v.valor_a_pagar - COALESCE(v.valor_notas_credito, 0::numeric)) - COALESCE(v.saldo_pendiente, 0::numeric)) AS total_pagado,
    COALESCE(v.saldo_pendiente, v.valor_a_pagar) AS saldo_pendiente,
    t.id AS cliente_id,
    t.razon_social AS cliente,
    t.numero_documento AS nit_cliente,
    v.estado,
        CASE
            WHEN ((COALESCE(v.valor_notas_credito, 0::numeric) > 0::numeric) AND ((v.valor_a_pagar - COALESCE(v.valor_notas_credito, 0::numeric)) <= 0::numeric)) THEN 'Nota crédito'::text
            WHEN (COALESCE(v.saldo_pendiente, v.valor_a_pagar) <= 0::numeric) THEN 'Pagada'::text
            WHEN (v.fecha_vencimiento_pago IS NULL) THEN 'Sin vencimiento'::text
            WHEN (CURRENT_DATE > v.fecha_vencimiento_pago) THEN 'Vencida'::text
            ELSE 'Al día'::text
        END AS estado_cartera,
        CASE
            WHEN ((COALESCE(v.valor_notas_credito, 0::numeric) > 0::numeric) AND ((v.valor_a_pagar - COALESCE(v.valor_notas_credito, 0::numeric)) <= 0::numeric)) THEN 0
            WHEN (COALESCE(v.saldo_pendiente, v.valor_a_pagar) <= 0::numeric) THEN 0
            WHEN (v.fecha_vencimiento_pago IS NULL) THEN 0
            WHEN (CURRENT_DATE <= v.fecha_vencimiento_pago) THEN 0
            WHEN ((CURRENT_DATE - v.fecha_vencimiento_pago) <= 30) THEN 30
            WHEN ((CURRENT_DATE - v.fecha_vencimiento_pago) <= 60) THEN 60
            WHEN ((CURRENT_DATE - v.fecha_vencimiento_pago) <= 90) THEN 90
            ELSE 999
        END AS dias_vencida,
    COALESCE(v.valor_notas_credito, 0::numeric) AS valor_notas_credito,
    (v.valor_a_pagar - COALESCE(v.valor_notas_credito, 0::numeric)) AS valor_neto
   FROM (facturacion.ventas v
     JOIN generales.terceros t ON ((t.id = v.receptor_id)))
  WHERE ((v.estado)::text <> ALL ((ARRAY['anulada'::character varying, 'rechazada'::character varying])::text[]))
  ORDER BY v.fecha_vencimiento_pago, v.fecha_emision DESC;

CREATE OR REPLACE VIEW cartera.vw_pago_detalle AS
 SELECT pa.id AS aplicacion_id,
    pa.pago_id,
    pa.venta_id,
    pa.valor_aplicado,
    pa.created_at AS fecha_aplicacion,
    v.numero_completo AS factura_numero,
    v.fecha_emision AS factura_fecha,
    (v.valor_a_pagar - COALESCE(v.valor_notas_credito, 0::numeric))::numeric(18,2) AS factura_valor,
    v.valor_a_pagar AS factura_valor_bruto,
    COALESCE(v.valor_notas_credito, 0::numeric) AS factura_notas_credito
   FROM (cartera.pago_aplicaciones pa
     JOIN facturacion.ventas v ON ((v.id = pa.venta_id)));

-- ------------------------------------------------------------
-- 6. Permisos
-- ------------------------------------------------------------

INSERT INTO usuarios.permisos (id, codigo, nombre, descripcion, modulo)
VALUES
    (520, 'notas_credito.ver', 'Ver notas crédito',
     'Consultar notas crédito de compra y de venta', 'Notas crédito'),
    (521, 'notas_credito.gestionar', 'Gestionar notas crédito',
     'Registrar, vincular y anular notas crédito', 'Notas crédito')
ON CONFLICT (codigo) DO NOTHING;

INSERT INTO usuarios.roles_permisos (rol_id, permiso_id)
SELECT r.id, p.id
  FROM usuarios.roles r
  JOIN usuarios.permisos p
    ON p.codigo IN ('notas_credito.ver', 'notas_credito.gestionar')
 WHERE (
         (p.codigo = 'notas_credito.ver' AND r.nombre IN ('Administrador', 'Operador', 'Consultor'))
      OR (p.codigo = 'notas_credito.gestionar' AND r.nombre IN ('Administrador', 'Operador'))
       )
   AND NOT EXISTS (
         SELECT 1
           FROM usuarios.roles_permisos rp
          WHERE rp.rol_id = r.id
            AND rp.permiso_id = p.id
       );
