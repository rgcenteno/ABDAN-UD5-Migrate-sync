# Notas para el profesorado

**Documento reservado: contiene los valores de referencia de la verificación.**

## Estado de la validación

Revisión del 30 de noviembre de 2026: la práctica pasa a la cuenta de empresa y la conversión del esquema se hace con DMS Schema Conversion.

| Elemento | Estado |
|---|---|
| Scripts PostgreSQL 01, 02 y 03 | Ejecutados en PostgreSQL 16 local sobre un esquema equivalente al convertido: se retiran y restablecen las 6 claves ajenas y se ajustan las secuencias, tanto de identidad como con `DEFAULT nextval(...)`. |
| Script PostgreSQL 05 y fórmula de las sumas | Contrastados en la versión anterior. `activo` se convierte ahora a `int` antes de pasar a texto, por si la conversión lo dejase como `BOOLEAN`. |
| Scripts MySQL (00, 04 y 06) | **No ejecutados**: no se dispuso de un servidor MySQL. |
| Pasos de consola, DMS y DMS Schema Conversion | **No ejecutados en AWS.** Basados en la documentación oficial consultada el 30 de noviembre de 2026. |

Se recomienda realizar una ejecución piloto completa antes de utilizarla con el alumnado.

## Puntos que debe confirmar la ejecución piloto

1. **Red de DMS Schema Conversion.** La documentación solo exige que el perfil de instancia alcance las bases de datos; no indica si necesita llegar a Secrets Manager o a S3 desde la VPC, que no tiene NAT. Si **Launch schema conversion** falla, revise el grupo de registros `dms-tasks-sct*` y, si procede, cree un endpoint de interfaz `secretsmanager`.
2. **Campos de la consola.** La ubicación de **Schema conversion settings** (bucket y rol) figura en el perfil de instancia según la documentación de guardado de SQL; en la CLI se indica en el proyecto. Confirme dónde aparece en la consola actual.
3. **Resultado de la conversión.** Compruebe en el piloto qué tipos y qué tratamiento de `AUTO_INCREMENT` genera la conversión sin reglas, para orientar la cuestión de la memoria, y que las reglas `change-data-type` se aplican con los nombres de tipo indicados (`SMALLINT`, `BIGINT`, `TIMESTAMP` con precisión 0).
4. **Aplicación sobre el esquema.** El esquema `ud5` no existe antes del paso 21; lo crea DMS Schema Conversion con el usuario `adminud5`. Compruebe que `dms_target` puede crear `awsdms_control` y que la validación no encuentra diferencias.
5. **MySQL 8.0 con RDS Extended Support.** Compruebe que la consola permite crear una instancia nueva de MySQL 8.0 y el cargo por hora. El volcado se generó con MySQL 8.4.5 y usa `utf8mb4_0900_ai_ci`, disponible en 8.0.
6. **Autenticación.** Si DMS no acepta `caching_sha2_password`, el apartado 8 indica la alternativa `mysql_native_password`, disponible en 8.0.
7. **Evento de fallo.** La categoría `Failure` procede de las tablas de eventos de DMS, pero el ejemplo publicado es de un evento `StateChange`. Si no llega el correo, amplíe temporalmente el patrón eliminando `detail` y examine el evento real.
8. **Tiempo.** La conversión añade unos 45 minutos. Puede dividir la práctica tras el paso 21, deteniendo las instancias de RDS.

9. **Cuenta compartida.** Una cuenta admite 5 registros de CloudTrail por región: con más alumnado, escalone el paso 6 o use un registro común. Compruebe también que el evento de DMS en EventBridge incluye el ARN de la tarea en `resources`, del que depende el filtro de los pasos 24 y 25, y que `dms-vpc-role` y `dms-cloudwatch-logs-role` existen antes de la sesión (son únicos por cuenta).
10. **Red `vpc-abdan`.** La práctica usa la VPC común con NAT Gateway y el grupo `abdan-grupo-subredes-rds`, que solo puede existir una vez por región. Si se quiere recuperar el control «sin tránsito por Internet», añada a la plantilla un endpoint de puerta de enlace de S3 en la tabla de rutas privada (sin coste).

## Decisiones de diseño

- **MySQL 8.0 y no MariaDB.** RDS for MariaDB 10.11 y 11.4 tienen soporte estándar hasta febrero de 2028 y mayo de 2029, y DMS los admite como origen de datos, pero DMS Schema Conversion no incluye MariaDB entre sus orígenes. Se mantiene MySQL 8.0 con RDS Extended Support para que la conversión del esquema esté documentada.
- **Nombres.** Todo recurso creado por el alumnado sigue el patrón `$username-abdan-<recurso>`, salvo los roles de servicio de DMS y los recursos comunes de `vpc-abdan`.

- **Claves KMS administradas por AWS.** Simplifican las políticas. En producción, se recomendaría una clave administrada por el cliente.
- **Credenciales de los endpoints de la tarea sin Secrets Manager.** Los secretos se usan solo en DMS Schema Conversion, que los exige; la tarea mantiene la configuración manual para no duplicar roles.
- **Secreto de destino con `adminud5`.** DMS Schema Conversion exige `rds_superuser` en Aurora PostgreSQL. Se compensa con secretos de corta vida y la retirada del paso 32.
- **Claves ajenas.** La conversión las crea; `02-destino-preparar-carga.sql` las guarda y retira antes de la carga, y `03-destino-postcarga.sql` las restablece en el corte, sin depender de los nombres que genere la conversión.
- **Valores de referencia.** No cambian: los datos de origen son los mismos.

## Valores de referencia

Línea base, antes del paso 28:

| Tabla | Filas | `suma_md5` |
|---|---:|---:|
| `aux_countries` | 246 | 540244521911 |
| `aux_rol` | 3 | 6913680340 |
| `aux_rol_trabajador` | 6 | 16461055814 |
| `categoria` | 15 | 27800980188 |
| `log` | 3 | 7892381987 |
| `producto` | 1023 | 2227988810061 |
| `proveedor` | 101 | 221380751852 |
| `trabajadores` | 742 | 1578247770723 |
| `usuario_sistema` | 3 | 6017785570 |

Valores finales, tras el paso 28. Las tablas no incluidas no cambian:

| Tabla | Filas | `suma_md5` |
|---|---:|---:|
| `log` | 3 | 6344395343 |
| `producto` | 1024 | 2226151266667 |
| `trabajadores` | 742 | 1578673441298 |

## Orientación para las cuestiones

- **Claves ajenas:** DMS no garantiza el orden de las tablas, por lo que activas podrían provocar fallos.
- **Reglas de transformación:** sin la regla de minúsculas, las columnas `salarioBruto` y `retencionIRPF` exigirían comillas; un `BOOLEAN` en `activo` provocaría diferencias en la validación (1 frente a `true`); un `INTEGER` para `INT UNSIGNED` no admitiría valores superiores a 2.147.483.647.
- **Secreto con el usuario maestro:** `rds_superuser` es un requisito documentado; se compensa con secretos temporales, rotación o cambio de contraseña al terminar y registro en CloudTrail.
- **Intercalación:** PostgreSQL distingue mayúsculas y acentos por defecto; pueden coexistir valores que MySQL rechazaría. Se resuelve con índices únicos sobre expresiones o intercalaciones no deterministas.
- **Suma de 32 bits:** detecta cambios accidentales, pero permite colisiones y no es criptográficamente adecuada; puede sustituirse por SHA-256 por fila y un agregado ordenado determinista.
- **Origen local:** VPN o Direct Connect, conectividad enrutada desde la VPC y certificados propios.
