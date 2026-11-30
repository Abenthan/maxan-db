-- Módulo: Reportes de casos (helpdesk)
-- Cada reporte es un documento consecutivo (inicia en 1000) que se entrega al cliente.
-- Ejecutar en BD existentes que ya tengan el schema helpdesk.

CREATE SEQUENCE IF NOT EXISTS helpdesk.reportes_caso_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

CREATE SEQUENCE IF NOT EXISTS helpdesk.reportes_caso_numero_seq
    AS integer
    START WITH 1000
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

CREATE TABLE IF NOT EXISTS helpdesk.reportes_caso (
    id            integer NOT NULL DEFAULT nextval('helpdesk.reportes_caso_id_seq'::regclass),
    "numeroReporte" integer NOT NULL DEFAULT nextval('helpdesk.reportes_caso_numero_seq'::regclass),
    "idCaso"      integer NOT NULL,
    created_at    timestamp with time zone NOT NULL DEFAULT now(),
    CONSTRAINT reportes_caso_pkey PRIMARY KEY (id),
    CONSTRAINT reportes_caso_numero_key UNIQUE ("numeroReporte"),
    CONSTRAINT reportes_caso_caso_fkey FOREIGN KEY ("idCaso")
        REFERENCES helpdesk.casos(id) ON DELETE CASCADE
);

ALTER SEQUENCE helpdesk.reportes_caso_id_seq OWNED BY helpdesk.reportes_caso.id;
ALTER SEQUENCE helpdesk.reportes_caso_numero_seq OWNED BY helpdesk.reportes_caso."numeroReporte";

CREATE INDEX IF NOT EXISTS idx_reportes_caso_caso ON helpdesk.reportes_caso("idCaso");
