-- =====================================================================
-- 03-destino-postcarga.sql
-- Se ejecuta en RDS for PostgreSQL como adminud5 DESPUÉS de detener la
-- tarea de DMS (corte).
--  1. Restablece las claves ajenas guardadas por 02-destino-preparar-carga.sql.
--  2. Ajusta las secuencias de las columnas autoincrementales al valor
--     máximo migrado, tanto si la conversión ha generado columnas de
--     identidad como secuencias con DEFAULT nextval(...).
-- =====================================================================
BEGIN;

DO $$
DECLARE
    r   record;
    seq text;
BEGIN
    FOR r IN SELECT * FROM migracion.fk_pendientes LOOP
        EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I %s', r.tabla, r.restriccion, r.definicion);
    END LOOP;

    FOR r IN SELECT table_name, column_name, column_default
             FROM information_schema.columns
             WHERE table_schema = 'ud5' LOOP
        seq := COALESCE(pg_get_serial_sequence(format('ud5.%I', r.table_name), r.column_name),
                        substring(r.column_default from 'nextval\(''([^'']+)'''));
        IF seq IS NOT NULL THEN
            EXECUTE format('SELECT setval(%L, (SELECT COALESCE(max(%I), 0) + 1 FROM ud5.%I), false)',
                           seq, r.column_name, r.table_name);
            RAISE NOTICE 'Secuencia % ajustada (ud5.%.%)', seq, r.table_name, r.column_name;
        END IF;
    END LOOP;
END $$;

DROP TABLE migracion.fk_pendientes;
DROP SCHEMA migracion;

COMMIT;
