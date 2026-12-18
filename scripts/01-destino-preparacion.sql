-- =====================================================================
-- 01-destino-preparacion.sql
-- Se ejecuta en RDS for PostgreSQL, base de datos ud5, como adminud5,
-- ANTES de aplicar el esquema convertido.
-- Sustituya :'clave_dms' mediante psql -v (véase el enunciado).
-- El esquema ud5 lo crea DMS Schema Conversion al aplicar la conversión.
-- =====================================================================
CREATE ROLE dms_target LOGIN PASSWORD :'clave_dms';

-- Permisos de DMS sobre la base de datos.
GRANT CONNECT ON DATABASE ud5 TO dms_target;
GRANT CREATE ON DATABASE ud5 TO dms_target;   -- esquema de control awsdms_control

-- Permite a adminud5 consultar el esquema awsdms_control, propiedad de dms_target.
GRANT dms_target TO adminud5;
