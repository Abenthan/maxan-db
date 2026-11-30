-- Migración: tokens de recuperación de contraseña (SSO)
-- Ejecutar en BD existentes que ya tengan el schema usuarios.

CREATE SEQUENCE IF NOT EXISTS usuarios.password_reset_tokens_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

CREATE TABLE IF NOT EXISTS usuarios.password_reset_tokens (
    id          integer NOT NULL DEFAULT nextval('usuarios.password_reset_tokens_id_seq'::regclass),
    usuario_id  integer NOT NULL REFERENCES usuarios.usuarios(id) ON DELETE CASCADE,
    token_hash  character varying(64) NOT NULL,
    expires_at  timestamp with time zone NOT NULL,
    used_at     timestamp with time zone,
    created_at  timestamp with time zone NOT NULL DEFAULT now(),
    CONSTRAINT password_reset_tokens_pkey PRIMARY KEY (id),
    CONSTRAINT password_reset_tokens_token_hash_key UNIQUE (token_hash)
);

ALTER SEQUENCE usuarios.password_reset_tokens_id_seq
    OWNED BY usuarios.password_reset_tokens.id;

CREATE INDEX IF NOT EXISTS idx_password_reset_tokens_usuario
    ON usuarios.password_reset_tokens (usuario_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_password_reset_tokens_expires
    ON usuarios.password_reset_tokens (expires_at);
