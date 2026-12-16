# UD5 · 6.2. AWS Database Migration Service (DMS)

> **Módulo:** 5162 · Administración de bases de datos y almacenamiento en la nube
> **Unidad didáctica:** UD5 · Transferencia, sincronización y migración de datos
> **Temporalización:** semana 2 · sesión 10 (práctica evaluable en las sesiones 11 a 14)
> **Resultados de aprendizaje:** RA5 (criterios a, b, c, e, f, g, h) · RA4 (criterio e) · RA6 (criterios e, g)

---

## 1. Introducción

**AWS Database Migration Service (DMS)** es un servicio gestionado para migrar bases de datos a AWS y replicar datos entre ellas mientras el origen **sigue en servicio**. Reúne dos funciones complementarias:

- **Migración de datos:** una tarea copia las filas existentes y, opcionalmente, replica los cambios posteriores.
- **DMS Schema Conversion:** en las migraciones **heterogéneas** (por ejemplo, MySQL → PostgreSQL), convierte antes el esquema al motor de destino.

### Objetivos

- Identificar los componentes y los tipos de tarea de DMS.
- Preparar una base de datos MySQL como origen de CDC.
- Convertir un esquema con DMS Schema Conversion y personalizarlo con reglas de transformación.
- Configurar, validar y supervisar una tarea de migración.

---

## 2. Arquitectura

![Arquitectura de una migración con AWS DMS](img/ud5-06-dms-arquitectura.png)

*Figura 1. Migración de MySQL local a Amazon RDS for MySQL. La instancia de replicación lee el origen a través de la VPN y escribe en el destino; las credenciales están en Secrets Manager y la tarea se supervisa con CloudWatch.*

La instancia de replicación se despliega en una **subred privada** de la VPC y necesita conectividad con el origen y con el destino. Cuando el origen está en un centro de datos local, la conexión se hace mediante VPN o AWS Direct Connect.

---

## 3. Componentes

| Componente | Descripción |
|---|---|
| **Instancia de replicación** | Instancia EC2 gestionada por AWS que ejecuta las tareas. Se elige la clase (por ejemplo, `dms.t3.medium`), el almacenamiento, la versión del motor de DMS y si es Multi-AZ. Como alternativa, **DMS Serverless** aprovisiona y escala la capacidad automáticamente. |
| **Punto de enlace de origen** (*source endpoint*) | Datos de conexión a la base de datos de origen: motor, servidor, puerto, usuario y modo SSL. |
| **Punto de enlace de destino** (*target endpoint*) | Igual, para el destino. Puede ser una base de datos, Amazon S3, Amazon Kinesis y otros. |
| **Tarea de migración** (*task*) | Une una instancia, un origen y un destino; define el tipo de migración, qué tablas se migran y cómo. |

Antes de crear una tarea se **prueba la conexión** de cada punto de enlace desde la instancia de replicación; la mayoría de los errores iniciales son de red o de credenciales. DMS necesita además dos roles de servicio con **nombres fijos**, `dms-vpc-role` y `dms-cloudwatch-logs-role`, que no pueden crearse en el Learner Lab: por eso la práctica se realiza en la cuenta de empresa.

---

## 4. Tipos de tarea

| Tipo | Qué hace | Cuándo usarlo |
|---|---|---|
| **Carga completa** (*full load*) | Copia los datos existentes en el momento de iniciar la tarea. | Migraciones con ventana de parada o copias puntuales. |
| **Carga completa + CDC** | Copia los datos existentes y después replica los cambios que se producen en el origen. | Migraciones con mínima inactividad. Es el caso más habitual. |
| **Solo CDC** | Replica únicamente los cambios a partir de un momento dado. | Cuando la carga inicial se ha hecho con otra herramienta (por ejemplo, un volcado nativo). |

En una tarea de **carga completa + CDC**, el proceso tiene tres fases:

1. **Carga completa:** DMS copia cada tabla. Los cambios que se producen mientras tanto se guardan en **caché** en la instancia de replicación.
2. **Aplicación de los cambios en caché:** al terminar la carga de cada tabla, DMS aplica los cambios acumulados.
3. **Replicación continua:** DMS lee el registro de transacciones del origen (el *binlog* en MySQL) y aplica cada cambio en el destino hasta que se detiene la tarea.

---

## 5. Preparación del origen para CDC (Amazon RDS for MySQL)

Para capturar cambios, DMS lee el **registro binario** de MySQL. En RDS for MySQL se activa con las **copias de seguridad automáticas** y un **grupo de parámetros** con `binlog_format = ROW` y `binlog_row_image = FULL`; además, hay que ampliar la **retención del binlog** y crear un **usuario de migración** con privilegios mínimos.

=== "Consola AWS"

    1. **Aurora and RDS → Grupos de parámetros → Crear grupo de parámetros**. **Familia de grupos de parámetros**: `mysql8.4`; **Tipo**: **DB Parameter Group**; nombre `$username-abdan-mysql84-params`.
    2. Abrir el grupo → **Editar** y establecer `binlog_format = ROW` y `binlog_row_image = full`. **Guardar cambios**.
    3. **Bases de datos** → seleccionar la instancia → **Modificar**. En **Configuración adicional**, elegir el grupo `$username-abdan-mysql84-params` y comprobar que el **periodo de retención de copia de seguridad** es de al menos 1 día. Aplicar **inmediatamente**.
    4. **Acciones → Reiniciar** para que el grupo de parámetros quede en estado *in-sync*.

=== "AWS CLI"

    ```bash
    aws rds create-db-parameter-group --db-parameter-group-name $username-abdan-mysql84-params \
        --db-parameter-group-family mysql8.4 --description "Origen DMS con CDC"
    aws rds modify-db-parameter-group --db-parameter-group-name $username-abdan-mysql84-params \
        --parameters "ParameterName=binlog_format,ParameterValue=ROW,ApplyMethod=immediate" \
                     "ParameterName=binlog_row_image,ParameterValue=full,ApplyMethod=immediate"
    aws rds modify-db-instance --db-instance-identifier $username-abdan-mysql \
        --db-parameter-group-name $username-abdan-mysql84-params --backup-retention-period 1 \
        --apply-immediately
    aws rds reboot-db-instance --db-instance-identifier $username-abdan-mysql
    ```

Las sentencias siguientes se ejecutan en el cliente `mysql`:

```sql
-- Retención del binlog durante 24 horas
CALL mysql.rds_set_configuration('binlog retention hours', 24);

-- Usuario de migración: lectura para la carga completa y replicación para el CDC
CREATE USER 'dms_user'@'%' IDENTIFIED BY 'contraseña-segura' REQUIRE SSL;
GRANT SELECT ON ud5.* TO 'dms_user'@'%';
GRANT REPLICATION CLIENT, REPLICATION SLAVE ON *.* TO 'dms_user'@'%';
```

En PostgreSQL, el equivalente es el parámetro `rds.logical_replication = 1`.

---

## 6. Conversión del esquema con DMS Schema Conversion

En una migración heterogénea, antes de mover los datos hay que **convertir el esquema y el código** al motor de destino.

![Migración heterogénea con DMS Schema Conversion](img/ud5-06-conversion-heterogenea.png)

*Figura 2. DMS Schema Conversion convierte el esquema y genera un informe de evaluación; una tarea de DMS carga y replica después los datos.*

**DMS Schema Conversion** es una función gestionada y gratuita de DMS que usa el motor de **AWS Schema Conversion Tool (SCT)**.

### 6.1. Elementos

| Elemento | Función |
|---|---|
| **Perfil de instancia** | Red y seguridad: VPC, grupo de subredes (al menos dos zonas de disponibilidad) y grupo de seguridad desde el que se conecta a las bases de datos. |
| **Proveedores de datos** | Conexión al origen y al destino: motor, servidor, puerto, base de datos y modo SSL. Schema Conversion no admite `verify-ca` ni `verify-full`, y DMS no admite `require` con MySQL: un proveedor MySQL se conecta sin cifrar (`none`) y uno PostgreSQL puede usar `require`. Si el servidor MySQL exige TLS a todas las conexiones, hay que exigirlo por usuario (`REQUIRE SSL`) y dejar sin esa exigencia al usuario de la conversión. |
| **Secretos de Secrets Manager** | Credenciales de cada base de datos (`username` y `password`), con un **rol IAM** que permite a DMS leerlas. Puede ser el mismo rol que da acceso al *bucket*. |
| ***Bucket* S3 y rol** | El *bucket*, con **control de versiones**, guarda los informes de evaluación y los *scripts* exportados. Se indica en el proyecto de migración. |
| **Proyecto de migración** | Reúne el perfil de instancia, los dos proveedores de datos con sus secretos, el *bucket* S3 y las **reglas de transformación**. |

Requisitos de las bases de datos: en un origen MySQL, el usuario necesita `SELECT` y `SHOW VIEW` sobre `*.*`; en un destino Aurora o RDS for PostgreSQL, un usuario con el rol `rds_superuser` (el usuario maestro lo tiene). La lista de orígenes de Schema Conversion nombra MySQL **5.5, 5.6, 5.7 y 8.0**, e indica además que admite todas las versiones de Amazon RDS que DMS acepta como origen, entre ellas RDS for MySQL 8.4.

### 6.2. Proceso

1. **Evaluar** (*Assess*): genera un **informe de evaluación** con lo que se convierte automáticamente y lo que requiere trabajo manual (*action items*).
2. **Definir reglas de transformación** que ajustan la conversión.
3. **Convertir** (*Convert*) y revisar el código generado.
4. **Aplicar** (*Apply changes*) el esquema en el destino, o **guardarlo como SQL** (*Save as SQL*) en S3.

### 6.3. Reglas de transformación

Las **reglas de transformación** intervienen en la conversión sin editar el código generado. Se aplican sobre esquemas, tablas o columnas, en el orden en que se añaden:

| Acción | Uso típico |
|---|---|
| `convert-lowercase` / `convert-uppercase` | Unificar el uso de mayúsculas y minúsculas en los nombres. En PostgreSQL, un identificador con mayúsculas obliga a usar comillas en todas las consultas. |
| `rename`, `add-prefix`, `add-suffix`… | Renombrar esquemas, tablas o columnas. |
| `change-data-type` | Forzar un tipo de datos concreto en una columna, con longitud, precisión o escala opcionales. |

```json
{
  "rules": [
    {
      "rule-id": 1, "rule-type": "transformation", "rule-name": "columnas-en-minusculas",
      "rule-action": "convert-lowercase", "rule-target": "column",
      "object-locator": { "schema-name": "ud5", "table-name": "%", "column-name": "%" }
    },
    {
      "rule-id": 2, "rule-type": "transformation", "rule-name": "activo-smallint",
      "rule-action": "change-data-type", "rule-target": "column",
      "object-locator": { "schema-name": "ud5", "table-name": "trabajadores", "column-name": "activo" },
      "data-type": { "type": "SMALLINT" }
    }
  ]
}
```

La primera regla pasa a minúsculas las columnas de `ud5`; la segunda conserva como número una columna `TINYINT(1)`, para que los valores 0 y 1 coincidan al validar.

### 6.4. Creación del proyecto y conversión

=== "Consola AWS"

    1. **DMS → Convertir o trasladar a administrados → Perfiles de instancias → Crear perfil de instancia**: VPC, grupo de subredes de DMS (el mismo de la instancia de replicación, apartado 8.3) y grupo de seguridad.
    2. **Proveedores de datos → Crear proveedor de datos**, con propósito **Conversión de esquemas**, para el origen (**MySQL**, **Modo SSL** `none`) y el destino (**PostgreSQL**, **Modo SSL** `require`): servidor, puerto y base de datos.
    3. **Proyectos de migración → Crear proyecto de migración**, con propósito **Conversión de esquemas**: perfil de instancia; origen y destino con su **secreto** y su **rol de IAM**; en **Configuración de acceso al bucket S3**, el *bucket* existente y su rol; y las **reglas de transformación**.
    4. En el proyecto, **Conversión de esquemas → Iniciar conversión de esquemas** (*Launch schema conversion*).
    5. En el panel del origen, marcar el esquema → **Acciones → Evaluar** y, tras revisar el informe, **Acciones → Convertir**.
    6. En el panel del destino, marcar el esquema → **Acciones → Aplicar cambios** o **Guardar como SQL**.

=== "AWS CLI"

    ```bash
    # 1. Perfil de instancia, proveedores de datos y proyecto
    aws dms create-instance-profile --instance-profile-name $username-abdan-sc-perfil \
        --subnet-group-identifier $username-abdan-dms-subredes --vpc-security-groups sg-dms \
        --no-publicly-accessible --network-type IPV4
    aws dms create-data-provider --data-provider-name $username-abdan-prov-mysql --engine mysql \
        --settings "MySqlSettings={ServerName=<endpoint-mysql>,Port=3306,SslMode=none}"
    aws dms create-data-provider --data-provider-name $username-abdan-prov-postgres --engine postgres \
        --settings "PostgreSqlSettings={ServerName=<endpoint-postgres>,Port=5432,DatabaseName=ud5,SslMode=require}"
    aws dms create-migration-project --migration-project-name $username-abdan-sc-proyecto \
        --instance-profile-identifier <arn-perfil> \
        --source-data-provider-descriptors DataProviderIdentifier=<arn-proveedor-mysql>,SecretsManagerSecretId=$username-abdan-sc-origen,SecretsManagerAccessRoleArn=<arn-rol-ud5-2-sc> \
        --target-data-provider-descriptors DataProviderIdentifier=<arn-proveedor-postgres>,SecretsManagerSecretId=$username-abdan-sc-destino,SecretsManagerAccessRoleArn=<arn-rol-ud5-2-sc> \
        --schema-conversion-application-attributes S3BucketPath=s3://<bucket>/sc,S3BucketRoleArn=<arn-rol-ud5-2-sc> \
        --transformation-rules file://reglas-conversion.json

    # 2. Evaluar y convertir el esquema ud5 del origen
    ORIGEN='{"rules":[{"rule-type":"selection","rule-id":"1","rule-name":"1","object-locator":{"server-name":"<endpoint-mysql>","schema-name":"ud5"},"rule-action":"explicit"}]}'
    aws dms start-metadata-model-assessment --migration-project-identifier <arn-proyecto> --selection-rules "$ORIGEN"
    aws dms start-metadata-model-conversion --migration-project-identifier <arn-proyecto> --selection-rules "$ORIGEN"

    # 3. Aplicar el esquema convertido en el destino
    DESTINO='{"rules":[{"rule-type":"selection","rule-id":"1","rule-name":"1","object-locator":{"server-name":"<endpoint-postgres>","schema-name":"ud5"},"rule-action":"explicit"}]}'
    aws dms start-metadata-model-export-to-target --migration-project-identifier <arn-proyecto> --selection-rules "$DESTINO"
    ```

---

## 7. Qué migra la tarea de DMS

La tarea de DMS migra **datos**: si crea ella las tablas, solo crea tablas y claves primarias, sin índices secundarios, claves ajenas, código ni usuarios. Por eso, el esquema se crea antes:

| Tipo de migración | Cómo se crea el esquema en el destino |
|---|---|
| Homogénea | Con las herramientas nativas, sin datos: `mysqldump --no-data --routines --triggers`. |
| Heterogénea | Con DMS Schema Conversion. |

La tarea se ejecuta entonces en modo `DO_NOTHING` o `TRUNCATE_BEFORE_LOAD`. Durante la carga y el CDC no deben estar activas en el destino **las claves ajenas** (DMS carga las tablas en paralelo, sin orden garantizado) ni **los disparadores** (se ejecutarían dos veces). Se retiran antes de la tarea y se restablecen en el **corte**, junto con el ajuste de las secuencias.

---

## 8. Configuración de la tarea

### 8.1. Mapeo de tablas

El **mapeo de tablas** (*table mappings*) es un JSON con reglas de **selección** (qué se migra) y de **transformación** (cambios de nombre). Es independiente de las reglas de DMS Schema Conversion: si el esquema convertido usa minúsculas, la tarea debe aplicar la misma transformación.

```json
{
  "rules": [
    {
      "rule-type": "selection",
      "rule-id": "1",
      "rule-name": "incluir-esquema-ud5",
      "object-locator": { "schema-name": "ud5", "table-name": "%" },
      "rule-action": "include"
    },
    {
      "rule-type": "transformation",
      "rule-id": "2",
      "rule-name": "columnas-en-minusculas",
      "rule-target": "column",
      "object-locator": { "schema-name": "ud5", "table-name": "%", "column-name": "%" },
      "rule-action": "convert-lowercase"
    }
  ]
}
```

No conviene usar `%` como nombre de esquema: incluiría los esquemas del sistema.

### 8.2. Ajustes principales

| Ajuste | Opciones | Recomendación |
|---|---|---|
| **Preparación de las tablas de destino** | `DO_NOTHING`, `DROP_AND_CREATE`, `TRUNCATE_BEFORE_LOAD` | `DO_NOTHING` o `TRUNCATE_BEFORE_LOAD` si el esquema se ha creado antes. |
| **Modo LOB** | No incluir, LOB limitado (tamaño máximo), LOB completo | LOB limitado si se conoce el tamaño máximo: es mucho más rápido. |
| **Validación de datos** | Activada o desactivada | Activada (apartado 9). |
| **Registro** | Registros de la tarea en CloudWatch Logs | Activado. |
| **Detener tras la carga completa** | Detener antes o después de aplicar los cambios en caché | Útil para crear índices secundarios antes de iniciar el CDC. |

### 8.3. Creación de la instancia, los puntos de enlace y la tarea

=== "Consola AWS"

    1. **DMS → Grupos de subredes → Crear grupo de subredes** con subredes privadas de dos zonas.
    2. **Instancias aprovisionadas → Crear instancia de replicación**: clase, grupo de subredes, grupo de seguridad y **Accesible públicamente** desmarcado.
    3. **Puntos de enlace → Crear punto de enlace** de origen y de destino: motor, servidor, puerto, credenciales, **Modo SSL** y certificado. **Probar la conexión** antes de guardar.
    4. **Tareas de migración de bases de datos → Crear tarea**: **Migrar los datos existentes y replicar los cambios en curso**, modo de preparación, modo LOB, validación y registros de CloudWatch.
    5. En **Asignaciones de tablas**, elegir el **Editor JSON**, pegar el mapeo y pulsar **Crear tarea**.

=== "AWS CLI"

    ```bash
    # 1. Grupo de subredes e instancia de replicación (subredes privadas)
    aws dms create-replication-subnet-group \
        --replication-subnet-group-identifier $username-abdan-dms-subredes \
        --replication-subnet-group-description "Subredes privadas de vpc-abdan" \
        --subnet-ids subnet-aaaa subnet-bbbb
    aws dms create-replication-instance \
        --replication-instance-identifier $username-abdan-dms-ri \
        --replication-instance-class dms.t3.small \
        --allocated-storage 50 \
        --replication-subnet-group-identifier $username-abdan-dms-subredes \
        --vpc-security-group-ids sg-dms \
        --no-publicly-accessible

    # 2. Puntos de enlace de origen y destino, y prueba de conexión
    aws dms create-endpoint --endpoint-identifier $username-abdan-origen-mysql --endpoint-type source \
        --engine-name mysql --server-name <endpoint-mysql> --port 3306 \
        --username dms_user --password '<contraseña>' \
        --ssl-mode verify-full --certificate-arn <arn-certificado>
    aws dms create-endpoint --endpoint-identifier $username-abdan-destino-postgres --endpoint-type target \
        --engine-name postgres --server-name <endpoint-postgres> --port 5432 \
        --database-name ud5 --username dms_target --password '<contraseña>' \
        --ssl-mode verify-full --certificate-arn <arn-certificado>
    aws dms test-connection --replication-instance-arn <arn-instancia> --endpoint-arn <arn-origen>
    aws dms test-connection --replication-instance-arn <arn-instancia> --endpoint-arn <arn-destino>

    # 3. Tarea de carga completa + CDC con el mapeo de tablas del apartado 8.1
    aws dms create-replication-task --replication-task-identifier $username-abdan-migracion \
        --source-endpoint-arn <arn-origen> --target-endpoint-arn <arn-destino> \
        --replication-instance-arn <arn-instancia> \
        --migration-type full-load-and-cdc \
        --table-mappings file://mapeo-tablas.json \
        --replication-task-settings file://ajustes.json
    aws dms start-replication-task --replication-task-arn <arn-tarea> \
        --start-replication-task-type start-replication
    ```

---

## 9. Validación y monitorización

Con la **validación** activada, DMS compara **fila a fila** el origen y el destino, tras la carga y durante el CDC. El estado (`Validated`, `Mismatched records`…) aparece en las estadísticas de cada tabla y las discrepancias se registran en `awsdms_validation_failures_v1`.

| Métrica de CloudWatch | Significado |
|---|---|
| `FullLoadThroughputRowsTarget` | Filas por segundo escritas en el destino durante la carga completa. |
| `CDCLatencySource` | Segundos de retraso entre el último cambio en el origen y su lectura por DMS. |
| `CDCLatencyTarget` | Segundos de retraso entre el cambio en el origen y su aplicación en el destino. Es la métrica que decide el momento del corte. |
| `CDCIncomingChanges` | Cambios recibidos pendientes de aplicar. |

Los **eventos de DMS** llegan a Amazon EventBridge y permiten avisar de los fallos de la tarea.

=== "Consola AWS"

    Seleccionar la tarea y abrir las pestañas **Estadísticas de tablas** (*Table statistics*) y **Métricas de CloudWatch**.

=== "AWS CLI"

    ```bash
    aws dms describe-table-statistics --replication-task-arn <arn-tarea> \
        --query "TableStatistics[].[TableName,FullLoadRows,Inserts,Updates,Deletes,ValidationState]" \
        --output table
    ```

---

## 10. Costes

| Concepto | Modelo de precio |
|---|---|
| Instancia de replicación | Por hora según la clase, más el almacenamiento adicional. Las instancias T3 incluyen 50 GB. |
| DMS Schema Conversion | Gratuito; solo se paga el almacenamiento en S3. |
| Transferencia de datos | Gratuita la entrada a DMS y entre DMS y RDS o EC2 en la misma zona de disponibilidad; tarifa normal entre zonas, regiones o hacia fuera de AWS. |

El mayor error de coste es **olvidar la instancia de replicación encendida**. También cuenta la versión del origen: una instancia de RDS en una versión fuera del soporte estándar (como MySQL 8.0 desde el 31 de julio de 2026) añade el cargo de **RDS Extended Support** por vCPU y hora. Los precios por región se consultan en la página de precios de DMS y en la AWS Pricing Calculator.

---

## 11. Ideas clave

- DMS se compone de una instancia de replicación, dos puntos de enlace y una tarea; la carga completa + CDC reduce la inactividad al corte.
- En MySQL, el CDC requiere *binlog* en formato `ROW` con imagen `FULL`, retención suficiente y un usuario con privilegios de replicación.
- En las migraciones heterogéneas, DMS Schema Conversion evalúa y convierte el esquema; las reglas de transformación ajustan nombres y tipos de datos.
- La tarea migra datos: las claves ajenas y los disparadores se desactivan durante la carga y se restablecen en el corte.
- La validación fila a fila y la métrica `CDCLatencyTarget` indican cuándo es seguro hacer el corte.

## 12. Preguntas de autoevaluación

1. Una tarea de DMS en modo carga completa + CDC termina la carga, pero no replica ningún cambio posterior. ¿Qué parámetros del origen revisarías?

    ??? success "Solución"

        Que el registro binario esté activo (copias de seguridad automáticas en RDS), que el grupo de parámetros tenga `binlog_format = ROW` y `binlog_row_image = FULL` y se haya reiniciado la instancia, que la retención del binlog sea suficiente y que el usuario de DMS tenga `REPLICATION CLIENT` y `REPLICATION SLAVE`.

2. ¿Por qué hay que retirar las claves ajenas del destino antes de iniciar la carga completa?

    ??? success "Solución"

        Porque DMS carga las tablas en paralelo y sin un orden garantizado: una fila hija puede llegar antes que la fila padre, y la clave ajena la rechazaría.

3. ¿Qué métrica de CloudWatch consultarías para decidir el momento del corte y qué valor esperarías?

    ??? success "Solución"

        `CDCLatencyTarget`, que debe estar próxima a cero, junto con `CDCIncomingChanges` a cero.

4. Una columna `TINYINT(1)` de MySQL se convierte en `BOOLEAN` en PostgreSQL. ¿Qué problema puede causar en la validación y cómo lo evitarías con DMS Schema Conversion?

    ??? success "Solución"

        La validación compara los valores del origen (0 y 1) con los del destino (`false` y `true`) y los marca como diferentes. Se evita con una regla de transformación `change-data-type` que convierta la columna a `SMALLINT`.

---

## Para saber más

??? info "MySQL autogestionado como origen (local o en EC2)"

    Parámetros en `my.cnf`:

    | Parámetro | Valor requerido |
    |---|---|
    | `server_id` | 1 o mayor |
    | `log-bin` | Ruta del registro binario (activa el *binlog*) |
    | `binlog_format` | `ROW` |
    | `binlog_row_image` | `FULL` |
    | `binlog_expire_logs_seconds` | 86400 (1 día) o más, en MySQL 8.0 y posteriores |
    | `binlog_checksum` | `NONE`, solo con versiones de DMS 3.4.7 o anteriores |
    | `log_slave_updates` | `TRUE`, si el origen es una réplica de lectura |

    ```ini
    [mysqld]
    server_id                  = 1
    log-bin                    = /var/log/mysql/mysql-bin
    binlog_format              = ROW
    binlog_row_image           = FULL
    binlog_expire_logs_seconds = 86400
    ```

??? info "Limitaciones del CDC con MySQL"

    - **DDL durante el CDC:** se replican `CREATE TABLE`, `ADD COLUMN`, `DROP COLUMN`, cambios de tipo y renombrado de columnas. **No** se replican `DROP TABLE` ni `RENAME TABLE`.
    - **Columnas generadas** (`VIRTUAL`, `GENERATED ALWAYS`): sus cambios no se capturan.
    - **LOB:** si la tarea no incluye LOB, no se migran las columnas `MEDIUMTEXT`, `LONGTEXT`, `MEDIUMBLOB` ni `LONGBLOB`.
    - **Tablas sin clave primaria:** DMS necesita identificar cada fila para aplicar actualizaciones y borrados. Conviene añadir una clave primaria antes de migrar.
    - **Ficheros binlog muy grandes** (más de 4 GB) pueden hacer fallar la tarea.

??? info "Evaluación previa a la migración"

    Las **evaluaciones previas a la migración** (*premigration assessments*) analizan la tarea antes de ejecutarla y avisan de problemas: tipos de datos no admitidos, tablas sin clave primaria, LOB o parámetros de CDC incorrectos. Sus resultados se guardan en S3.

??? info "Versión del motor y DMS Serverless"

    A noviembre de 2026, la versión por defecto del motor de DMS es la 3.5.4 y la más reciente es la 3.6.1; la versión determina los motores y funciones disponibles.

    En lugar de una instancia de replicación, se configura un mínimo y un máximo de **DCU** (*DMS Capacity Units*; 1 DCU = 2 GB de RAM), de 1 a 384. DMS aprovisiona la capacidad, la escala según la carga y factura por hora y DCU consumida.

??? info "Pares de motores de DMS Schema Conversion"

    | Origen | Destinos admitidos |
    |---|---|
    | Oracle | Aurora/RDS PostgreSQL, Aurora/RDS MySQL, Amazon Redshift |
    | SQL Server | Aurora/RDS PostgreSQL, Aurora/RDS MySQL |
    | PostgreSQL | Aurora/RDS MySQL |
    | MySQL | Aurora/RDS PostgreSQL |
    | IBM Db2 (LUW y z/OS) | Aurora/RDS PostgreSQL |
    | SAP ASE | Aurora/RDS PostgreSQL |

    Para algunos orígenes (Oracle, SQL Server, Db2, SAP ASE hacia PostgreSQL) ofrece además conversión asistida por **IA generativa** para los objetos que las reglas no convierten.

??? info "Migraciones homogéneas de DMS"

    Para migraciones entre el **mismo motor** hacia Amazon RDS o Aurora (MySQL, PostgreSQL, MongoDB), DMS ofrece las **migraciones de datos homogéneas**, que usan las **herramientas nativas** del motor en un entorno sin servidor.

    - Admiten carga completa, replicación continua y ambas, y migran también funciones y procedimientos.
    - No incluyen validación de datos ni admiten reglas de transformación.
    - Se pagan por hora mientras dura la migración.

    | Necesidad en una migración MySQL → RDS for MySQL | Opción |
    |---|---|
    | Control fino de tablas, transformaciones y validación | Tarea de DMS clásica (instancia o Serverless) |
    | Migrar todo, incluidos procedimientos, sin gestionar capacidad | Migración homogénea de DMS |
    | Sin DMS | Volcado inicial + replicación nativa (documento 6.1) |

??? info "Replicación bidireccional con DMS"

    DMS puede mantener sincronizadas dos bases de datos en ambos sentidos con **dos tareas**, una de A a B y otra de B a A, cada una con la **prevención de bucles** activada en sus ajustes:

    ```json
    "LoopbackPreventionSettings": {
      "EnableLoopbackPrevention": true,
      "SourceSchema": "LOOP-DATA",
      "TargetSchema": "loop-data"
    }
    ```

    La tarea opuesta intercambia los dos esquemas. Se admite con Oracle, SQL Server, MySQL, PostgreSQL y Aurora. Limitaciones:

    - No es una solución multimaestro: **no detecta ni resuelve conflictos**. Cada dato debe modificarse en un solo extremo, y la validación debe activarse en ambas tareas.
    - Solo evita los bucles de las sentencias DML; el DDL debe filtrarse en una de las tareas.
    - No admite la aplicación por lotes (`BatchApplyEnabled` a `false`).

---

## Referencias

- AWS. *What is AWS Database Migration Service?* <https://docs.aws.amazon.com/dms/latest/userguide/Welcome.html>
- AWS. *Using a MySQL-compatible database as a source for AWS DMS*. <https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Source.MySQL.html>
- AWS. *Sources for AWS DMS* (incluye las versiones admitidas por DMS Schema Conversion). <https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Introduction.Sources.html>
- AWS. *Converting database schemas using DMS Schema Conversion*. <https://docs.aws.amazon.com/dms/latest/userguide/CHAP_SchemaConversion.html>
- AWS. *Prerequisites for DMS Schema Conversion*. <https://docs.aws.amazon.com/dms/latest/userguide/set-up.html>
- AWS. *Transformation rules in DMS Schema Conversion*. <https://docs.aws.amazon.com/dms/latest/userguide/schema-conversion-transformation-rules.html>
- AWS. *Saving and applying your converted code in DMS Schema Conversion*. <https://docs.aws.amazon.com/dms/latest/userguide/schema-conversion-save-apply.html>
- AWS. *Setting up a network for DMS Schema Conversion*. <https://docs.aws.amazon.com/dms/latest/userguide/instance-profiles-network.html>
- AWS. *Working with AWS DMS tasks: bidirectional replication*. <https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Task.CDC.html>
- AWS. *AWS DMS Serverless components*. <https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Serverless.Components.html>
- AWS. *Migrating databases to their Amazon RDS equivalents with AWS DMS* (migraciones homogéneas). <https://docs.aws.amazon.com/dms/latest/userguide/data-migrations.html>
- AWS. *AWS DMS release notes*. <https://docs.aws.amazon.com/dms/latest/userguide/CHAP_ReleaseNotes.html>
- AWS. *AWS Database Migration Service pricing*. <https://aws.amazon.com/dms/pricing/>
- AWS. *MySQL on Amazon RDS versions* (fin del soporte estándar de MySQL 8.0). <https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/MySQL.Concepts.VersionMgmt.html>
