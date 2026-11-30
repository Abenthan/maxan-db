-- ============================================================
-- maxan-db - 03_compras.sql (generado por tools/build_init.ps1)
-- Objetos locales del schema 'compras': tablas, secuencias,
-- defaults, constraints locales, indices, triggers y FKs locales.
-- Las FKs que apuntan a otro schema viven en 99_fk_cross.sql
-- y las vistas en 90_vistas.sql.
-- ============================================================

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

SET default_tablespace = '';

SET default_table_access_method = heap;
CREATE SCHEMA IF NOT EXISTS compras;

CREATE TABLE compras.facturas_compra (
    id integer NOT NULL,
    tipo_documento_compra character varying(20) DEFAULT 'factura_electronica'::character varying NOT NULL,
    codigo_unico_documento character varying(100),
    numero_completo character varying(30) NOT NULL,
    fecha_emision date NOT NULL,
    fecha_recepcion date DEFAULT CURRENT_DATE,
    moneda character varying(3) DEFAULT 'COP'::character varying,
    valor_subtotal numeric(18,2) DEFAULT 0,
    valor_total_impuestos numeric(18,2) DEFAULT 0,
    valor_iva numeric(18,2) DEFAULT 0,
    valor_a_pagar numeric(18,2) NOT NULL,
    proveedor_id integer NOT NULL,
    receptor_id integer NOT NULL,
    estado character varying(20) DEFAULT 'recibida'::character varying,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    valor_notas_credito numeric(18,2) DEFAULT 0 NOT NULL,
    CONSTRAINT facturas_compra_estado_check CHECK (((estado)::text = ANY (ARRAY[('recibida'::character varying)::text, ('pendiente_pago'::character varying)::text, ('pagada_parcial'::character varying)::text, ('pagada'::character varying)::text, ('anulada'::character varying)::text, ('rechazada'::character varying)::text]))),
    CONSTRAINT facturas_compra_tipo_documento_compra_check CHECK (((tipo_documento_compra)::text = ANY (ARRAY[('factura_electronica'::character varying)::text, ('documento_soporte'::character varying)::text]))),
    CONSTRAINT facturas_compra_valor_nc_check CHECK ((valor_notas_credito <= valor_a_pagar))
);
CREATE TABLE compras.facturas_compra_archivos (
    id integer NOT NULL,
    factura_compra_id integer NOT NULL,
    tipo_archivo character varying(20) NOT NULL,
    nombre_archivo character varying(255),
    ruta_archivo character varying(500),
    contenido_xml text,
    hash_sha256 character varying(64),
    created_at timestamp without time zone DEFAULT now(),
    CONSTRAINT facturas_compra_archivos_tipo_archivo_check CHECK (((tipo_archivo)::text = ANY (ARRAY[('xml_invoice'::character varying)::text, ('pdf'::character varying)::text, ('otro'::character varying)::text])))
);
CREATE SEQUENCE compras.facturas_compra_archivos_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;
ALTER SEQUENCE compras.facturas_compra_archivos_id_seq OWNED BY compras.facturas_compra_archivos.id;
CREATE SEQUENCE compras.facturas_compra_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;
ALTER SEQUENCE compras.facturas_compra_id_seq OWNED BY compras.facturas_compra.id;
ALTER TABLE ONLY compras.facturas_compra ALTER COLUMN id SET DEFAULT nextval('compras.facturas_compra_id_seq'::regclass);
ALTER TABLE ONLY compras.facturas_compra_archivos ALTER COLUMN id SET DEFAULT nextval('compras.facturas_compra_archivos_id_seq'::regclass);
ALTER TABLE ONLY compras.facturas_compra_archivos
    ADD CONSTRAINT facturas_compra_archivos_pkey PRIMARY KEY (id);
ALTER TABLE ONLY compras.facturas_compra
    ADD CONSTRAINT facturas_compra_codigo_unico_documento_key UNIQUE (codigo_unico_documento);
ALTER TABLE ONLY compras.facturas_compra
    ADD CONSTRAINT facturas_compra_pkey PRIMARY KEY (id);
CREATE TRIGGER trg_facturas_compra_updated_at BEFORE UPDATE ON compras.facturas_compra FOR EACH ROW EXECUTE FUNCTION facturacion.fn_set_updated_at();
ALTER TABLE ONLY compras.facturas_compra_archivos
    ADD CONSTRAINT facturas_compra_archivos_factura_compra_id_fkey FOREIGN KEY (factura_compra_id) REFERENCES compras.facturas_compra(id) ON DELETE CASCADE;

-- ============================================================
-- Notas crédito de compra (migración 29_notas_credito.sql)
-- ============================================================

CREATE SEQUENCE compras.notas_credito_compra_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE compras.notas_credito_compra (
    id integer NOT NULL DEFAULT nextval('compras.notas_credito_compra_id_seq'::regclass),
    factura_compra_id integer,
    proveedor_id integer NOT NULL,
    receptor_id integer NOT NULL,
    numero character varying(30) NOT NULL,
    cude character varying(100),
    tipo_nota_code character varying(5) DEFAULT '91'::character varying,
    fecha_emision date NOT NULL,
    hora_emision character varying(20),
    moneda character varying(3) DEFAULT 'COP'::character varying,
    motivo text,
    response_code character varying(5),
    response_description text,
    ref_factura_numero character varying(30),
    ref_factura_cude character varying(100),
    valor_subtotal numeric(18,2) DEFAULT 0,
    valor_impuestos numeric(18,2) DEFAULT 0,
    valor_total numeric(18,2) NOT NULL,
    estado character varying(20) DEFAULT 'sin_aplicar'::character varying NOT NULL,
    gastos_generados integer[] DEFAULT '{}'::integer[] NOT NULL,
    observaciones text,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    CONSTRAINT notas_credito_compra_pkey PRIMARY KEY (id),
    CONSTRAINT notas_credito_compra_cude_key UNIQUE (cude),
    CONSTRAINT notas_credito_compra_estado_check CHECK (((estado)::text = ANY (ARRAY[('aplicada'::character varying)::text, ('sin_aplicar'::character varying)::text, ('anulada'::character varying)::text])))
);
ALTER SEQUENCE compras.notas_credito_compra_id_seq OWNED BY compras.notas_credito_compra.id;

CREATE SEQUENCE compras.notas_credito_compra_items_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE compras.notas_credito_compra_items (
    id integer NOT NULL DEFAULT nextval('compras.notas_credito_compra_items_id_seq'::regclass),
    nota_credito_id integer NOT NULL,
    numero_linea integer NOT NULL,
    descripcion text,
    codigo_producto character varying(50),
    cantidad numeric(18,6) NOT NULL,
    unidad_medida character varying(10),
    valor_unitario numeric(18,2) NOT NULL,
    valor_linea numeric(18,2) NOT NULL,
    producto_id integer,
    gasto_id integer,
    CONSTRAINT notas_credito_compra_items_pkey PRIMARY KEY (id),
    CONSTRAINT notas_credito_compra_items_linea_key UNIQUE (nota_credito_id, numero_linea)
);
ALTER SEQUENCE compras.notas_credito_compra_items_id_seq OWNED BY compras.notas_credito_compra_items.id;

CREATE SEQUENCE compras.notas_credito_compra_impuestos_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE compras.notas_credito_compra_impuestos (
    id integer NOT NULL DEFAULT nextval('compras.notas_credito_compra_impuestos_id_seq'::regclass),
    nota_credito_id integer NOT NULL,
    tipo_impuesto character varying(10),
    nombre_impuesto character varying(50),
    porcentaje numeric(5,2) DEFAULT 0,
    base_gravable numeric(18,2) DEFAULT 0,
    valor numeric(18,2) DEFAULT 0,
    CONSTRAINT notas_credito_compra_impuestos_pkey PRIMARY KEY (id)
);
ALTER SEQUENCE compras.notas_credito_compra_impuestos_id_seq OWNED BY compras.notas_credito_compra_impuestos.id;

CREATE SEQUENCE compras.notas_credito_compra_archivos_id_seq
    AS integer START WITH 1 INCREMENT BY 1 NO MINVALUE NO MAXVALUE CACHE 1;

CREATE TABLE compras.notas_credito_compra_archivos (
    id integer NOT NULL DEFAULT nextval('compras.notas_credito_compra_archivos_id_seq'::regclass),
    nota_credito_id integer NOT NULL,
    tipo_archivo character varying(20) DEFAULT 'xml_nota_credito'::character varying NOT NULL,
    nombre_archivo character varying(255),
    contenido_xml text,
    hash_sha256 character varying(64),
    created_at timestamp without time zone DEFAULT now(),
    CONSTRAINT notas_credito_compra_archivos_pkey PRIMARY KEY (id)
);
ALTER SEQUENCE compras.notas_credito_compra_archivos_id_seq OWNED BY compras.notas_credito_compra_archivos.id;

CREATE INDEX idx_nc_compra_factura ON compras.notas_credito_compra USING btree (factura_compra_id);
CREATE INDEX idx_nc_compra_estado ON compras.notas_credito_compra USING btree (estado);
CREATE INDEX idx_nc_compra_items_nc ON compras.notas_credito_compra_items USING btree (nota_credito_id);
CREATE INDEX idx_nc_compra_items_producto ON compras.notas_credito_compra_items USING btree (producto_id);
CREATE INDEX idx_nc_compra_impuestos_nc ON compras.notas_credito_compra_impuestos USING btree (nota_credito_id);
CREATE INDEX idx_nc_compra_archivos_nc ON compras.notas_credito_compra_archivos USING btree (nota_credito_id);

CREATE TRIGGER trg_nc_compra_updated_at BEFORE UPDATE ON compras.notas_credito_compra FOR EACH ROW EXECUTE FUNCTION facturacion.fn_set_updated_at();
CREATE TRIGGER trg_nc_compra_total AFTER INSERT OR UPDATE OR DELETE ON compras.notas_credito_compra FOR EACH ROW EXECUTE FUNCTION compras.fn_recalcular_total_nc();

ALTER TABLE ONLY compras.notas_credito_compra
    ADD CONSTRAINT notas_credito_compra_factura_compra_id_fkey FOREIGN KEY (factura_compra_id) REFERENCES compras.facturas_compra(id) ON DELETE SET NULL;

ALTER TABLE ONLY compras.notas_credito_compra_items
    ADD CONSTRAINT notas_credito_compra_items_nota_credito_id_fkey FOREIGN KEY (nota_credito_id) REFERENCES compras.notas_credito_compra(id) ON DELETE CASCADE;

ALTER TABLE ONLY compras.notas_credito_compra_impuestos
    ADD CONSTRAINT notas_credito_compra_impuestos_nota_credito_id_fkey FOREIGN KEY (nota_credito_id) REFERENCES compras.notas_credito_compra(id) ON DELETE CASCADE;

ALTER TABLE ONLY compras.notas_credito_compra_archivos
    ADD CONSTRAINT notas_credito_compra_archivos_nota_credito_id_fkey FOREIGN KEY (nota_credito_id) REFERENCES compras.notas_credito_compra(id) ON DELETE CASCADE;
