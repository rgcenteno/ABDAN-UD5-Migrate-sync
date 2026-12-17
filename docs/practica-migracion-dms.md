# Práctica evaluable: migración de MySQL a PostgreSQL con DMS Schema Conversion y AWS DMS

- **Módulo:** Administración de bases de datos y almacenamiento en la nube
- **Curso de especialización:** Recursos y Servicios en la Nube
- **Plataforma:** cuenta de AWS de la empresa · Consola de administración de AWS · región **eu-south-2 (España)**
- **Duración estimada:** 2 horas y 45 minutos. Unos 30 minutos son esperas de aprovisionamiento, que se aprovechan para avanzar en otros pasos.

## 1. Introducción

Una migración heterogénea traslada datos entre motores distintos y exige resolver tres cuestiones: la conversión del esquema, el traslado de los datos y la demostración de que el resultado es íntegro. En esta práctica se migra la base de datos `ud5`, almacenada en **Amazon RDS for MySQL 8.4**, a **Amazon RDS for PostgreSQL 17**, con las dos herramientas que AWS ofrece para ello:

1. **DMS Schema Conversion** convierte el esquema: evalúa el origen, aplica **reglas de transformación** que ajustan nombres y tipos de datos, y crea las tablas en el destino.
2. **AWS DMS** traslada los datos con una **carga completa** seguida de la **captura de datos de cambios** (CDC), de modo que el origen puede seguir recibiendo escrituras hasta la **conmutación**. La **validación** de DMS y una suma de comprobación independiente demuestran que el resultado es íntegro.

Todos los recursos se crean en las subredes privadas de `vpc-abdan`, sin exposición a Internet, y todas las conexiones con las bases de datos usan TLS.

## 2. Objetivos

Al finalizar la práctica, el alumnado será capaz de:

1. Crear los roles IAM y los usuarios de base de datos que necesitan DMS y DMS Schema Conversion, con los permisos mínimos.
2. Convertir un esquema de MySQL a PostgreSQL con DMS Schema Conversion: evaluar, aplicar reglas de transformación, convertir y aplicar.
3. Configurar y ejecutar una tarea de DMS con carga completa, CDC y validación.
4. Realizar la conmutación: detener la replicación y restablecer las claves ajenas y las secuencias.
5. Verificar la integridad final mediante recuentos y sumas de comprobación.

## 3. Requisitos previos

- Un usuario de la cuenta de AWS de la empresa con permisos para IAM, EC2, RDS, DMS, Secrets Manager, S3 y CloudWatch.
- Región **eu-south-2 (España)** en todos los pasos.
- La infraestructura común de la cuenta, desplegada por el profesorado: la VPC `vpc-abdan` y el grupo de subredes de RDS `abdan-grupo-subredes-rds`.
- El archivo de volcado `00-ud5.sql` y el resto de contenido de la carpeta `scripts/` que se pueden revisar y descargar desde este [enlace](https://github.com/rgcenteno/ABDAN-UD5-Migrate-sync/tree/main/docs/scripts).

!!! warning "Versión del origen y costes"
    El origen es **RDS for MySQL 8.4**, que DMS admite a partir de la versión 3.5.4 del motor. La lista de orígenes de DMS Schema Conversion solo nombra MySQL hasta la 8.0, aunque indica que admite todas las versiones de Amazon RDS que figuran como origen de DMS.

    Todos los recursos de la práctica tienen coste. Siga el apartado 8 para eliminarlos al terminar.

### Nombres de los recursos

Todos los recursos de AWS que cree se llaman `$username-abdan-<recurso>`, donde `$username` es la primera letra de su nombre, la primera letra de su primer apellido y su segundo apellido completo, en minúsculas y sin tildes ni eñes. Por ejemplo, Rafael González Centeno usa `rgcenteno`, y su instancia de origen se llama `rgcenteno-abdan-mysql`. Los **roles IAM** de esta práctica se llaman `$username-abdan-ud5-2-<rol>`.

Hay dos excepciones: los roles de servicio `dms-vpc-role` y `dms-cloudwatch-logs-role`, cuyo nombre fija DMS, y los recursos comunes que ya existen (`vpc-abdan` y `abdan-grupo-subredes-rds`).

Los nombres de los elementos de la consola se indican en inglés porque las traducciones pueden variar. Las contraseñas deben contener solo letras y números; no las incluya en la memoria.

## 4. Base de datos de origen

El volcado contiene 9 tablas InnoDB y 2.142 filas, sin vistas, disparadores ni rutinas.

| Tabla                | Filas | Particularidad para la migración                |
| -------------------- | -----:| ----------------------------------------------- |
| `aux_countries`      | 246   | `INT UNSIGNED` y `AUTO_INCREMENT`               |
| `aux_rol`            | 3     | Texto con caracteres no ASCII y saltos de línea |
| `aux_rol_trabajador` | 6     | `AUTO_INCREMENT`                                |
| `categoria`          | 15    | Clave ajena reflexiva                           |
| `log`                | 3     | Clave primaria compuesta                        |
| `producto`           | 1.023 | `INT UNSIGNED`, `DECIMAL` y clave `UNIQUE`      |
| `proveedor`          | 101   | Clave primaria `VARCHAR`                        |
| `trabajadores`       | 742   | `TINYINT(1)` y columnas con mayúsculas          |
| `usuario_sistema`    | 3     | `DATETIME` y clave `UNIQUE`                     |

DMS traslada datos, pero no el modelo relacional completo, y tampoco garantiza el orden de carga de las tablas. Por eso, cada herramienta se ocupa de una parte:

| Momento                   | Objetos                                                   | Responsable                                        |
| ------------------------- | --------------------------------------------------------- | -------------------------------------------------- |
| Antes de la carga         | Esquema completo: tablas, claves, índices y claves ajenas | DMS Schema Conversion con reglas de transformación |
| Antes de la carga         | Permisos de `dms_target` y retirada de las claves ajenas  | `02-destino-preparar-carga.sql`                    |
| Durante la carga          | Filas y cambios                                           | Tarea de DMS en modo **Do nothing**                |
| Después de la conmutación | Claves ajenas y secuencias                                | `03-destino-postcarga.sql`                         |

La conversión automática se ajusta con estas **reglas de transformación**, incluidas en `reglas-conversion.json`:

??? note "Ver fichero `reglas-conversion.json`"
    ```js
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
        },
        {
          "rule-id": 3, "rule-type": "transformation", "rule-name": "aux-countries-id-bigint",
          "rule-action": "change-data-type", "rule-target": "column",
          "object-locator": { "schema-name": "ud5", "table-name": "aux_countries", "column-name": "id" },
          "data-type": { "type": "BIGINT" }
        },
        {
          "rule-id": 4, "rule-type": "transformation", "rule-name": "producto-id-bigint",
          "rule-action": "change-data-type", "rule-target": "column",
          "object-locator": { "schema-name": "ud5", "table-name": "producto", "column-name": "id_producto" },
          "data-type": { "type": "BIGINT" }
        },
        {
          "rule-id": 5, "rule-type": "transformation", "rule-name": "id-country-bigint",
          "rule-action": "change-data-type", "rule-target": "column",
          "object-locator": { "schema-name": "ud5", "table-name": "%", "column-name": "id_country" },
          "data-type": { "type": "BIGINT" }
        },
        {
          "rule-id": 6, "rule-type": "transformation", "rule-name": "last-date-timestamp0",
          "rule-action": "change-data-type", "rule-target": "column",
          "object-locator": { "schema-name": "ud5", "table-name": "usuario_sistema", "column-name": "last_date" },
          "data-type": { "type": "TIMESTAMP", "precision": 0 }
        }
      ]
    }
    ```

| Regla                                        | Motivo                                                                                                                                           |
| -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| Columnas en minúsculas                       | `trabajadores` tiene columnas con mayúsculas (`salarioBruto`, `retencionIRPF`). En PostgreSQL obligarían a usar comillas en todas las consultas. |
| `trabajadores.activo` → `SMALLINT`           | `TINYINT(1)` podría convertirse en `BOOLEAN`, y la validación compararía `1` con `true`.                                                         |
| Columnas `INT UNSIGNED` → `BIGINT`           | El rango de un `INTEGER` de PostgreSQL no cubre el de un entero sin signo de MySQL.                                                              |
| `usuario_sistema.last_date` → `TIMESTAMP(0)` | `DATETIME` de MySQL no guarda fracciones de segundo; así coinciden los valores al validar.                                                       |

## 5. Arquitectura

![Arquitectura de la migración de RDS for MySQL a RDS for PostgreSQL con DMS Schema Conversion y AWS DMS](img/arquitectura-dms-postgres.png)

**Figura 1.** Arquitectura de la práctica. DMS Schema Conversion y la instancia de replicación de DMS se conectan a las dos bases de datos desde el grupo `$username-abdan-dms-sg`. La instancia de administración carga los datos y ejecuta las comprobaciones.

La práctica se realiza en `vpc-abdan` (`10.0.0.0/16`), que el profesorado mantiene desplegada en la cuenta. Es común a todo el grupo: no modifique sus subredes, tablas de rutas ni endpoints. Todos los recursos de la práctica van en sus subredes privadas (`PrivateSubnet`, `PrivateSubnet2` y `PrivateSubnet3`). Salen a Internet por el NAT Gateway, y a Amazon S3 por el endpoint de puerta de enlace de la VPC, como se explica en el apartado [Conectividad privada](07-seguridad-monitorizacion-auditoria.md#5-conectividad-privada).

!!! example "Evidencias para la entrega"
    A lo largo de la práctica encontrará **nueve avisos como este**, numerados de **C1** a **C9**. Cada uno indica una captura que debe hacer **en ese momento**, porque después los recursos cambian o se eliminan. Guarde cada captura con su número (`C1.png`, `C2.png`…) y péguelas en orden en la memoria (apartado 9).

    Para capturar una zona de la pantalla: **Windows**, `Windows + Mayús + S`; **macOS**, `Cmd + Mayús + 4`; **Linux**, la tecla `Impr Pant` o la herramienta de capturas del escritorio. No incluya contraseñas en ninguna captura.

---

## Parte I. Permisos y almacenamiento (25 minutos)

### Paso 1. Crear los roles IAM

Obtenga el identificador de la cuenta en el menú superior derecho; se usa en las políticas como `<id-cuenta>`. En **IAM > Roles > Create role**, cree estos roles:

| Rol                           | Entidad de confianza                  | Permisos                                                                                 |
| ----------------------------- | ------------------------------------- | ---------------------------------------------------------------------------------------- |
| `$username-abdan-ud5-2-sc`    | **Custom trust policy** (véase abajo) | Política insertada `sc-secretos-y-bucket`                                                |
| `$username-abdan-ud5-2-admin` | **AWS service > EC2**                 | Política administrada `AmazonSSMManagedInstanceCore` y política insertada `bucket-admin` |

`$username-abdan-ud5-2-sc` es el rol que asume DMS Schema Conversion para leer los secretos con las credenciales de las bases de datos y para guardar sus resultados en el *bucket*. `$username-abdan-ud5-2-admin` es el rol de la instancia de administración: le permite usar Session Manager y leer los *scripts* del *bucket*.

La política de confianza de `$username-abdan-ud5-2-sc` es:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "dms.amazonaws.com" },
      "Action": "sts:AssumeRole"
    }
  ]
}
```

Cree las políticas insertadas en **Add permissions > Create inline policy > JSON**. Escriba su `$username` real en los ARN: IAM no sustituye variables.

La política `sc-secretos-y-bucket` concede los permisos sobre los objetos de todo el *bucket*, y no solo del prefijo `sc/`, porque la consola comprueba al crear el proyecto que el rol puede escribir en el *bucket* y rechaza un permiso limitado a un prefijo.

El *bucket* se creará en el paso 3 en el **espacio de nombres regional de la cuenta**, por lo que su nombre completo será `$username-abdan-migracion-<id-cuenta>-eu-south-2-an`. Es el nombre que debe figurar en los ARN.

=== "sc-secretos-y-bucket"

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Sid": "LeerSecretosDeLaConversion",
          "Effect": "Allow",
          "Action": ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"],
          "Resource": "arn:aws:secretsmanager:eu-south-2:<id-cuenta>:secret:$username-abdan-sc-*"
        },
        {
          "Sid": "BucketDeLaConversion",
          "Effect": "Allow",
          "Action": ["s3:ListBucket", "s3:GetBucketLocation", "s3:GetBucketVersioning"],
          "Resource": "arn:aws:s3:::$username-abdan-migracion-<id-cuenta>-eu-south-2-an"
        },
        {
          "Sid": "ObjetosDeLaConversion",
          "Effect": "Allow",
          "Action": ["s3:PutObject", "s3:GetObject", "s3:GetObjectVersion"],
          "Resource": "arn:aws:s3:::$username-abdan-migracion-<id-cuenta>-eu-south-2-an/*"
        }
      ]
    }
    ```

=== "bucket-admin"

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Action": "s3:ListBucket",
          "Resource": "arn:aws:s3:::$username-abdan-migracion-<id-cuenta>-eu-south-2-an"
        },
        {
          "Effect": "Allow",
          "Action": ["s3:GetObject", "s3:PutObject"],
          "Resource": "arn:aws:s3:::$username-abdan-migracion-<id-cuenta>-eu-south-2-an/*"
        }
      ]
    }
    ```

DMS necesita además dos roles de servicio con nombre fijo, uno por cuenta: `dms-vpc-role` (política `AmazonDMSVPCManagementRole`) y `dms-cloudwatch-logs-role` (política `AmazonDMSCloudWatchLogsRole`). Compruebe en **IAM > Roles** que existen. Si no existen, avise al profesorado: no los cree con otro nombre, porque DMS los busca por nombre.

### Paso 2. Crear los grupos de seguridad

En **VPC > Security groups**, cree estos grupos en `vpc-abdan`. Cree primero `$username-abdan-admin-sg` y `$username-abdan-dms-sg`, ya que los demás hacen referencia a ellos.

| Grupo                         | Regla de entrada | Origen                                                |
| ----------------------------- | ---------------- | ----------------------------------------------------- |
| `$username-abdan-admin-sg`    | Ninguna          | —                                                     |
| `$username-abdan-dms-sg`      | Ninguna          | —                                                     |
| `$username-abdan-mysql-sg`    | TCP 3306         | `$username-abdan-admin-sg` y `$username-abdan-dms-sg` |
| `$username-abdan-postgres-sg` | TCP 5432         | `$username-abdan-admin-sg` y `$username-abdan-dms-sg` |

`$username-abdan-dms-sg` lo usan tanto la instancia de replicación como DMS Schema Conversion: ambos se conectan a las bases de datos desde ese grupo.

### Paso 3. Crear el bucket y subir los ficheros

En **S3 > Create bucket**, cree el *bucket* `$username-abdan-migracion` con estos valores:

| Parámetro               | Valor                                       |
| ----------------------- | ------------------------------------------- |
| Espacio de nombres      | Espacio de nombres regional                 |
| Object Ownership        | ACLs disabled                               |
| Block all public access | Activado                                    |
| Bucket Versioning       | **Enable** (lo exige DMS Schema Conversion) |
| Default encryption      | SSE-S3                                      |

En el espacio de nombres regional, solo se escribe el **prefijo** `$username-abdan-migracion`. La consola añade automáticamente un sufijo con el identificador de la cuenta, la región y `-an`, de modo que el nombre completo queda así:

```text
$username-abdan-migracion-<id-cuenta>-eu-south-2-an
```

Ese nombre está reservado para la cuenta: ninguna otra cuenta de AWS puede crear un *bucket* con él. El sufijo cuenta para el límite de 63 caracteres del nombre. Anote el nombre completo, que se usa en los pasos 8 y 13.

A continuación, descargue en su equipo el paquete de certificados de la región, `https://truststore.pki.rds.amazonaws.com/eu-south-2/eu-south-2-bundle.pem`, y suba al *bucket*:

- `00-ud5.sql` y `eu-south-2-bundle.pem`, bajo el prefijo `entrada/`.
- El contenido de `scripts/`, bajo el prefijo `scripts/`.

El prefijo `sc/` lo utilizará DMS Schema Conversion.

![Prefijos de la raíz del bucket tras subir los ficheros](img/carpeta-s3.png)

**Figura 2.** Contenido de la raíz del *bucket*.

## Parte II. Bases de datos e instancia de replicación (40 minutos)

Las instancias de RDS y la de replicación tardan entre 10 y 15 minutos en estar disponibles. Lance las tres (pasos 5, 6 y 7) seguidas y, mientras se crean, continúe con los pasos siguientes.

### Paso 4. Crear el grupo de parámetros de MySQL

En **RDS > Parameter groups**, cree `$username-abdan-mysql84-params`, con motor **MySQL Community**, familia `mysql8.4` y DB Parameter Group. Edite el grupo y establezca:

| Parámetro                  | Valor  | Finalidad                                                                    |
| -------------------------- | ------ | ---------------------------------------------------------------------------- |
| `binlog_format`            | `ROW`  | Captura de cambios por DMS                                                   |
| `binlog_row_image`         | `full` | Imagen completa de cada fila                                                 |
| `require_secure_transport` | `0`    | Admite conexiones sin TLS, que solo necesita DMS Schema Conversion (paso 12) |

> DMS Schema Conversion no puede conectarse a MySQL con TLS (véase el paso 12). Por eso el servidor no exige TLS a todas las conexiones, sino a cada usuario: `dms_user` se crea con `REQUIRE SSL` en el paso 9.

### Paso 5. Crear la instancia de origen

En **RDS > Databases > Create database**, elija **Full configuration** y **MySQL**:

| Parámetro              | Valor                                          |
| ---------------------- | ---------------------------------------------- |
| Engine version         | MySQL 8.4 (última versión secundaria ofrecida) |
| Template               | Dev/Test                                       |
| Deployment             | Single-AZ, una instancia                       |
| DB instance identifier | `$username-abdan-mysql`                        |
| Master username        | `admin`                                        |
| Credentials            | Self managed                                   |
| Instance class         | `db.t3.micro`                                  |
| Storage                | General Purpose, 20 GiB, sin autoescalado      |
| VPC y DB subnet group  | `vpc-abdan` y `abdan-grupo-subredes-rds`       |
| Public access          | No                                             |
| VPC security group     | `$username-abdan-mysql-sg` (retire `default`)  |
| Initial database name  | `ud5`                                          |
| DB parameter group     | `$username-abdan-mysql84-params`               |
| Automated backups      | Activados, retención de 1 día                  |
| Encryption             | Activado, clave `aws/rds`                      |
| Enhanced Monitoring    | Desactivado                                    |
| Deletion protection    | Desactivado                                    |

> Las copias de seguridad automáticas no son opcionales: en RDS for MySQL activan el registro binario que necesita el CDC.

### Paso 6. Crear la instancia de destino

En **Create database**, elija **Full configuration** y **PostgreSQL**:

| Parámetro                                  | Valor                                              |
| ------------------------------------------ | -------------------------------------------------- |
| Engine version                             | PostgreSQL 17 (última versión secundaria ofrecida) |
| Template                                   | Dev/Test                                           |
| Deployment                                 | Single-AZ, una instancia                           |
| DB instance identifier                     | `$username-abdan-postgres`                         |
| Master username                            | `adminud5`                                         |
| Credentials                                | Self managed                                       |
| Instance class                             | `db.t3.micro`                                      |
| Storage                                    | General Purpose, 20 GiB, sin autoescalado          |
| VPC y DB subnet group                      | `vpc-abdan` y `abdan-grupo-subredes-rds`           |
| Public access                              | No                                                 |
| VPC security group                         | `$username-abdan-postgres-sg` (retire `default`)   |
| Initial database name                      | `ud5`                                              |
| Encryption                                 | Activado, clave `aws/rds`                          |
| Enhanced Monitoring y Performance Insights | Desactivados                                       |
| Deletion protection                        | Desactivado                                        |

No hace falta un grupo de parámetros propio: en RDS for PostgreSQL 17, el grupo predeterminado ya rechaza las conexiones sin TLS (`rds.force_ssl = 1`).

### Paso 7. Preparar DMS: grupo de subredes, instancia de replicación y certificado

**Grupo de subredes.** En **DMS > Subnet groups**, cree `$username-abdan-dms-subredes` en `vpc-abdan` con las tres subredes privadas. DMS no puede usar el grupo de subredes de RDS: necesita uno propio, que compartirán DMS Schema Conversion y la instancia de replicación.

**Instancia de replicación.** En **DMS > Provisioned instances > Create replication instance**, cree la instancia:

| Parámetro                | Valor                                       |
| ------------------------ | ------------------------------------------- |
| Name                     | `$username-abdan-dms-ri`                    |
| Instance class           | `dms.t3.small`                              |
| Engine version           | La predeterminada, siempre 3.5.4 o superior |
| High Availability        | Dev or test workload (Single-AZ)            |
| Allocated storage        | 50 GiB                                      |
| Replication subnet group | `$username-abdan-dms-subredes`              |
| Public accessible        | Desactivado                                 |
| VPC security group       | `$username-abdan-dms-sg`                    |

!!! warning "Grupo de seguridad de la instancia de replicación"
    El campo **VPC security group** está en una sección plegada del asistente (**Advanced settings** o **Connectivity and security**). Si no se despliega, la instancia se crea con el grupo `default`, y en el paso 16 la prueba de conexión fallará por tiempo de espera. Compruebe el grupo en el detalle de la instancia; si es `default`, cámbielo con **Modify**, marcando **Apply changes immediately**.

    Los *endpoints* no tienen grupo de seguridad propio: la prueba de conexión y la tarea se ejecutan desde la instancia de replicación, con su grupo.

**Certificado.** En **DMS > Certificates > Import certificate**, importe `eu-south-2-bundle.pem` desde su equipo con el identificador `$username-abdan-rds-ca`. Lo usarán los *endpoints* de la tarea (paso 16) para validar el certificado de las bases de datos.

### Paso 8. Crear la instancia de administración

1. En **EC2 > Launch instance**, cree `$username-abdan-admin` con **Amazon Linux 2023**, tipo `t3.micro` y **Proceed without a key pair**: el acceso se hace con Session Manager.
2. En la configuración de red, seleccione `vpc-abdan`, la subred `PrivateSubnet`, **Auto-assign public IP: Disable** y el grupo `$username-abdan-admin-sg`.
3. En **Advanced details > IAM instance profile**, elija `$username-abdan-ud5-2-admin`.
4. Cuando la instancia supere las comprobaciones de estado **y las dos bases de datos estén disponibles**, conéctese con **Connect > Session Manager**.
5. Ejecute los siguientes comandos, sustituyendo los valores entre ángulos:

```bash
bash
sudo -iu ec2-user

cat >> ~/.bashrc <<'FIN'
export AWS_DEFAULT_REGION=eu-south-2
export username=<su-username>
export BUCKET=$username-abdan-migracion-<id-cuenta>-eu-south-2-an
export MYSQL_HOST=<endpoint-de-la-instancia-mysql>
export PG_HOST=<endpoint-de-la-instancia-postgres>
export CA=$HOME/ud5/eu-south-2-bundle.pem
alias my='mysql -h $MYSQL_HOST -u admin -p --ssl-ca=$CA --ssl-verify-server-cert --default-character-set=utf8mb4'
alias pg='psql "host=$PG_HOST port=5432 dbname=ud5 user=adminud5 sslmode=verify-full sslrootcert=$CA"'
FIN

source ~/.bashrc

sudo dnf install -y mariadb105 postgresql17
mkdir -p ~/ud5/evidencias && cd ~/ud5
aws s3 cp s3://$BUCKET/entrada/ . --recursive
aws s3 cp s3://$BUCKET/scripts/ . --recursive
```

Los *endpoints* de las bases de datos figuran en **RDS > Databases**, en la pestaña **Connectivity & security** de cada instancia.

> Si `postgresql17` no está disponible, consulte `dnf list 'postgresql1*'` e instale la versión más reciente. La instancia no tiene IP pública: Session Manager y los repositorios se alcanzan a través del NAT Gateway, y el *bucket*, a través del endpoint de S3.

!!! tip
    Si al ejecutar `source ~/.bashrc` aparece un error de sintaxis o no se definen las variables, edite el fichero con `nano ~/.bashrc` y escriba las variables manualmente al final.

`my` y `pg` son dos alias: abren el cliente de MySQL y el de PostgreSQL con TLS y validación del certificado. Cada ejecución solicita la contraseña del usuario maestro correspondiente.

### Paso 9. Cargar y preparar el origen

Se carga la base de datos y se crean en MySQL dos usuarios: `dms_user`, para la tarea de DMS, y `sc_user`, para DMS Schema Conversion. Sus contraseñas se leen en las variables de sesión `CLAVE_DMS` y `CLAVE_SC`. Ejecute este paso y los siguientes desde `~/ud5`, en la misma sesión si es posible, ya que las variables no se conservan entre sesiones. Anote las contraseñas en un lugar seguro: se usarán de nuevo en los secretos y en los *endpoints*.

=== "Comandos bash"

    ```bash
    my ud5 < 00-ud5.sql
    echo "Contraseña de dms_user:"; read -rs CLAVE_DMS; echo
    echo "Contraseña de sc_user:";  read -rs CLAVE_SC;  echo
    sed -e "s/<CLAVE_DMS>/$CLAVE_DMS/" -e "s/<CLAVE_SC>/$CLAVE_SC/" 00-fuente-usuario-dms.sql | my
    ```

=== "Fichero 00-fuente-usuario-dms.sql"

    ```sql
    --8<-- "docs/scripts/00-fuente-usuario-dms.sql"
    ```

Las dos cuentas solo se admiten desde la VPC (`10.0.%`). `dms_user` exige TLS (`REQUIRE SSL`); `sc_user` no puede exigirlo, porque DMS Schema Conversion solo se conecta a MySQL sin cifrar. Sus privilegios son los mínimos que documenta AWS:

| Usuario    | Privilegio                                 | Justificación                               |
| ---------- | ------------------------------------------ | ------------------------------------------- |
| `dms_user` | `SELECT` sobre `ud5.*`                     | Lectura de la carga completa                |
| `dms_user` | `REPLICATION CLIENT` y `REPLICATION SLAVE` | Lectura del registro binario para CDC       |
| `sc_user`  | `SELECT` y `SHOW VIEW` sobre `*.*`         | Lectura de los metadatos para la conversión |

Registre la línea base del origen, que se comparará con el destino al final:

```bash
my -N -B ud5 < 04-integridad-mysql.sql | LC_ALL=C sort > evidencias/base-mysql.tsv
cat evidencias/base-mysql.tsv
```

El resultado debe mostrar las 9 tablas y los recuentos del apartado 4.

### Paso 10. Preparar el destino

Se crea en PostgreSQL el usuario `dms_target`, que utilizará la tarea de DMS. El esquema `ud5` y sus tablas los creará DMS Schema Conversion en la parte III.

=== "Comandos bash"

    ```bash
    pg -v clave_dms="$CLAVE_DMS" -f 01-destino-preparacion.sql
    pg -c "SELECT ssl, version FROM pg_stat_ssl WHERE pid = pg_backend_pid();"
    ```

=== "01-destino-preparacion.sql"

    ```sql
    --8<-- "docs/scripts/01-destino-preparacion.sql"
    ```

La sesión debe indicar `ssl = t`. Compruebe ahora que el servidor rechaza las conexiones sin TLS:

```bash
psql "host=$PG_HOST port=5432 dbname=ud5 user=adminud5 sslmode=disable" -c "SELECT 1;"
```

El resultado debe ser un error `FATAL` similar a `no pg_hba.conf entry for host "...", user "adminud5", database "ud5", no encryption`.

!!! example "CAPTURA C1 para la entrega: TLS obligatorio en PostgreSQL"
    **Qué debe verse:** la sesión con `ssl = t` y el error `FATAL … no encryption` de la conexión sin TLS.

    **Cómo:** haga la captura de la ventana del terminal de Session Manager, con los comandos y su salida visibles. Guárdela como `C1.png`.

## Parte III. Conversión del esquema con DMS Schema Conversion (40 minutos)

### Paso 11. Guardar las credenciales en Secrets Manager

DMS Schema Conversion no admite credenciales escritas en el proyecto: las lee de Secrets Manager. En **Secrets Manager > Store a new secret**, cree dos secretos de tipo **Other type of secret**, con los pares clave-valor `username` y `password` y la clave de cifrado `aws/secretsmanager`:

| Secret name                  | `username` | `password`                  |
| ---------------------------- | ---------- | --------------------------- |
| `$username-abdan-sc-origen`  | `sc_user`  | La contraseña de `CLAVE_SC` |
| `$username-abdan-sc-destino` | `adminud5` | La contraseña de `adminud5` |

> DMS Schema Conversion necesita en el destino un usuario con el rol `rds_superuser`, que solo tiene el usuario maestro de la instancia. Por eso el secreto de destino usa `adminud5`.

Deje la rotación automática desactivada: la práctica dura una sesión.

### Paso 12. Crear el perfil de instancia y los proveedores de datos

**Perfil de instancia.** En **DMS > Convert or migrate to managed > Instance profiles > Create instance profile**, configure:

| Parámetro                            | Valor                          |
| ------------------------------------ | ------------------------------ |
| Name                                 | `$username-abdan-sc-perfil`    |
| Network type                         | IPv4                           |
| Virtual private cloud (VPC) for IPv4 | `vpc-abdan`                    |
| Subnet group                         | `$username-abdan-dms-subredes` |
| VPC security groups                  | `$username-abdan-dms-sg`       |
| Public IP / Publicly accessible      | No                             |

El perfil fija **dónde se ejecuta** la conversión: en las subredes privadas de `vpc-abdan` y con el grupo `$username-abdan-dms-sg`, que es el que admiten los grupos de las bases de datos.

**Proveedores de datos.** En **DMS > Convert or migrate to managed > Data providers > Create data provider**, cree los dos proveedores con el propósito **Schema conversion**, introduciendo los datos manualmente:

| Parámetro                      | Origen                                | Destino                                  |
| ------------------------------ | ------------------------------------- | ---------------------------------------- |
| Name                           | `$username-abdan-prov-mysql`          | `$username-abdan-prov-postgres`          |
| Engine type                    | MySQL                                 | PostgreSQL                               |
| Server name                    | *Endpoint* de `$username-abdan-mysql` | *Endpoint* de `$username-abdan-postgres` |
| Port                           | 3306                                  | 5432                                     |
| Database name                  | —                                     | `ud5`                                    |
| Secure Socket Layer (SSL) mode | `none`                                | `require`                                |

DMS Schema Conversion no admite los modos `verify-ca` ni `verify-full` en ningún proveedor, y DMS no admite `require` con MySQL. Por eso el proveedor de MySQL usa `none` (sin cifrar) y el de PostgreSQL usa `require` (cifrado, sin comprobar el certificado del servidor). La conexión sin cifrar a MySQL se limita con tres medidas: viaja solo por las subredes privadas de `vpc-abdan`, solo la admite `$username-abdan-mysql-sg` desde `$username-abdan-dms-sg`, y `sc_user` solo puede leer metadatos. Los *endpoints* de la tarea de DMS (paso 16), que sí trasladan los datos, usan `verify-full`.

### Paso 13. Crear el proyecto de migración

En **DMS > Convert or migrate to managed > Migration projects > Create migration project**, configure las cuatro secciones del formulario.

**Configuration:**

| Parámetro        | Valor                         |
| ---------------- | ----------------------------- |
| Name             | `$username-abdan-sc-proyecto` |
| Project purpose  | **Schema conversion**         |
| Instance profile | `$username-abdan-sc-perfil`   |

**Data providers:**

| Parámetro           | Origen                                                   | Destino                                                       |
| ------------------- | -------------------------------------------------------- | ------------------------------------------------------------- |
| Source / Target     | `$username-abdan-prov-mysql` (**Browse**)                | `$username-abdan-prov-postgres` (**Browse**)                  |
| Secret              | `$username-abdan-sc-origen`                              | `$username-abdan-sc-destino`                                  |
| IAM role for secret | **Use an existing IAM role**: `$username-abdan-ud5-2-sc` | Marque **Use the same IAM role for the target data provider** |

**S3 bucket access settings:**

| Parámetro              | Valor                                                                                                                                                   |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Amazon S3 bucket       | **Use an existing S3 bucket**: `s3://$username-abdan-migracion-<id-cuenta>-eu-south-2-an/sc` Fíjate en que elegimos el destino `/sc` dentro del bucket. |
| IAM role for S3 bucket | **Use an existing IAM role**: `$username-abdan-ud5-2-sc`                                                                                                |

No elija las opciones **Create and use a new IAM role** ni **Create and use a new S3 bucket**: crearían recursos con nombres que no siguen la convención de la práctica y con permisos más amplios que los necesarios. El rol `$username-abdan-ud5-2-sc` ya tiene los permisos necesarios para los dos secretos y para el *bucket*.

**Transformation rules:** elija la pestaña **JSON** y pegue el contenido de `reglas-conversion.json`. El editor debe indicar **Errors: 0**.

```json
--8<-- "docs/scripts/reglas-conversion.json"
```

Antes de pulsar **Create migration project**, revise cada regla y relaciónela con la tabla del apartado 4.

### Paso 14. Evaluar el esquema de origen

Abra el proyecto `$username-abdan-sc-proyecto` y, en la pestaña **Schema conversion**, pulse **Launch schema conversion**. La primera vez tarda unos minutos, porque DMS pone en marcha la instancia de conversión en `vpc-abdan`.

#### Cómo se lee la pantalla de conversión

La pantalla tiene tres zonas:

| Zona                                    | Contenido                                                                                                                                                                                                                                                                                        |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Source schema: MySQL** (izquierda)    | Árbol del origen. El primer nivel bajo **Servers** no lleva el nombre del proveedor de datos (`$username-abdan-prov-mysql`), sino el *endpoint* de la instancia, `$username-abdan-mysql.<…>.eu-south-2.rds.amazonaws.com`.                                                                       |
| Panel central                           | Arriba, **Source SQL** y **Target SQL** muestran el código del objeto seleccionado en el origen y en el destino. Abajo, **Summary** y **Action items** muestran el resultado de la evaluación o de la conversión. La flecha **⌄** de la parte superior pliega y despliega los paneles de código. |
| **Target schema: PostgreSQL** (derecha) | Árbol del destino, con el *endpoint* de `$username-abdan-postgres`. Muestra el esquema convertido, que de momento **solo existe dentro del proyecto**, no en la base de datos.                                                                                                                   |

En los árboles hay dos formas de actuar sobre un objeto, y no son equivalentes:

- La **casilla** indica qué objetos se incluyen en una acción. Al abrir el proyecto aparecen **todas marcadas**, incluidas las extensiones de AWS (*AWS Oracle Extensions*, *AWS SQL Server Extensions*…), que no se deben evaluar ni convertir.
- El **clic sobre el nombre** selecciona el objeto: sobre él actúa el menú **Actions** y su código aparece en el panel central. Si **Actions** aparece desactivado, haga clic sobre el nombre de un objeto.

![Pantalla de conversión de esquemas antes de la evaluación](img/sc-arbol-origen.png)

**Figura 3.** Estado inicial del proyecto: en los dos árboles están marcadas todas las casillas, y el servidor aparece con el *endpoint* de la instancia de RDS.

#### Evaluación

1. En el panel del origen, desmarque la casilla **Servers** para quitar todas las marcas.
2. Despliegue `$username-abdan-mysql.<…>` → **Schemas** y marque solo **`ud5`**. Se marcarán también sus tablas, vistas, procedimientos, funciones y eventos.
3. Haga clic sobre el nombre `ud5` y elija **Actions > Assess**. Confirme con **Assess**.
4. En la pestaña **Summary**, anote cuántos objetos de almacenamiento y de código se convierten automáticamente.
5. En **Action items**, revise los elementos que requieren intervención manual.
6. Elija **Export results > PDF**. El informe se guarda en el *bucket*, en `sc/$username-abdan-sc-proyecto/`, con un nombre como `MYSQL_POSTGRESQL_<fecha>.pdf`. En el paso 15 se descargará a la instancia de administración, y forma parte de la entrega.

### Paso 15. Convertir, revisar y aplicar el esquema

La conversión tiene dos fases, que conviene no confundir:

| Acción            | Resultado                                                                                                                                       |
| ----------------- | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| **Convert**       | Genera el esquema de PostgreSQL **dentro del proyecto**. Aparece en el árbol del destino, pero todavía no existe en `$username-abdan-postgres`. |
| **Apply changes** | Ejecuta el código convertido en `$username-abdan-postgres` y crea realmente el esquema `ud5` y sus tablas.                                      |

#### Convertir

Con `ud5` marcado y seleccionado en el panel del origen, elija **Actions > Convert** y confirme. Al terminar, el árbol del destino muestra `ud5` con sus 9 tablas y el panel **Summary** indica el porcentaje de objetos convertidos.

![Resultado de la conversión en el proyecto](img/sc-conversion.png)

**Figura 4.** Tras **Convert**, el esquema `ud5` aparece en el árbol del destino y **Summary** muestra el resultado. El esquema todavía no existe en la base de datos de destino.

#### Revisar el código convertido

El árbol del destino no muestra las columnas de cada tabla, solo sus restricciones, índices y disparadores. Las columnas se revisan en el código generado:

1. Si los paneles **Source SQL** y **Target SQL** están ocultos, despliéguelos con la flecha **⌄** de la parte superior del panel central.
2. En el panel del destino, haga clic sobre el **nombre** de una tabla, por ejemplo `trabajadores`. **Target SQL** muestra su sentencia `CREATE TABLE`, y **Source SQL**, la definición original en MySQL.
3. Compruebe en cada tabla que se han aplicado las reglas:

| Tabla                       | Columna                         | Resultado esperado    |
| --------------------------- | ------------------------------- | --------------------- |
| `trabajadores`              | `salariobruto`, `retencionirpf` | Nombres en minúsculas |
| `trabajadores`              | `activo`                        | `SMALLINT`            |
| `aux_countries`             | `id`                            | `BIGINT`              |
| `producto`                  | `id_producto`                   | `BIGINT`              |
| `proveedor`, `trabajadores` | `id_country`                    | `BIGINT`              |
| `usuario_sistema`           | `last_date`                     | `TIMESTAMP(0)`        |

![Código de origen y de destino de la tabla trabajadores](img/sc-target-sql.png)

**Figura 5.** Con `trabajadores` seleccionada, **Source SQL** muestra la tabla de MySQL y **Target SQL** la convertida: `salarioBruto` pasa a `salariobruto`, `tinyint(1)` a `SMALLINT` e `int unsigned` a `BIGINT`. La cláusula `WITH (OIDS=FALSE)` la añade la conversión y PostgreSQL 17 la acepta sin efecto.

Compruebe también cómo se han convertido el atributo `AUTO_INCREMENT`, las claves `UNIQUE` y las claves ajenas. Si alguna regla no se ha aplicado, modifique las reglas de transformación del proyecto (pestaña **Configuration**), guarde los cambios y repita **Convert**.

!!! example "CAPTURA C2 para la entrega: esquema convertido"
    **Qué debe verse:** **Source SQL** y **Target SQL** de la tabla `trabajadores`, como en la figura 5, con las columnas en minúsculas y los tipos `SMALLINT` y `BIGINT`.

    **Cómo:** haga la captura de la ventana del navegador con la consola de AWS. Guárdela como `C2.png`.

#### Guardar y aplicar

1. En el panel del destino, haga clic sobre el nombre del esquema `ud5` y elija **Actions > Save as SQL**. El código convertido se guarda en el prefijo `sc/` del *bucket*.
2. Con `ud5` todavía seleccionado, elija **Actions > Apply changes** y confirme con **Apply**.

Hasta este momento, una consulta a `$username-abdan-postgres` indicaría que el esquema `ud5` no existe.

Desde `$username-abdan-admin`, descargue el código convertido como evidencia y compruebe que las tablas existen con los tipos esperados:

```bash
aws s3 cp s3://$BUCKET/sc/ evidencias/sc/ --recursive
pg -c "\dt ud5.*"
pg -c "\d ud5.trabajadores"
```

#### Preparar el destino para la carga: retirar las claves ajenas

El esquema aplicado incluye las **claves ajenas** del modelo. Una clave ajena es una regla que la base de datos comprueba en cada inserción: el valor de una columna debe existir en otra tabla. En `ud5` hay seis:

| Tabla             | Columna        | Debe existir en                           |
| ----------------- | -------------- | ----------------------------------------- |
| `producto`        | `proveedor`    | `proveedor.cif`                           |
| `producto`        | `id_categoria` | `categoria.id_categoria`                  |
| `categoria`       | `id_padre`     | `categoria.id_categoria` (la misma tabla) |
| `proveedor`       | `id_country`   | `aux_countries.id`                        |
| `trabajadores`    | `id_rol`       | `aux_rol_trabajador.id_rol`               |
| `usuario_sistema` | `id_rol`       | `aux_rol.id_rol`                          |

Por ejemplo, PostgreSQL no admite un producto cuyo proveedor `B12345678` no exista todavía en la tabla `proveedor`: rechaza la fila con el error `violates foreign key constraint`. Esta comprobación protege los datos en el uso normal de la base de datos, pero estorba durante la carga:

- **DMS no carga las tablas en un orden fijo**, sino varias a la vez. Si `producto` se carga antes que `proveedor`, todas sus filas se rechazan, aunque los datos sean correctos.
- **Una tabla puede referenciarse a sí misma.** En `categoria`, una subcategoría puede llegar antes que su categoría padre, incluso dentro de la misma tabla.

La solución habitual es **retirar las claves ajenas antes de la carga y volver a crearlas al terminar**, cuando ya están todas las filas. Es lo que hace `02-destino-preparar-carga.sql`, dentro de una transacción (`BEGIN … COMMIT`), de modo que, si falla algo, no se aplica ningún cambio:

1. **Concede permisos a `dms_target`.** El usuario de la tarea puede leer y escribir en las tablas de `ud5`, pero no modificar su estructura.
2. **Crea un esquema auxiliar, `migracion`,** con una tabla, `fk_pendientes`, en la que guarda el nombre y la definición completa de cada clave ajena. Es la «copia de seguridad» de las reglas que se van a retirar.
3. **Elimina las seis claves ajenas** de las tablas de `ud5`.
4. **Muestra la lista guardada,** para comprobar que no se ha perdido ninguna.

¿No queda la base de datos desprotegida? Durante la migración, sí, pero el riesgo es aceptable por tres motivos: el origen ya garantizaba la integridad de los datos, ninguna aplicación usa el destino hasta la conmutación y, al volver a crear cada clave ajena en el paso 20, PostgreSQL **comprueba todas las filas existentes**. Si alguna fila incumpliese la regla, la clave no se crearía y el error lo pondría de manifiesto.

Ejecute el script:

=== "Comandos bash"

    ```bash
    pg -f 02-destino-preparar-carga.sql
    ```

=== "02-destino-preparar-carga.sql"

    ```sql
    --8<-- "docs/scripts/02-destino-preparar-carga.sql"
    ```

El resultado debe listar las 6 claves ajenas guardadas en `migracion.fk_pendientes`. Puede comprobar que las tablas ya no tienen claves ajenas con `pg -c "\d ud5.producto"`: la sección *Foreign-key constraints* ha desaparecido.

## Parte IV. Migración de los datos con AWS DMS (40 minutos)

### Paso 16. Crear los endpoints

Compruebe que la instancia de replicación `$username-abdan-dms-ri` está en estado **Available**. Cree dos *endpoints* en **DMS > Endpoints**:

| Parámetro                      | Origen                                | Destino                                  |
| ------------------------------ | ------------------------------------- | ---------------------------------------- |
| Endpoint type                  | Source endpoint                       | Target endpoint                          |
| Endpoint identifier            | `$username-abdan-origen-mysql`        | `$username-abdan-destino-postgres`       |
| Source/Target engine           | MySQL                                 | PostgreSQL                               |
| Access to endpoint database    | Provide access information manually   | Provide access information manually      |
| Server name                    | *Endpoint* de `$username-abdan-mysql` | *Endpoint* de `$username-abdan-postgres` |
| Port                           | 3306                                  | 5432                                     |
| Secure Socket Layer (SSL) mode | `verify-full`                         | `verify-full`                            |
| CA certificate                 | `$username-abdan-rds-ca`              | `$username-abdan-rds-ca`                 |
| User name                      | `dms_user`                            | `dms_target`                             |
| Database name                  | —                                     | `ud5`                                    |

!!! info "¿Por qué aquí se escriben las credenciales y en el paso 11 se guardaron en Secrets Manager?"
    Los secretos `$username-abdan-sc-origen` y `$username-abdan-sc-destino` solo se usan en **DMS Schema Conversion** (paso 13). Schema Conversion **no admite** credenciales escritas a mano: sus proveedores de datos guardan únicamente el servidor, el puerto y el modo SSL, y el usuario y la contraseña los lee siempre de Secrets Manager, asumiendo el rol `$username-abdan-ud5-2-sc`. Por eso los secretos se crean antes del proyecto.

    Los *endpoints* de la tarea de DMS son otra pieza, y admiten las dos formas: escribir el usuario y la contraseña (**Provide access information manually**) o leerlos de un secreto (**AWS Secrets Manager**). Además, no usan los mismos usuarios: la conversión se conecta con `sc_user` y `adminud5`, y la tarea, con `dms_user` y `dms_target`, que tienen los privilegios justos para leer el origen y escribir los datos. Usar Secrets Manager aquí exigiría dos secretos más.

    En la práctica se escriben a mano para no alargarla: los secretos se usan solo donde son obligatorios. En un proyecto real conviene usar Secrets Manager también en los *endpoints*: nadie escribe contraseñas en la consola, las credenciales quedan en un único lugar, cifradas y con registro de cada acceso, y se pueden rotar sin modificar la tarea.

Antes de guardar cada *endpoint*, ejecute **Test endpoint connection** con `$username-abdan-dms-ri`. Ambas pruebas deben terminar como **successful**.

!!! example "CAPTURA C3 para la entrega: endpoints con TLS"
    **Qué debe verse:** el detalle del *endpoint* `$username-abdan-destino-postgres` con **SSL mode: verify-full** y, en su pestaña **Connections**, la prueba de conexión con estado **successful**.

    **Cómo:** haga la captura de la ventana del navegador con la consola de AWS. Guárdela como `C3.png`.

### Paso 17. Crear e iniciar la tarea

En **DMS > Migrate or replicate > Tasks > Create task**, complete el formulario por secciones.

**Task configuration:**

| Parámetro                                      | Valor                                                                                                             |
| ---------------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| Task identifier                                | `$username-abdan-migracion`                                                                                       |
| Descriptive ARN                                | Vacío                                                                                                             |
| Source database endpoint                       | `$username-abdan-origen-mysql`                                                                                    |
| Target database endpoint                       | `$username-abdan-destino-postgres`                                                                                |
| Task mode                                      | Provisioned                                                                                                       |
| Provisioned instance                           | `$username-abdan-dms-ri`                                                                                          |
| Task type                                      | **Migrate and replicate** (carga completa y CDC)                                                                  |
| How long do you plan to continue replicating…? | **For a limited time** (pregunta informativa que aparece al elegir el tipo de tarea; no cambia el comportamiento) |

**CDC settings** (aparece al elegir **Migrate and replicate**):

| Parámetro                             | Valor                            |
| ------------------------------------- | -------------------------------- |
| CDC stop mode for source transactions | **Disable custom CDC stop mode** |

Con el modo de detención personalizado, la replicación se detendría sola en un instante o una posición del registro binario. En la práctica, la tarea se detiene a mano en la conmutación (paso 20).

**Settings** (con **Editing mode: Wizard**):

| Parámetro                          | Valor                              |
| ---------------------------------- | ---------------------------------- |
| Target table preparation mode      | **Do nothing**                     |
| Stop after load completion         | **Don't stop**                     |
| Include LOB columns in replication | Limited LOB mode                   |
| Maximum LOB size (KB)              | 32                                 |
| Data validation                    | **Validation with data migration** |
| Task logs                          | Marque **Turn on CloudWatch logs** |
| Batch-optimized apply              | Sin marcar                         |

En **Advanced settings**, despliegue la sección y escriba `awsdms_control` en **Create control table in target using schema**. Deje los demás valores como están.

> DMS crea en el destino unas **tablas de control** con el estado de la tarea y el resultado de la validación, entre ellas `awsdms_validation_failures_v1`. Si no se indica un esquema, las crearía en `public`, mezcladas con las de la base de datos. Con `awsdms_control` quedan separadas y se pueden borrar fácilmente al terminar; el usuario `dms_target` puede crear ese esquema gracias al permiso `CREATE` del paso 10, y el paso 20 consulta los fallos de validación en él.

!!! danger "Modo de preparación de la tabla de destino"
    La opción que propone la consola es **Drop tables on target**, que borraría las tablas creadas por DMS Schema Conversion y las volvería a crear sin claves ajenas, sin índices secundarios y con los tipos que elija DMS. Elija siempre **Do nothing**: las tablas ya existen y solo hay que cargar los datos.

Antes de pasar a la sección siguiente, cambie **Editing mode** de **Settings** a **JSON editor**. El editor muestra la configuración completa de la tarea, con los valores elegidos en el asistente. Localice `ValidationSettings` y compruebe que contiene estos valores, modificando el segundo si es necesario:

```json
"EnableValidation": true,
"HandleCollationDiff": true
```

> `HandleCollationDiff` es necesario porque tres tablas tienen claves primarias `VARCHAR`. MySQL y PostgreSQL pueden ordenarlas de manera distinta, lo que causaría falsos positivos en la validación. Si el editor no conserva los valores del asistente, cree la tarea con el asistente y añada `HandleCollationDiff` después, con **Modify** sobre la tarea detenida.

**Table mappings:** elija **Editing mode: JSON editor** y pegue el contenido de `mapeo-tablas.json`. La regla de minúsculas es necesaria porque la tarea de DMS no conoce las reglas del proyecto de conversión: sin ella buscaría en el destino la columna `salarioBruto`.

```json
--8<-- "docs/scripts/mapeo-tablas.json"
```

**Premigration assessment:** desmarque **Turn on premigration assessment**. La casilla se activa al elegir la instancia y los *endpoints*.

**Migration task startup configuration:** elija **Manually later**, para revisar la tarea antes de iniciarla.

Pulse **Create task**. Cuando la tarea esté en estado **Ready**, iníciela con **Actions > Restart/Resume** (o **Start**, según la versión de la consola).

### Paso 18. Supervisar la carga

Abra la tarea en **DMS > Migrate or replicate > Tasks** y compruebe:

1. **Task status**, en el resumen de la tarea, pasa a **Load complete, replication ongoing**: la carga completa ha terminado y la tarea sigue replicando los cambios (CDC).
2. En la pestaña **Table statistics**, despliegue **Summary**. Debe indicar **9 Table completed** en *Data migration* y **9 Validated** en *Data validation*, con 0 en *Table error*, *Mismatched records* y *Validation error*. La validación termina unos minutos después de la carga.
3. La tabla **Table statistics** tiene muchas columnas; desplácela horizontalmente. **Total rows** y **Full load rows** deben coincidir con el apartado 4. Las columnas de cambios (*Inserts*, *Deletes*, *Updates*…) estarán a 0 hasta el paso 19.

| Tabla                | Full load rows |
| -------------------- | --------------:|
| `aux_countries`      | 246            |
| `aux_rol`            | 3              |
| `aux_rol_trabajador` | 6              |
| `categoria`          | 15             |
| `log`                | 3              |
| `producto`           | 1.023          |
| `proveedor`          | 101            |
| `trabajadores`       | 742            |
| `usuario_sistema`    | 3              |

!!! example "CAPTURA C4 para la entrega: carga completa y validación"
    **Qué debe verse:** la pestaña **Table statistics** con el **Summary** desplegado (**9 Table completed** y **9 Validated**) y el estado de la tarea **Load complete, replication ongoing**.

    **Cómo:** haga la captura de la ventana del navegador con la consola de AWS. Guárdela como `C4.png`.

#### Registros de la tarea en CloudWatch

En el paso 17 se activaron los registros de la tarea. DMS escribe en ellos, línea a línea, lo que hace en cada momento: conexiones a los *endpoints*, inicio y fin de la carga de cada tabla, paso a la replicación, avisos y errores. Son importantes por tres motivos:

- **Diagnóstico.** Cuando una tabla queda en **Table error** o la tarea se detiene, la consola solo muestra el estado; la causa (un permiso, una columna inexistente, un tipo incompatible) está en el registro.
- **Evidencia.** Dejan constancia, con fecha y hora, de cuándo empezó y terminó cada fase. En una migración real forman parte de la documentación que demuestra cómo se hizo.
- **Auditoría.** Junto con CloudTrail, permiten reconstruir qué ocurrió si algo sale mal después de la conmutación.

La tarea pasa por dos fases, que se distinguen en el registro:

| Fase                                                         | Qué hace DMS                                                                                                                                                                                                                                                    |
| ------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Carga completa** (*full load*)                             | Copia, tabla por tabla, todas las filas que hay en el origen en ese momento.                                                                                                                                                                                    |
| **CDC** (*Change Data Capture*, captura de datos de cambios) | Lee el registro binario de MySQL y aplica en el destino cada `INSERT`, `UPDATE` y `DELETE` que se produce en el origen después de la carga. Es lo que mantiene sincronizado el destino mientras las aplicaciones siguen usando el origen, hasta la conmutación. |

Para localizar esas fases:

1. En **CloudWatch > Logs > Log management**, pestaña **Log groups**, escriba `dms-tasks` en el cuadro de búsqueda y desmarque **Exact match**. Aparecerán los grupos de DMS de la cuenta: el de su tarea, `dms-tasks-$username-abdan-dms-ri`, que lleva el nombre de su instancia de replicación, y uno o varios `dms-tasks-sct-<identificador>`, de DMS Schema Conversion, que son los primeros que hay que consultar si **Launch schema conversion**, **Assess** o **Convert** fallan.
2. Abra `dms-tasks-$username-abdan-dms-ri` y, en **Log streams**, su única secuencia, `dms-task-<identificador>`.
3. En el cuadro **Filter events**, escriba un término para mostrar solo las líneas que lo contienen; para buscar una frase, escríbala entre comillas dobles:
    - `load` muestra la carga completa: para cada tabla hay una línea de inicio y otra de fin, con el número de filas cargadas, que debe coincidir con la tabla anterior.
    - `CDC` o `replication` muestran el momento en que termina la carga y la tarea pasa a replicar cambios.
    - `]E:` muestra solo los errores, y `]W:`, solo los avisos. Si la tarea ha ido bien, no debería haber errores.

> El texto exacto de los mensajes puede cambiar entre versiones de DMS; si un término no devuelve resultados, pruebe con otro o recorra el registro desde el principio. Si la página de la secuencia no carga, use **Search log group** desde el grupo, que permite el mismo filtro.

Anote la hora de fin de la carga y la del paso al CDC: le servirán en el paso 19 para localizar, a continuación, los cambios replicados.

Por último, verifique que las conexiones de la tarea usan TLS. En PostgreSQL se consultan las sesiones abiertas por `dms_target`:

```bash
pg -c "SELECT a.usename, s.ssl, s.version, s.cipher
       FROM pg_stat_ssl s JOIN pg_stat_activity a USING (pid)
       WHERE a.usename = 'dms_target';"
```

Debe aparecer al menos una sesión con `ssl = t`. En MySQL, la garantía la da la propia cuenta: `dms_user` se creó con `REQUIRE SSL`, de modo que el servidor rechaza cualquier conexión suya sin TLS. Compruébelo:

```bash
my -e "SELECT user, host, ssl_type FROM mysql.user WHERE user IN ('dms_user', 'sc_user');"
```

`dms_user` debe mostrar `ssl_type = ANY` (TLS obligatorio) y `sc_user`, un valor vacío, por la limitación de DMS Schema Conversion explicada en el paso 12.

!!! example "CAPTURA C5 para la entrega: conexiones de DMS cifradas"
    **Qué debe verse:** la salida de las dos consultas anteriores: la sesión de `dms_target` con `ssl = t` y el `ssl_type` de `dms_user` y `sc_user`.

    **Cómo:** haga la captura de la ventana del terminal de Session Manager, con los comandos y su salida visibles. Guárdela como `C5.png`.

### Paso 19. Probar la replicación

Con la tarea en curso, ejecute en el origen una transacción de prueba:

=== "Comandos bash"

    ```bash
    my < 06-prueba-cdc.sql
    ```

=== "06-prueba-cdc.sql"

    ```sql
    --8<-- "docs/scripts/06-prueba-cdc.sql"
    ```

La transacción inserta una fila en `log` y otra en `producto`, actualiza una fila de `producto` y otra de `trabajadores`, y elimina una fila de `log`. Compruebe que se han replicado los cambios en el destino:

```bash
pg -c "SELECT id_producto, codigo, nombre, descripcion, coste
       FROM ud5.producto WHERE id_producto IN (1, 1024) ORDER BY 1;"
```

En **Table statistics** deben figurar los cambios: `log` (1 inserción y 1 eliminación), `producto` (1 inserción y 1 actualización) y `trabajadores` (1 actualización).

!!! example "CAPTURA C6 para la entrega: replicación de cambios (CDC)"
    **Qué debe verse:** **Table statistics** con las columnas **Inserts**, **Deletes** y **Updates** de `log`, `producto` y `trabajadores` (desplace la tabla si es necesario).

    **Cómo:** haga la captura de la ventana del navegador con la consola de AWS. Guárdela como `C6.png`.

### Paso 20. Realizar la conmutación

La **conmutación** (*cutover*) es el momento en que el destino pasa a ser la base de datos de trabajo. En un sistema real, en este punto se detiene la aplicación, o se pone en modo de solo lectura, para que deje de escribir en el origen. Después se comprueba que el destino ha recibido todos los cambios, se detiene la tarea y se apunta la aplicación al nuevo servidor. Si la tarea se detuviera mientras alguien sigue escribiendo, esos últimos cambios se perderían.

En la práctica nadie más escribe en su MySQL, pero haga igualmente las comprobaciones, porque son las mismas que en una migración real.

#### Comprobar que el origen ya no recibe escrituras

**En la consola de DMS.** En la pestaña **Table statistics** de la tarea:

- **Contadores de cambios quietos.** Pulse el botón de actualizar, espere un minuto y vuelva a pulsarlo. Las columnas **Inserts**, **Updates** y **Deletes** deben conservar los valores que dejó el paso 19.
- **Validación terminada.** En **Summary**, *Data validation* debe indicar **9 Validated** y 0 en **Pending records**, **Mismatched records** y **Validation error**.

**En la pestaña Monitoring de la tarea.** Las métricas **CDCLatencySource** y **CDCLatencyTarget** indican cuántos segundos va el destino por detrás del origen. Deben estar en 0 o muy cerca: el destino ya tiene todos los cambios.

**En el origen.** Desde `$username-abdan-admin`, consulte quién está conectado a MySQL:

```bash
my -e "SHOW PROCESSLIST;"
```

Solo deben aparecer su propia sesión (`admin`), las conexiones de `dms_user` y los procesos internos de RDS (`rdsadmin`, `event_scheduler`). Cualquier otro usuario con consultas activas significaría que todavía hay alguien escribiendo.

#### Detener la tarea

Cuando las tres comprobaciones cuadren, detenga la tarea con **Actions > Stop**. Desde ese momento los cambios del origen ya no se replican.

Consulte los posibles fallos de validación, cuyo resultado debe ser cero:

```bash
pg -c "SELECT count(*) FROM awsdms_control.awsdms_validation_failures_v1;"
```

Por último, ejecute `03-destino-postcarga.sql`, que deja el destino listo para que lo usen las aplicaciones:

1. **Vuelve a crear las seis claves ajenas** a partir de las definiciones guardadas en `migracion.fk_pendientes`. Al crearlas, PostgreSQL comprueba todas las filas: si el script termina sin errores, la integridad referencial de los datos migrados está demostrada.
2. **Ajusta las secuencias.** En PostgreSQL, el equivalente de `AUTO_INCREMENT` es una secuencia que da el siguiente número. DMS inserta las filas con su identificador original, sin pedírselo a la secuencia, que se queda en 1. Sin este ajuste, el primer `INSERT` de una aplicación intentaría usar el identificador 1, que ya existe, y fallaría. El script ajusta cada secuencia para que el siguiente número sea el posterior al máximo de su columna.
3. **Elimina el esquema auxiliar `migracion`,** que ya no es necesario.

=== "Comandos bash"

    ```bash
    pg -f 03-destino-postcarga.sql
    ```

=== "03-destino-postcarga.sql"

    ```sql
    --8<-- "docs/scripts/03-destino-postcarga.sql"
    ```

El script muestra un aviso por cada secuencia ajustada.

!!! example "CAPTURA C7 para la entrega: conmutación"
    **Qué debe verse:** el resultado `0` de la consulta de fallos de validación y la salida de `03-destino-postcarga.sql`, con los avisos de las secuencias ajustadas.

    **Cómo:** haga la captura de la ventana del terminal de Session Manager, con los comandos y su salida visibles. Guárdela como `C7.png`.

## Parte V. Verificación (15 minutos)

### Paso 21. Verificar la integridad

La validación de DMS es una comprobación del propio servicio. Se añade una verificación independiente mediante consultas equivalentes en ambos motores, que calculan el MD5 de cada fila y suman sus primeros 32 bits; así, el resultado no depende del orden ni de la intercalación.

```bash
my -N -B ud5 < 04-integridad-mysql.sql | LC_ALL=C sort > evidencias/final-mysql.tsv
pg -A -t -F $'\t' -f 05-integridad-postgres.sql | grep -v '^SET$' | LC_ALL=C sort > evidencias/final-postgres.tsv
cat evidencias/final-postgres.tsv
diff evidencias/final-mysql.tsv evidencias/final-postgres.tsv && echo "INTEGRIDAD VERIFICADA"
```

El comando debe mostrar `INTEGRIDAD VERIFICADA`, con 2.143 filas en total (`producto` pasa a 1.024). Compruebe además que las restricciones están activas y que la secuencia continúa correctamente:

```bash
pg -c "SELECT conrelid::regclass, conname FROM pg_constraint
       WHERE connamespace = 'ud5'::regnamespace AND contype = 'f' ORDER BY 1, 2;"
pg -c "INSERT INTO ud5.log (operacion, tabla, detalle)
       VALUES ('test', 'log', 'Prueba de secuencia') RETURNING id_log;"
pg -c "UPDATE ud5.producto SET proveedor = 'NOEXISTE' WHERE id_producto = 2;"
pg -c "DELETE FROM ud5.log WHERE operacion = 'test';"
```

Deben aparecer 6 claves ajenas, `id_log` debe valer 5 y el `UPDATE` debe fallar por violación de clave ajena.

!!! example "CAPTURA C8 para la entrega: integridad verificada"
    **Qué debe verse:** el mensaje `INTEGRIDAD VERIFICADA`, la lista de las 6 claves ajenas, el `id_log` devuelto y el error del `UPDATE`.

    **Cómo:** haga la captura de la ventana del terminal de Session Manager, con los comandos y su salida visibles. Guárdela como `C8.png`.

#### Comprobar el cifrado en reposo y la exposición a Internet

Abra **CloudShell** desde la barra superior de la consola (icono `>_`), con la región `eu-south-2` seleccionada, y ejecute estos dos comandos, sustituyendo `<su-username>`. Muestran, en una tabla, si sus bases de datos están cifradas y si alguna instancia es accesible desde Internet:

```bash
aws rds describe-db-instances --output table \
  --query "DBInstances[?starts_with(DBInstanceIdentifier, '<su-username>-abdan')].{Instancia:DBInstanceIdentifier,Cifrada:StorageEncrypted,Publica:PubliclyAccessible}"

aws dms describe-replication-instances --output table \
  --query "ReplicationInstances[?starts_with(ReplicationInstanceIdentifier, '<su-username>-abdan')].{Instancia:ReplicationInstanceIdentifier,Publica:PubliclyAccessible}"
```

Las dos instancias de RDS deben mostrar `Cifrada = True`, y las tres instancias, `Publica = False`.

!!! example "CAPTURA C9 para la entrega: cifrado y exposición"
    **Qué debe verse:** las dos tablas anteriores en CloudShell.

    **Cómo:** haga la captura de la ventana de CloudShell. Guárdela como `C9.png`.

Por último, copie las evidencias al *bucket*:

```bash
aws s3 cp evidencias/ s3://$BUCKET/evidencias/ --recursive
```

## 6. Lista de comprobación

Use esta lista para comprobar, antes de entregar, que la migración cumple los controles de seguridad e integridad. No se entrega: la última columna indica dónde está la evidencia de cada control dentro de la entrega.

| Control | Dónde está en la entrega |
| --- | --- |
| Los datos viajan cifrados con TLS (con la excepción del proveedor de MySQL, explicada en el paso 12). | Capturas C1, C3 y C5 |
| El esquema se ha convertido con las reglas de transformación. | Informe `MYSQL_POSTGRESQL_<fecha>.pdf` y captura C2 |
| Los datos están cifrados en reposo. | Captura C9 (el *bucket* usa SSE-S3 por defecto, paso 3) |
| Los recursos no están expuestos a Internet. | Captura C9 |
| La carga y la replicación han funcionado. | Capturas C4 y C6 |
| La integridad final se ha verificado con recuentos y sumas de comprobación. | Capturas C7 y C8, y los ficheros `.tsv` |
| Los roles y usuarios tienen solo los permisos necesarios. | Sin captura: el profesorado lo revisa en la cuenta |
| Los registros de la migración se envían a CloudWatch. | Sin captura: el profesorado lo revisa en la cuenta |

## 7. Resolución de problemas

| Síntoma                                                          | Causa probable                                    | Actuación                                                                                                                                                                                                                                                                                          |
| ---------------------------------------------------------------- | ------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| No se conecta Session Manager                                    | Sin salida a Internet o sin permisos              | Compruebe que la instancia está en `PrivateSubnet` y que usa el perfil `$username-abdan-ud5-2-admin`.                                                                                                                                                                                              |
| **Launch schema conversion** o **Assess** fallan                 | Red, secreto o rol del proyecto                   | Revise que `$username-abdan-mysql-sg` y `$username-abdan-postgres-sg` admiten `$username-abdan-dms-sg`, el nombre de los secretos y la política del rol `$username-abdan-ud5-2-sc`. Consulte el grupo de registros `dms-tasks-sct*` en CloudWatch.                                                 |
| No se aplica una regla de transformación                         | Patrón o nombre de columna incorrecto             | Compruebe el nombre exacto en el panel del origen, modifique el proyecto y repita **Convert**.                                                                                                                                                                                                     |
| El esquema `ud5` no existe en PostgreSQL tras convertir          | **Convert** solo genera el esquema en el proyecto | Seleccione `ud5` en el panel del destino y ejecute **Actions > Apply changes** (paso 15).                                                                                                                                                                                                          |
| **Actions** aparece desactivado                                  | Ningún objeto seleccionado                        | Haga clic sobre el nombre del objeto, no solo en su casilla.                                                                                                                                                                                                                                       |
| `dnf` agota el tiempo de espera                                  | Sin ruta al NAT Gateway                           | Compruebe que la subred usa la tabla `vpc-abdan-private-rt`.                                                                                                                                                                                                                                       |
| Falla la prueba de conexión por tiempo de espera (`i/o timeout`) | Grupo de seguridad                                | Compruebe que `$username-abdan-dms-ri` usa `$username-abdan-dms-sg` y no `default` (paso 7), y que los grupos de las bases de datos admiten ese grupo.                                                                                                                                             |
| Error de certificado                                             | Certificado o nombre de servidor incorrecto       | Use `$username-abdan-rds-ca` y el *endpoint* exacto de la consola.                                                                                                                                                                                                                                 |
| Error de autenticación de MySQL                                  | Complemento de autenticación                      | En MySQL 8.4, `mysql_native_password` está desactivado por defecto. Ponga el parámetro `mysql_native_password` a `ON` en `$username-abdan-mysql84-params`, reinicie la instancia, ejecute `ALTER USER 'dms_user'@'10.0.%' IDENTIFIED WITH mysql_native_password BY '<clave>';` y repita la prueba. |
| Tabla en **Table error**                                         | Tabla no creada o columna distinta                | Revise el registro de la tarea, la regla de minúsculas de la tarea y el esquema aplicado en el paso 15.                                                                                                                                                                                            |
| Tabla en error por clave ajena                                   | No se ejecutó `02-destino-preparar-carga.sql`     | Detenga la tarea, ejecute el script y use **Restart** en la tarea.                                                                                                                                                                                                                                 |
| Falla el CDC por el registro binario                             | Parámetros no aplicados o copias desactivadas     | Revise los pasos 4 y 5, reinicie `$username-abdan-mysql` y compruebe la retención.                                                                                                                                                                                                                 |

## 8. Limpieza de recursos

Antes de empezar, compruebe que tiene las nueve capturas y que ha descargado los ficheros de `evidencias/` (apartado 9): al vaciar el *bucket* se pierden.

Elimine los recursos en este orden para evitar dependencias y costes:

1. Tarea `$username-abdan-migracion`, *endpoints* de DMS y `$username-abdan-dms-ri`.
2. Proyecto `$username-abdan-sc-proyecto`, proveedores de datos, perfil `$username-abdan-sc-perfil`, `$username-abdan-dms-subredes` y el certificado `$username-abdan-rds-ca`.
3. Instancias `$username-abdan-postgres` y `$username-abdan-mysql`, sin instantánea final, y el grupo de parámetros `$username-abdan-mysql84-params`.
4. Instancia `$username-abdan-admin`.
5. Secretos `$username-abdan-sc-origen` y `$username-abdan-sc-destino` (**Actions > Delete secret**, con el periodo de espera mínimo de 7 días).
6. *Bucket*, tras vaciarlo incluyendo sus versiones.
7. Grupos de seguridad. No elimine `vpc-abdan` ni `abdan-grupo-subredes-rds`, que son comunes.
8. Roles `$username-abdan-ud5-2-sc` y `$username-abdan-ud5-2-admin`. No elimine `dms-vpc-role` ni `dms-cloudwatch-logs-role`, que son comunes a la cuenta.

## 9. Entrega

Entregue un único fichero comprimido, `$username-ud5-dms.zip`, con este contenido:

```text
$username-ud5-dms.zip
├── memoria.pdf
└── evidencias/
    ├── base-mysql.tsv
    ├── final-mysql.tsv
    ├── final-postgres.tsv
    └── MYSQL_POSTGRESQL_<fecha>.pdf
```

**Ficheros de `evidencias/`.** Los genera la propia práctica y están en el *bucket*, bajo el prefijo `evidencias/` (paso 21). Descárguelos a su equipo desde la consola de S3 **antes de la limpieza**: abra el *bucket*, entre en `evidencias/`, marque cada fichero y pulse **Download**. El informe de evaluación está en `evidencias/sc/$username-abdan-sc-proyecto/`.

| Fichero | Paso | Qué demuestra |
| --- | --- | --- |
| `base-mysql.tsv` | 9 | Recuentos y sumas de comprobación del origen antes de migrar |
| `final-mysql.tsv` | 21 | Lo mismo en el origen, tras la prueba de replicación |
| `final-postgres.tsv` | 21 | Lo mismo en el destino; debe coincidir con `final-mysql.tsv` |
| `MYSQL_POSTGRESQL_<fecha>.pdf` | 14 | Informe de evaluación de DMS Schema Conversion |

**`memoria.pdf`.** Un documento breve con dos apartados:

1. **Capturas.** Las nueve capturas C1 a C9, en orden, cada una con su número y una línea que diga qué muestra. Los avisos de cada paso indican qué debe verse en cada una. No incluya contraseñas.

    | Captura | Paso | Contenido |
    | --- | --- | --- |
    | C1 | 10 | TLS obligatorio en PostgreSQL |
    | C2 | 15 | Esquema convertido de `trabajadores` |
    | C3 | 16 | *Endpoint* de destino en `verify-full` y prueba de conexión |
    | C4 | 18 | Carga completa y validación |
    | C5 | 18 | Conexiones de DMS cifradas |
    | C6 | 19 | Cambios replicados por el CDC |
    | C7 | 20 | Conmutación |
    | C8 | 21 | Integridad verificada |
    | C9 | 21 | Cifrado en reposo y exposición |

2. **Cuestiones.** La respuesta razonada a estas preguntas:

    - ¿Qué elementos de acción mostró el informe de evaluación? Para cada regla de transformación, indique qué tipo habría generado la conversión sin ella y qué consecuencia habría tenido en la validación o en las consultas.
    - ¿Por qué se retiran las claves ajenas antes de la carga y se restablecen después de detener la tarea?
    - ¿Por qué la tarea de DMS necesita su propia regla de minúsculas, si ya la aplicó DMS Schema Conversion?
    - El proveedor de datos de MySQL se conecta sin TLS. ¿Por qué no se ha podido evitar y qué medidas limitan el riesgo? ¿Por qué esa limitación no afecta a la confidencialidad de las filas migradas?
    - El secreto de destino usa el usuario maestro `adminud5`. ¿Por qué lo exige DMS Schema Conversion y qué medidas compensan ese privilegio elevado?
    - En esta práctica no se ha configurado ninguna notificación de errores. Describa qué servicios usaría para recibir un correo si la tarea fallase, con ayuda del apartado [Eventos y notificaciones](07-seguridad-monitorizacion-auditoria.md#62-eventos-y-notificaciones).

## Referencias

- [Conversión de esquemas con DMS Schema Conversion](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_SchemaConversion.html)
- [Requisitos previos de DMS Schema Conversion](https://docs.aws.amazon.com/dms/latest/userguide/set-up.html)
- [Espacios de nombres de los buckets de uso general](https://docs.aws.amazon.com/AmazonS3/latest/userguide/gpbucketnamespaces.html)
- [Orígenes de AWS DMS y de DMS Schema Conversion](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Introduction.Sources.html)
- [Destinos de AWS DMS y de DMS Schema Conversion](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Introduction.Targets.html)
- [Reglas de transformación de DMS Schema Conversion](https://docs.aws.amazon.com/dms/latest/userguide/schema-conversion-transformation-rules.html)
- [Uso de MySQL como origen de AWS DMS](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Source.MySQL.html)
- [Uso de PostgreSQL como destino de AWS DMS](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Target.PostgreSQL.html)
- [Validación de datos en AWS DMS](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Validating.html)
- [Uso de SSL con AWS DMS](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Security.SSL.html)
- [SSL/TLS en Amazon RDS for PostgreSQL](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/PostgreSQL.Concepts.General.SSL.html)
