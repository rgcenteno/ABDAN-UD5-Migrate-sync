-- =====================================================================
-- 02-destino-preparar-carga.sql
-- Se ejecuta en RDS for PostgreSQL como adminud5 DESPUÉS de aplicar el
-- esquema convertido y ANTES de iniciar la tarea de DMS.
--  1. Concede a dms_target los permisos mínimos sobre las tablas de ud5.
--  2. Guarda la definición de las claves ajenas creadas por la conversión
--     y las retira, porque DMS carga las tablas sin un orden garantizado.
-- =====================================================================
BEGIN;

GRANT USAGE ON SCHEMA ud5 TO dms_target;
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA ud5 TO dms_target;

CREATE SCHEMA migracion AUTHORIZATION adminud5;
CREATE TABLE migracion.fk_pendientes AS
SELECT conrelid::regclass::text AS tabla,
       conname                  AS restriccion,
       pg_get_constraintdef(oid) AS definicion
FROM pg_constraint
WHERE connamespace = 'ud5'::regnamespace AND contype = 'f';

DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT * FROM migracion.fk_pendientes LOOP
        EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', r.tabla, r.restriccion);
    END LOOP;
END $$;

COMMIT;

SELECT tabla, restriccion, definicion FROM migracion.fk_pendientes ORDER BY 1, 2;
