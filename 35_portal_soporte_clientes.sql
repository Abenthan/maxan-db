-- ============================================================
-- Migración 35: portal de soporte para clientes (soporte.maxansistemas.com)
--
-- - usuarios.usuarios.tercero_id: empresa cliente (generales.terceros) a la
--   que pertenece el usuario. Fija: el usuario del portal solo ve datos de
--   esta empresa. Sin empresa => el portal no le carga información.
-- - usuarios.usuarios.contacto_id: contacto (generales.contactos) con el que
--   se registran los casos que el usuario crea desde el portal.
-- - Permisos soporte.* y rol "Cliente Helpdesk" (sin permisos helpdesk.*:
--   no puede usar la API interna del ERP).
-- - usuarios.roles.externo: marca los roles de cliente (Cliente Tienda,
--   Cliente Helpdesk). Se combinan entre sí pero nunca con roles internos.
--
-- Idempotente. Ejecutar en BD existentes (dev: maxan_db_dev / prod: maxan_erp)
-- con backup previo en producción.
-- ============================================================

BEGIN;

-- 1) Vínculo usuario -> empresa cliente / contacto
ALTER TABLE usuarios.usuarios ADD COLUMN IF NOT EXISTS tercero_id  integer;
ALTER TABLE usuarios.usuarios ADD COLUMN IF NOT EXISTS contacto_id integer;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'usuarios_tercero_id_fkey') THEN
    ALTER TABLE usuarios.usuarios
      ADD CONSTRAINT usuarios_tercero_id_fkey FOREIGN KEY (tercero_id)
      REFERENCES generales.terceros(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'usuarios_contacto_id_fkey') THEN
    ALTER TABLE usuarios.usuarios
      ADD CONSTRAINT usuarios_contacto_id_fkey FOREIGN KEY (contacto_id)
      REFERENCES generales.contactos(id) ON DELETE SET NULL;
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_usuarios_tercero_id ON usuarios.usuarios (tercero_id);

-- 2) Permisos del portal
INSERT INTO usuarios.permisos (codigo, nombre, descripcion, modulo)
VALUES
    ('soporte.acceso',         'Acceso al portal de soporte',       'Puede ingresar a soporte.maxansistemas.com',             'Soporte'),
    ('soporte.casos.ver',      'Ver casos de su empresa',           'Puede ver los casos de soporte de su empresa',           'Soporte'),
    ('soporte.casos.crear',    'Crear casos',                       'Puede crear casos de soporte para su empresa',           'Soporte'),
    ('soporte.casos.comentar', 'Comentar casos',                    'Puede agregar comentarios a los casos de su empresa',    'Soporte'),
    ('soporte.recursos.ver',   'Ver recursos de su empresa',        'Puede ver los equipos y servicios de su empresa',        'Soporte'),
    ('soporte.reportes.ver',   'Ver reportes de su empresa',        'Puede ver los reportes de casos de su empresa',          'Soporte')
ON CONFLICT (codigo) DO UPDATE
  SET nombre = EXCLUDED.nombre, descripcion = EXCLUDED.descripcion, modulo = EXCLUDED.modulo;

-- 3) Rol "Cliente Helpdesk"
INSERT INTO usuarios.roles (nombre, descripcion)
VALUES ('Cliente Helpdesk', 'Usuario de una empresa cliente: portal de soporte, solo datos de su empresa')
ON CONFLICT (nombre) DO NOTHING;

INSERT INTO usuarios.roles_permisos (rol_id, permiso_id)
SELECT r.id, p.id
FROM usuarios.roles r
JOIN usuarios.permisos p ON p.codigo IN (
    'soporte.acceso','soporte.casos.ver','soporte.casos.crear',
    'soporte.casos.comentar','soporte.recursos.ver','soporte.reportes.ver'
)
WHERE r.nombre = 'Cliente Helpdesk'
ON CONFLICT (rol_id, permiso_id) DO NOTHING;

-- 4) Roles de cliente (externos) vs. roles internos del equipo Maxan
ALTER TABLE usuarios.roles ADD COLUMN IF NOT EXISTS externo boolean NOT NULL DEFAULT false;
COMMENT ON COLUMN usuarios.roles.externo IS
    'Rol de cliente (tienda, portal de soporte): sin acceso al ERP; se combina solo con otros roles externos';
UPDATE usuarios.roles SET externo = true
WHERE nombre IN ('Cliente Tienda', 'Cliente Helpdesk') AND externo = false;

COMMIT;
