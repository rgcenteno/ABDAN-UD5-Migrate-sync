-- =====================================================================
-- 00-fuente-usuario-dms.sql
-- Se ejecuta en RDS for MySQL 8.4 como admin. Sustituya <CLAVE_DMS> y
-- <CLAVE_SC> (véase el enunciado).
-- =====================================================================

-- Usuario de la tarea de DMS: carga completa y CDC.
CREATE USER 'dms_user'@'10.0.%' IDENTIFIED BY '<CLAVE_DMS>' REQUIRE SSL;
GRANT SELECT ON ud5.* TO 'dms_user'@'10.0.%';                              -- carga completa
GRANT REPLICATION CLIENT, REPLICATION SLAVE ON *.* TO 'dms_user'@'10.0.%'; -- CDC

-- Usuario de DMS Schema Conversion: solo lectura de los metadatos.
-- Sin REQUIRE SSL: Schema Conversion solo se conecta a MySQL sin cifrar.
CREATE USER 'sc_user'@'10.0.%' IDENTIFIED BY '<CLAVE_SC>';
GRANT SELECT, SHOW VIEW ON *.* TO 'sc_user'@'10.0.%';

-- Conserva los registros binarios durante 24 horas para la replicación.
CALL mysql.rds_set_configuration('binlog retention hours', 24);
CALL mysql.rds_show_configuration;
