# Práctica guiada: migración de MySQL a Aurora PostgreSQL con AWS DMS

- **Módulo:** Administración de bases de datos y almacenamiento en la nube
- **Curso de especialización:** Recursos y Servicios en la Nube
- **Plataforma:** cuenta de AWS de la empresa · Consola de administración de AWS
- **Duración estimada:** 4 horas y 15 minutos, de las que aproximadamente 50 minutos corresponden a tiempos de aprovisionamiento

## 1. Introducción

Una migración heterogénea traslada datos entre motores distintos y exige resolver tres cuestiones: la conversión del esquema, el traslado de los datos y la demostración de que el resultado es íntegro. En esta práctica se migra la base de datos `ud5`, almacenada en Amazon RDS for MySQL 8.0, a un clúster de Amazon Aurora compatible con PostgreSQL mediante AWS Database Migration Service (DMS).

La conversión del esquema la realiza el propio alumnado con **DMS Schema Conversion**: evalúa el origen, define las **reglas de transformación** que ajustan nombres y tipos de datos, revisa el código convertido y lo aplica en el destino. La migración de los datos combina una **carga completa** con la **captura de datos de cambios** (CDC), de modo que el origen puede seguir admitiendo escrituras hasta el momento de la conmutación. Todo el proceso se realiza en una red privada y debe satisfacer la lista de comprobación de seguridad y operación incluida en el apartado 7.

## 2. Objetivos

Al finalizar la práctica, el alumnado será capaz de:

1. Desplegar una red privada para una migración sin tránsito por Internet.
2. Preparar MySQL y PostgreSQL con usuarios de privilegios mínimos y roles IAM específicos.
3. Convertir el esquema con DMS Schema Conversion y personalizar la conversión con reglas de transformación.
4. Configurar y ejecutar una tarea de DMS con carga completa, CDC y validación.
5. Restablecer en el corte las claves ajenas y las secuencias.
6. Supervisar y auditar la migración con CloudWatch, EventBridge, SNS y CloudTrail.
7. Verificar la integridad final mediante recuentos y sumas de comprobación.

## 3. Requisitos previos

- Un usuario de la cuenta de AWS de la empresa con permisos para IAM, VPC, EC2, RDS, DMS, Secrets Manager, S3, CloudTrail, CloudWatch, EventBridge y SNS.
- Región **us-east-1 (N. Virginia)** en todos los pasos.
- La VPC `vpc-abdan`, desplegada con la plantilla [`vpc-abdan.yaml`](files/vpc-abdan.yaml), con su grupo de subredes de RDS `abdan-grupo-subredes-rds`.
- Una dirección de correo electrónico accesible para confirmar la suscripción de SNS.
- El archivo `00-ud5.sql` y la carpeta `scripts/` que acompaña a este enunciado.

!!! warning "Versión del origen y costes"
    DMS Schema Conversion admite como origen MySQL **5.5, 5.6, 5.7 y 8.0**, pero no 8.4. Por eso, el origen se crea con **MySQL 8.0**. Esta versión terminó su soporte estándar en RDS el 31 de julio de 2026, y una instancia nueva se factura con el cargo adicional de **RDS Extended Support** (unos 0,10 USD por vCPU y hora en us-east-1, el primer año). Con `db.t3.small` (2 vCPU) supone unos 0,20 USD por hora, por lo que la instancia debe eliminarse al terminar la práctica.

    Todos los recursos de la práctica tienen coste. Siga el apartado 9 para eliminarlos al finalizar.

### Nombres de los recursos

Todos los recursos de AWS que cree deben llamarse `$username-abdan-<recurso>`, donde `$username` es la primera letra de su nombre, la primera letra de su primer apellido y su segundo apellido completo, en minúsculas y sin tildes ni eñes. Por ejemplo, Rafael González Centeno usa `rgcenteno`, y su instancia de origen se llama `rgcenteno-abdan-mysql`. Así se identifica la autoría de cada recurso y se evitan conflictos de nombres en la cuenta compartida.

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

DMS traslada datos, pero no replica por sí mismo todo el modelo relacional: no migra el atributo `AUTO_INCREMENT` y tampoco garantiza el orden de carga de las tablas. Por ello, se seguirá esta estrategia:

| Momento                   | Objetos                                                   | Responsable                                        |
| ------------------------- | --------------------------------------------------------- | -------------------------------------------------- |
| Antes de la carga         | Esquema completo: tablas, claves, índices y claves ajenas | DMS Schema Conversion con reglas de transformación |
| Antes de la carga         | Permisos de `dms_target` y retirada de las claves ajenas  | `02-destino-preparar-carga.sql`                    |
| Durante la carga          | Filas y cambios                                           | Tarea de DMS en modo **Do nothing**                |
| Después de la conmutación | Claves ajenas y secuencias                                | `03-destino-postcarga.sql`                         |

La conversión automática debe ajustarse con estas **reglas de transformación**, incluidas en `reglas-conversion.json`:

| Regla | Motivo |
| --- | --- |
| Columnas en minúsculas | `trabajadores` tiene columnas con mayúsculas (`salarioBruto`, `retencionIRPF`). En PostgreSQL obligarían a usar comillas en todas las consultas. |
| `trabajadores.activo` → `SMALLINT` | `TINYINT(1)` podría convertirse en `BOOLEAN`, y la validación compararía `1` con `true`. |
| Columnas `INT UNSIGNED` → `BIGINT` | El rango de un `INTEGER` de PostgreSQL no cubre el de un entero sin signo de MySQL. |
| `usuario_sistema.last_date` → `TIMESTAMP(0)` | `DATETIME` de MySQL no guarda fracciones de segundo; así coinciden los valores al validar. |

## 5. Arquitectura

![Arquitectura de la migración de RDS for MySQL a Aurora PostgreSQL mediante AWS DMS](img/arquitectura-dms-aurora.png)

**Figura 1.** Arquitectura final. Las etiquetas C1 a C9 remiten a los controles de la lista de comprobación.

## 6. Interpretación de la lista de comprobación en esta arquitectura

| Control                   | Aplicación en la práctica                                                                                                                    |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| Cifrado en tránsito       | TLS con validación del certificado (`verify-full`) en ambos endpoints de DMS.                                                                |
| Cifrado en reposo         | SSE-S3 y SSE-KMS son modalidades propias de Amazon S3. El destino Aurora usa cifrado de almacenamiento con KMS; el bucket usa SSE-KMS.       |
| Bucket protegido          | El bucket del proyecto y el de CloudTrail rechazan peticiones sin TLS y bloquean el acceso público.                                          |
| Mínimo privilegio         | Se aplica a usuarios de base de datos, grupos de seguridad y roles IAM específicos para DMS, DMS Schema Conversion y la instancia de administración. |
| Sin exposición a Internet | Las bases de datos, DMS y la instancia de administración están en las subredes privadas de `vpc-abdan`, sin IP pública ni acceso público. Solo salen hacia las API de AWS a través del NAT Gateway; en producción se añadirían endpoints de VPC. |

---

## Parte I. Permisos y red privada

### Paso 1. Crear los roles IAM

Obtenga el identificador de la cuenta en el menú superior derecho; se usa en las políticas como `<id-cuenta>`. En **IAM > Roles > Create role**, cree estos roles:

| Rol | Entidad de confianza | Permisos |
| --- | --- | --- |
| `dms-vpc-role` | **AWS service > DMS** | Política administrada `AmazonDMSVPCManagementRole` |
| `dms-cloudwatch-logs-role` | **AWS service > DMS** | Política administrada `AmazonDMSCloudWatchLogsRole` |
| `$username-abdan-sc-origen-role` | **Custom trust policy** (véase abajo) | Política insertada `leer-secreto-origen` |
| `$username-abdan-sc-destino-role` | **Custom trust policy** | Política insertada `leer-secreto-destino` |
| `$username-abdan-sc-s3-role` | **Custom trust policy** | Política insertada `bucket-conversion` |
| `$username-abdan-admin-role` | **AWS service > EC2** | `AmazonSSMManagedInstanceCore` y política insertada `bucket-admin` |

> `dms-vpc-role` y `dms-cloudwatch-logs-role` deben conservar exactamente esos nombres, porque DMS los busca por nombre. Si ya existen en la cuenta, no los vuelva a crear.

La política de confianza de los tres roles de DMS Schema Conversion es:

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

Políticas insertadas (**Add permissions > Create inline policy > JSON**). En `leer-secreto-destino`, sustituya `sc-origen` por `sc-destino`. Escriba su `$username` real en los ARN: IAM no sustituye variables.

=== "leer-secreto-origen"

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Action": ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"],
          "Resource": "arn:aws:secretsmanager:us-east-1:<id-cuenta>:secret:$username-abdan-sc-origen*"
        }
      ]
    }
    ```

=== "bucket-conversion"

    ```json
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Action": ["s3:ListBucket", "s3:GetBucketLocation", "s3:GetBucketVersioning"],
          "Resource": "arn:aws:s3:::$username-abdan-migracion-<id-cuenta>"
        },
        {
          "Effect": "Allow",
          "Action": ["s3:PutObject", "s3:GetObject", "s3:GetObjectVersion"],
          "Resource": "arn:aws:s3:::$username-abdan-migracion-<id-cuenta>/sc/*"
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
          "Resource": "arn:aws:s3:::$username-abdan-migracion-<id-cuenta>"
        },
        {
          "Effect": "Allow",
          "Action": ["s3:GetObject", "s3:PutObject"],
          "Resource": "arn:aws:s3:::$username-abdan-migracion-<id-cuenta>/*"
        }
      ]
    }
    ```

### Paso 2. Comprobar la red de la práctica

La práctica se realiza en `vpc-abdan` (`10.0.0.0/16`), creada con la plantilla [`vpc-abdan.yaml`](files/vpc-abdan.yaml). Si no existe en la cuenta, consulte con el profesorado antes de desplegarla: el grupo de subredes `abdan-grupo-subredes-rds` tiene un nombre fijo y solo puede existir una vez por región.

En **VPC > Your VPCs**, seleccione `vpc-abdan` y compruebe en **Resource map** que contiene:

| Elemento                   | Valor                                                      |
| -------------------------- | ---------------------------------------------------------- |
| Subred pública             | `PublicSubnet` (`10.0.1.0/24`), con el NAT Gateway         |
| Subredes privadas          | `PrivateSubnet`, `PrivateSubnet2` y `PrivateSubnet3` (`10.0.2.0/24` a `10.0.4.0/24`), en tres zonas de disponibilidad |
| Tabla de rutas privada     | `vpc-abdan-private-rt`, con `0.0.0.0/0` hacia el NAT Gateway |

### Paso 3. Crear los grupos de seguridad

En **VPC > Security groups**, cree estos grupos en `vpc-abdan`. Cree primero `$username-abdan-admin-sg` y `$username-abdan-dms-sg`, ya que los demás hacen referencia a ellos.

| Grupo              | Regla de entrada | Origen                        |
| ------------------ | ---------------- | ----------------------------- |
| `$username-abdan-admin-sg`     | Ninguna          | —                             |
| `$username-abdan-dms-sg`       | Ninguna          | —                             |
| `$username-abdan-mysql-sg`     | TCP 3306         | `$username-abdan-admin-sg` y `$username-abdan-dms-sg` |
| `$username-abdan-aurora-sg`    | TCP 5432         | `$username-abdan-admin-sg` y `$username-abdan-dms-sg` |

`$username-abdan-dms-sg` se usa tanto para la instancia de replicación como para DMS Schema Conversion: ambos se conectan a las bases de datos desde ese grupo.

### Paso 4. Comprobar el grupo de subredes de RDS

En **RDS > Subnet groups**, abra `abdan-grupo-subredes-rds` y compruebe que pertenece a `vpc-abdan` y que contiene las tres subredes privadas. Las dos bases de datos se crearán en él. No lo modifique: es común a todo el grupo.

## Parte II. Almacenamiento, auditoría y alertas

### Paso 5. Crear y proteger el bucket

1. En **S3 > Create bucket**, cree `$username-abdan-migracion-<id-cuenta>` con estos valores:

| Parámetro               | Valor                                      |
| ----------------------- | ------------------------------------------ |
| Bucket type             | General purpose                            |
| Object Ownership        | ACLs disabled                              |
| Block all public access | Activado                                   |
| Bucket Versioning       | Enable                                     |
| Default encryption      | SSE-KMS con la clave administrada `aws/s3` |
| Bucket Key              | Enable                                     |

2. En **Permissions > Bucket policy**, pegue la política siguiente, sustituyendo `NOMBRE_DEL_BUCKET`:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "DenegarTransporteSinTLS",
      "Effect": "Deny",
      "Principal": "*",
      "Action": "s3:*",
      "Resource": [
        "arn:aws:s3:::NOMBRE_DEL_BUCKET",
        "arn:aws:s3:::NOMBRE_DEL_BUCKET/*"
      ],
      "Condition": {
        "Bool": { "aws:SecureTransport": "false" }
      }
    }
  ]
}
```

3. Descargue en su equipo el paquete de certificados de la región: `https://truststore.pki.rds.amazonaws.com/us-east-1/us-east-1-bundle.pem`.
4. Suba al bucket `00-ud5.sql` y `us-east-1-bundle.pem` bajo el prefijo `entrada/`, y el contenido de `scripts/` bajo el prefijo `scripts/`. El prefijo `sc/` lo utilizará DMS Schema Conversion, que exige el control de versiones activado.

### Paso 6. Activar CloudTrail

1. Abra **CloudTrail > Trails > Create trail** y configure:

| Parámetro                   | Valor                                                      |
| --------------------------- | ---------------------------------------------------------- |
| Trail name                  | `$username-abdan-trail`                                                |
| Storage location            | Create new S3 bucket                                       |
| Log file SSE-KMS encryption | Desactivado (el bucket conserva su cifrado predeterminado) |
| Log file validation         | Enabled                                                    |
| *CloudWatch Logs*           | Desactivado                                                |
| *Log events*                | Management events y Data events                            |
| *API activity*              | Read y Write                                               |
| Registro recursivo          | Deshabilitado                                              |
| Entrega de notificación SNS | Deshabilitado                                              |

> Una cuenta admite como máximo 5 registros de seguimiento por región. Si al crear el suyo aparece un error de límite, avise al profesorado y elimine su registro en cuanto termine el paso 31.

2. En **Data events**, seleccione **S3**, use una plantilla personalizada y limite el registro a `resources.ARN` que empiece por `arn:aws:s3:::$username-abdan-migracion-<id-cuenta>/`.
3. Cree el registro. A continuación, en el bucket que ha creado CloudTrail, compruebe que **Block all public access** está activado y **añada** la instrucción `DenegarTransporteSinTLS` a la política existente, sin eliminar las instrucciones de CloudTrail.

### Paso 7. Crear la notificación de errores

1. En **SNS > Topics**, cree el tema estándar `$username-abdan-dms-alertas`.
2. Cree una suscripción **Email** y confírmela desde su correo.
3. En **Access policy**, añada esta instrucción a la lista `Statement`, sustituyendo el ARN del tema:

```json
{
  "Sid": "PermitirEventBridge",
  "Effect": "Allow",
  "Principal": { "Service": "events.amazonaws.com" },
  "Action": "sns:Publish",
  "Resource": "ARN_DEL_TEMA"
}
```

4. En **EventBridge > Rules > Create rule**, cree `$username-abdan-dms-fallos` en el bus `default`, de tipo **Rule with an event pattern**, con este patrón personalizado:

```json
{
  "source": ["aws.dms"],
  "detail-type": ["DMS Replication Task State Change"],
  "detail": {
    "category": ["Failure"]
  }
}
```

5. Seleccione como destino el tema `$username-abdan-dms-alertas` y cree la regla.

> La cuenta es compartida: con este patrón, la regla avisaría de los fallos de las tareas de todo el grupo. En los pasos 24 y 25 se añadirá al patrón el ARN de cada una de sus tareas, en el campo `resources`, antes de iniciarlas.

## Parte III. Bases de datos

### Paso 8. Crear el grupo de parámetros de MySQL

1. El grupo de subredes es el común `abdan-grupo-subredes-rds` (paso 4).
2. En **RDS > Parameter groups**, cree `$username-abdan-mysql80-params`, con motor MySQL Community y familia `mysql8.0`.
3. Edite el grupo y establezca:

| Parámetro                  | Valor  | Finalidad                     |
| -------------------------- | ------ | ----------------------------- |
| `binlog_format`            | `ROW`  | Captura de cambios por DMS    |
| `binlog_row_image`         | `full` | Imagen completa de cada fila  |
| `require_secure_transport` | `1`    | Rechazo de conexiones sin TLS |

### Paso 9. Crear la instancia de origen

En **RDS > Databases > Create database**, elija **Full configuration** y **MySQL**:

| Parámetro              | Valor                                          |
| ---------------------- | ---------------------------------------------- |
| Engine version         | MySQL 8.0 (última versión ofrecida, con RDS Extended Support) |
| Template               | Dev/Test                                       |
| Deployment             | Single-AZ, una instancia                       |
| DB instance identifier | `$username-abdan-mysql`                                    |
| Master username        | `admin`                                        |
| Credentials            | Self managed                                   |
| Instance class         | `db.t3.small`                                  |
| Storage                | General Purpose, 20 GiB, sin autoescalado      |
| VPC y DB subnet group  | `vpc-abdan` y `abdan-grupo-subredes-rds`                   |
| Public access          | No                                             |
| VPC security group     | `$username-abdan-mysql-sg` (retire `default`)              |
| Initial database name  | `ud5`                                          |
| DB parameter group     | `$username-abdan-mysql80-params`                           |
| Automated backups      | Activados, retención de 1 día                  |
| Encryption             | Activado, clave `aws/rds`                      |
| Enhanced Monitoring    | Desactivado                                    |
| Deletion protection    | Desactivado                                    |

> Las copias de seguridad automáticas no son opcionales: en RDS for MySQL activan el registro binario que necesita CDC.

### Paso 10. Crear el clúster de destino

En **Create database**, elija **Aurora (PostgreSQL Compatible)**:

| Parámetro                                  | Valor                                   |
| ------------------------------------------ | --------------------------------------- |
| Engine version                             | Aurora PostgreSQL 17 (17.4 o posterior) |
| Template                                   | Dev/Test                                |
| DB cluster identifier                      | `$username-abdan-aurora`                            |
| Master username                            | `adminud5`                              |
| Credentials                                | Self managed                            |
| Cluster storage                            | Aurora Standard                         |
| Instance class                             | Burstable, `db.t3.medium`               |
| Aurora Replica                             | No crear                                |
| VPC y DB subnet group                      | `vpc-abdan` y `abdan-grupo-subredes-rds`            |
| Public access                              | No                                      |
| VPC security group                         | `$username-abdan-aurora-sg` (retire `default`)      |
| Initial database name                      | `ud5`                                   |
| Encryption                                 | Activado, clave `aws/rds`               |
| Enhanced Monitoring y Performance Insights | Desactivados                            |
| Deletion protection                        | Desactivado                             |

Anote el **writer endpoint** del clúster y el endpoint de `$username-abdan-mysql`.

### Paso 11. Crear la instancia de administración

1. En **EC2 > Launch instance**, cree `$username-abdan-admin` con **Amazon Linux 2023**, tipo `t3.micro` y **Proceed without a key pair**: el acceso se hace con Session Manager.
2. En la configuración de red, seleccione `vpc-abdan`, la subred `PrivateSubnet`, **Auto-assign public IP: Disable** y el grupo `$username-abdan-admin-sg`.
3. En **Advanced details > IAM instance profile**, elija `$username-abdan-admin-role`.
4. Cuando la instancia supere las comprobaciones, conéctese con **Connect > Session Manager**.
5. Ejecute, los siguientes comandos sustituyendo los valores entre ángulos:

```bash
sudo -iu ec2-user

cat >> ~/.bashrc <<'FIN'
export AWS_DEFAULT_REGION=us-east-1
export username=<su-username>
export BUCKET=$username-abdan-migracion-<id-cuenta>
export MYSQL_HOST=<endpoint-de-la-instancia-mysql>
export AURORA_HOST=<writer-endpoint-del-cluster-aurora>
export CA=$HOME/ud5/us-east-1-bundle.pem
alias my='mysql -h $MYSQL_HOST -u admin -p --ssl-ca=$CA --ssl-verify-server-cert --default-character-set=utf8mb4'
alias pg='psql "host=$AURORA_HOST port=5432 dbname=ud5 user=adminud5 sslmode=verify-full sslrootcert=$CA"'
FIN

source ~/.bashrc

sudo dnf install -y mariadb105 postgresql17
mkdir -p ~/ud5/evidencias && cd ~/ud5
aws s3 cp s3://$BUCKET/entrada/ . --recursive
aws s3 cp s3://$BUCKET/scripts/ . --recursive
```

> Si `postgresql17` no está disponible, consulte `dnf list 'postgresql1*'` e instale la versión más reciente. La instancia no tiene IP pública: los repositorios y Session Manager se alcanzan a través del NAT Gateway de `vpc-abdan`.

!!! tip

    Si al ejecutar `source ~/.bashrc` tenemos un error de sintaxis o no se generan las variables, tendremos que editar manualmente el fichero `~/.bashrc`
    ```bash
    nano ~/.bashrc
    ```
    e insertar las variables manualmente al final del fichero.

6. Compruebe que las bases de datos solo tienen direcciones privadas y que el bucket rechaza las peticiones sin TLS:

```bash
getent hosts $MYSQL_HOST $AURORA_HOST
aws s3 ls s3://$BUCKET --endpoint-url http://s3.us-east-1.amazonaws.com
```

El primer comando debe devolver direcciones `10.0.x.x`, y el segundo, `AccessDenied`.

### Paso 12. Cargar y preparar el origen

Se crean en MySQL dos usuarios: `dms_user`, para la tarea de DMS, y `sc_user`, para DMS Schema Conversion. Sus contraseñas se leen en las variables de sesión `CLAVE_DMS` y `CLAVE_SC`. Puede revisar las sentencias en el fichero `00-fuente-usuario-dms.sql`.

Ejecute este paso y los siguientes desde `~/ud5`, en la misma sesión si es posible, ya que las variables no se conservan entre sesiones. Anote las contraseñas en un lugar seguro: se usarán de nuevo en los secretos y en los puntos de enlace.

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

!!! note

    Recuerda que `my` es un comando que creamos en el paso 11 que equivale a:
    
    ```bash
    mysql -h $MYSQL_HOST -u admin -p --ssl-ca=$CA --ssl-verify-server-cert --default-character-set=utf8mb4
    ```
    Hemos creado un comando similar para postgres que se llama `pg`

Las dos cuentas solo se admiten desde la VPC y exigen TLS. Sus privilegios son los mínimos que documenta AWS:

| Usuario    | Privilegio                                 | Justificación                               |
| ---------- | ------------------------------------------ | ------------------------------------------- |
| `dms_user` | `SELECT` sobre `ud5.*`                     | Lectura de la carga completa                |
| `dms_user` | `REPLICATION CLIENT` y `REPLICATION SLAVE` | Lectura del registro binario para CDC       |
| `sc_user`  | `SELECT` y `SHOW VIEW` sobre `*.*`         | Lectura de los metadatos para la conversión |

Cada ejecución de `my` y `pg` solicita la contraseña correspondiente.

### Paso 13. Preparar el destino

Se crea en PostgreSQL el usuario `dms_target`, que utilizará la tarea de DMS. El esquema `ud5` y sus tablas los creará DMS Schema Conversion en la parte IV.

=== "Comandos bash"

    ```bash
    pg -v clave_dms="$CLAVE_DMS" -f 01-destino-preparacion.sql
    pg -c "SELECT ssl, version FROM pg_stat_ssl WHERE pid = pg_backend_pid();"
    ```

=== "01-destino-preparacion.sql"

    ```sql
    --8<-- "docs/scripts/01-destino-preparacion.sql"
    ```

La sesión debe indicar `ssl = t`.

Ahora vamos a comprobar que el sistema rechaza las conexiones sin ssl:

```sql
psql "host=$AURORA_HOST port=5432 dbname=ud5 user=adminud5 sslmode=disable" -c "SELECT 1;"
```

El resultado debería ser un error FATAL similar a este:

```sql
FATAL:  no pg_hba.conf entry for host "...", user "adminud5", database "ud5", no encryption
```

### Paso 14. Registrar la línea base

```bash
my -N -B ud5 < 04-integridad-mysql.sql | LC_ALL=C sort > evidencias/base-mysql.tsv
cat evidencias/base-mysql.tsv
```

El resultado debe mostrar las 9 tablas y los recuentos del apartado 4.

## Parte IV. Conversión del esquema

### Paso 15. Crear el grupo de subredes de DMS e importar el certificado

1. En **DMS > Subnet groups**, cree `$username-abdan-dms-subredes` en `vpc-abdan` con las tres subredes privadas. DMS no puede usar el grupo de subredes de RDS: necesita uno propio, que compartirán DMS Schema Conversion y la instancia de replicación.
2. En **DMS > Certificates > Import certificate**, importe `us-east-1-bundle.pem` con el identificador `$username-abdan-rds-ca`.

### Paso 16. Guardar las credenciales en Secrets Manager

En **Secrets Manager > Store a new secret**, cree dos secretos de tipo **Other type of secret**, con los pares clave-valor `username` y `password` y la clave de cifrado `aws/secretsmanager`:

| Secret name        | `username` | `password`                  |
| ------------------ | ---------- | --------------------------- |
| `$username-abdan-sc-origen` | `sc_user`  | La contraseña de `CLAVE_SC` |
| `$username-abdan-sc-destino` | `adminud5` | La contraseña de `adminud5` |

> DMS Schema Conversion necesita en el destino un usuario con el rol `rds_superuser`, que solo tiene el usuario maestro del clúster. Por eso el secreto de destino usa `adminud5`.

Deje la rotación automática desactivada: la práctica dura una sesión.

### Paso 17. Crear el perfil de instancia y los proveedores de datos

1. En **DMS > Instance profiles > Create instance profile**, configure:

| Parámetro                  | Valor                                                             |
| -------------------------- | ----------------------------------------------------------------- |
| Name                       | `$username-abdan-sc-perfil`                                                   |
| Network type               | IPv4                                                              |
| Virtual private cloud      | `vpc-abdan`                                                       |
| Subnet group               | `$username-abdan-dms-subredes`                                                 |
| VPC security groups        | `$username-abdan-dms-sg`                                                      |
| Publicly accessible        | Desactivado                                                       |
| Schema conversion settings | Bucket `$username-abdan-migracion-<id-cuenta>`, carpeta `sc`, rol `$username-abdan-sc-s3-role` |

2. En **DMS > Data providers > Create data provider**, cree los dos proveedores introduciendo los datos manualmente:

| Parámetro      | Origen                  | Destino                         |
| -------------- | ----------------------- | ------------------------------- |
| Name           | `$username-abdan-proveedor-mysql` | `$username-abdan-proveedor-aurora` |
| Engine type    | MySQL                   | Amazon Aurora PostgreSQL        |
| Server name    | Endpoint de `$username-abdan-mysql` | Writer endpoint de `$username-abdan-aurora` |
| Port           | 3306                    | 5432                            |
| Database name  | —                       | `ud5`                           |
| SSL mode       | `verify-full`           | `verify-full`                   |
| CA certificate | `$username-abdan-rds-ca`         | `$username-abdan-rds-ca`                 |

### Paso 18. Crear el proyecto de migración

En **DMS > Migration projects > Create migration project**, configure:

| Parámetro            | Valor                                                                  |
| -------------------- | ---------------------------------------------------------------------- |
| Name                 | `$username-abdan-sc-proyecto`                                                      |
| Instance profile     | `$username-abdan-sc-perfil`                                                        |
| Source               | `$username-abdan-proveedor-mysql`, secreto `$username-abdan-sc-origen`, rol `$username-abdan-sc-origen-role`   |
| Target               | `$username-abdan-proveedor-aurora`, secreto `$username-abdan-sc-destino`, rol `$username-abdan-sc-destino-role`  |
| Transformation rules | Editor JSON con el contenido de `reglas-conversion.json`               |

```json
--8<-- "docs/scripts/reglas-conversion.json"
```

Antes de crear el proyecto, revise cada regla y relaciónela con la tabla del apartado 4.

### Paso 19. Evaluar el esquema de origen

1. Abra el proyecto y, en **Schema conversion**, pulse **Launch schema conversion**. La primera vez tarda unos minutos.
2. En el panel del origen, despliegue `$username-abdan-proveedor-mysql`, marque el esquema `ud5` y elija **Actions > Assess**. Confirme con **Assess**.
3. En la pestaña **Summary**, anote cuántos objetos de almacenamiento y de código se convierten automáticamente.
4. En **Action items**, revise los elementos que requieren intervención manual.
5. Elija **Export results > PDF** y guarde el informe como evidencia.

### Paso 20. Convertir y revisar el esquema

1. Con el esquema `ud5` marcado en el panel del origen, elija **Actions > Convert** y confirme.
2. En el panel del destino, despliegue el esquema `ud5` convertido y revise el código de cada tabla. Compruebe que se han aplicado las reglas:

| Tabla                       | Columna                         | Resultado esperado    |
| --------------------------- | ------------------------------- | --------------------- |
| `trabajadores`              | `salariobruto`, `retencionirpf` | Nombres en minúsculas |
| `trabajadores`              | `activo`                        | `SMALLINT`            |
| `aux_countries`             | `id`                            | `BIGINT`              |
| `producto`                  | `id_producto`                   | `BIGINT`              |
| `proveedor`, `trabajadores` | `id_country`                    | `BIGINT`              |
| `usuario_sistema`           | `last_date`                     | `TIMESTAMP(0)`        |

3. Compruebe también cómo se han convertido el atributo `AUTO_INCREMENT`, las claves `UNIQUE` y las claves ajenas.
4. Si alguna regla no se ha aplicado, modifique el proyecto (**Modify > Transformation rules**), guarde los cambios y repita la conversión.
5. Marque el esquema `ud5` en el panel del destino y elija **Actions > Save as SQL**. El código convertido se guarda en el prefijo `sc/` del bucket; descárguelo como evidencia:

```bash
aws s3 ls s3://$BUCKET/sc/ --recursive
aws s3 cp s3://$BUCKET/sc/ evidencias/sc/ --recursive
```

### Paso 21. Aplicar el esquema y preparar la carga

1. En el panel del destino, con el esquema `ud5` marcado, elija **Actions > Apply changes** y confirme con **Apply**.
2. Compruebe desde `$username-abdan-admin` que las tablas existen con los tipos esperados:

```bash
pg -c "\dt ud5.*"
pg -c "\d ud5.trabajadores"
```

3. Conceda los permisos a `dms_target` y retire las claves ajenas, guardando su definición para restablecerlas en el corte:

=== "Comandos bash"

    ```bash
    pg -f 02-destino-preparar-carga.sql
    ```

=== "02-destino-preparar-carga.sql"

    ```sql
    --8<-- "docs/scripts/02-destino-preparar-carga.sql"
    ```

El resultado debe listar las 6 claves ajenas guardadas en `migracion.fk_pendientes`.

## Parte V. Configuración de DMS

### Paso 22. Crear la instancia de replicación

En **DMS > Provisioned instances**, cree la instancia:

| Parámetro                | Valor                                       |
| ------------------------ | ------------------------------------------- |
| Name                     | `$username-abdan-dms-ri`                                |
| Instance class           | `dms.t3.medium`                             |
| Engine version           | La predeterminada, siempre 3.5.4 o superior |
| High Availability        | Dev or test workload (Single-AZ)            |
| Allocated storage        | 50 GiB                                      |
| Replication subnet group | `$username-abdan-dms-subredes`                           |
| Public accessible        | Desactivado                                 |
| VPC security group       | `$username-abdan-dms-sg`                                |
| AWS KMS key              | `aws/dms`                                   |

### Paso 23. Crear los endpoints

Cree dos endpoints en **DMS > Endpoints**:

| Parámetro                      | Origen                              | Destino                             |
| ------------------------------ | ----------------------------------- | ----------------------------------- |
| Endpoint type                  | Source endpoint                     | Target endpoint                     |
| Endpoint identifier            | `$username-abdan-origen-mysql`                  | `$username-abdan-destino-aurora`                |
| Source/Target engine           | MySQL                               | Amazon Aurora PostgreSQL            |
| Access to endpoint database    | Provide access information manually | Provide access information manually |
| Server name                    | Endpoint de `$username-abdan-mysql`             | Writer endpoint de `$username-abdan-aurora`     |
| Port                           | 3306                                | 5432                                |
| Secure Socket Layer (SSL) mode | `verify-full`                       | `verify-full`                       |
| CA certificate                 | `$username-abdan-rds-ca`                     | `$username-abdan-rds-ca`                     |
| User name                      | `dms_user`                          | `dms_target`                        |
| Database name                  | —                                   | `ud5`                               |

Antes de guardar cada endpoint, ejecute **Test endpoint connection** con `$username-abdan-dms-ri`. Ambas pruebas deben finalizar como **successful**.

### Paso 24. Probar la notificación de errores

Se creará una tarea que falla deliberadamente al no encontrar ninguna tabla.

1. En **Database migration tasks > Create task**, configure `$username-abdan-prueba-fallo` con la instancia y los endpoints anteriores, **Migrate existing data**, **Do nothing** y **Start migration task: Manually later**.
2. En **Table mappings**, abra el editor JSON y pegue:

```json
{
  "rules": [
    {
      "rule-type": "selection",
      "rule-id": "1",
      "rule-name": "tabla-inexistente",
      "object-locator": { "schema-name": "ud5", "table-name": "tabla_inexistente" },
      "rule-action": "include"
    }
  ]
}
```

3. Copie el ARN de la tarea y añádalo a la regla `$username-abdan-dms-fallos` (**EventBridge > Rules > Edit > Event pattern**):

```json
{
  "source": ["aws.dms"],
  "detail-type": ["DMS Replication Task State Change"],
  "resources": ["ARN_TAREA_PRUEBA"],
  "detail": {
    "category": ["Failure"]
  }
}
```

4. Inicie la tarea y espere a que su estado sea **Failed**.
5. Compruebe la llegada del correo de SNS, conserve la captura y elimine la tarea.

## Parte VI. Migración

### Paso 25. Crear la tarea principal

Cree la tarea `$username-abdan-migracion` con estos valores:

| Parámetro                           | Valor                                               |
| ----------------------------------- | --------------------------------------------------- |
| Migration type                      | Migrate existing data and replicate ongoing changes |
| Target table preparation mode       | Do nothing                                          |
| Stop task after full load completes | Don't stop                                          |
| LOB column settings                 | Limited LOB mode, 32 KB                             |
| Data validation                     | Turn on                                             |
| Task logs / CloudWatch logs         | Turn on                                             |
| Premigration assessment             | Desactivado                                         |
| Start migration task                | Manually later                                      |

En **Table mappings**, utilice el editor JSON. La regla de minúsculas es necesaria porque la tarea de DMS no conoce las reglas del proyecto de conversión: sin ella buscaría en el destino la columna `salarioBruto`.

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

En la configuración de la tarea, cambie al **JSON editor** y compruebe que `ValidationSettings` contiene estos valores:

```json
"EnableValidation": true,
"HandleCollationDiff": true
```

Cree la tarea, sustituya en la regla `$username-abdan-dms-fallos` el ARN de la tarea de prueba por el de esta tarea e iníciela con **Actions > Restart/Resume**.

> `HandleCollationDiff` es necesario porque tres tablas tienen claves primarias `VARCHAR`. MySQL y PostgreSQL pueden ordenarlas de manera distinta, lo que causaría falsos positivos en la validación.

### Paso 26. Supervisar la carga

1. Abra la tarea y consulte **Table statistics**. Espere a que cada tabla indique **Table completed** y **Validated**.
2. Compruebe que la columna **Full load rows** coincide con el apartado 4 y que la tarea pasa a **Load complete, replication ongoing**.
3. Verifique que las conexiones de DMS usan TLS:

```bash
pg -c "SELECT a.usename, s.ssl, s.version, s.cipher
       FROM pg_stat_ssl s JOIN pg_stat_activity a USING (pid)
       WHERE a.usename = 'dms_target';"

my -e "SELECT t.processlist_user, s.variable_value AS tls
       FROM performance_schema.status_by_thread s
       JOIN performance_schema.threads t USING (thread_id)
       WHERE s.variable_name = 'Ssl_version'
         AND t.processlist_user = 'dms_user';"
```

### Paso 27. Configurar la supervisión en CloudWatch

1. Abra **CloudWatch > Log groups > `dms-tasks-$username-abdan-dms-ri`** y examine la secuencia `dms-task-*`.
2. En **Metrics > All metrics > DMS**, seleccione las métricas de la tarea `CDCLatencySource`, `CDCLatencyTarget`, `CDCIncomingChanges` y `FullLoadThroughputRowsTarget`.
3. Cree el panel `$username-abdan-migracion` con esas métricas. Debido al reducido volumen, la carga puede aparecer como un único punto.
4. Cree la alarma `$username-abdan-latencia-cdc` sobre `CDCLatencyTarget`, con la condición **mayor que 60 segundos** durante un periodo de un minuto, y notificación a `$username-abdan-dms-alertas`.

### Paso 28. Probar la replicación

Con la tarea en curso, ejecute la transacción de prueba:

```bash
my < 06-prueba-cdc.sql
```

La transacción inserta una fila en `log` y otra en `producto`, actualiza una fila de `producto` y otra de `trabajadores`, y elimina una fila de `log`. Compruebe el resultado:

```bash
pg -c "SELECT id_producto, codigo, nombre, descripcion, coste
       FROM ud5.producto WHERE id_producto IN (1, 1024) ORDER BY 1;"
```

En **Table statistics** deben figurar los cambios: `log` (1 inserción y 1 eliminación), `producto` (1 inserción y 1 actualización) y `trabajadores` (1 actualización).

### Paso 29. Realizar la conmutación

En un sistema real, la aplicación permanecería detenida desde el inicio de este paso.

1. Confirme que no se producen escrituras en el origen.
2. Compruebe que `CDCLatencyTarget` es próxima a cero, que `CDCIncomingChanges` vale cero y que todas las tablas continúan en **Validated**.
3. Detenga la tarea con **Actions > Stop**.
4. Consulte los posibles fallos de validación, cuyo resultado debe ser cero:

```bash
pg -c "SELECT count(*) FROM awsdms_control.awsdms_validation_failures_v1;"
```

5. Restablezca las claves ajenas y ajuste las secuencias:

=== "Comandos bash"

    ```bash
    pg -f 03-destino-postcarga.sql
    ```

=== "03-destino-postcarga.sql"

    ```sql
    --8<-- "docs/scripts/03-destino-postcarga.sql"
    ```

El script muestra un aviso por cada secuencia ajustada.

## Parte VII. Verificación y cierre

### Paso 30. Verificar la integridad

La validación de DMS es una comprobación del propio servicio. Se añade una verificación independiente mediante consultas equivalentes en ambos motores, que calculan el MD5 de cada fila y suman sus primeros 32 bits; así, el resultado no depende del orden ni de la intercalación.

```bash
my -N -B ud5 < 04-integridad-mysql.sql | LC_ALL=C sort > evidencias/final-mysql.tsv
pg -A -t -F $'\t' -f 05-integridad-postgres.sql | grep -v '^SET$' | LC_ALL=C sort > evidencias/final-aurora.tsv
cat evidencias/final-aurora.tsv
diff evidencias/final-mysql.tsv evidencias/final-aurora.tsv && echo "INTEGRIDAD VERIFICADA"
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

### Paso 31. Reunir las evidencias de auditoría

1. Copie las evidencias al bucket por el endpoint de S3:

```bash
aws s3 cp evidencias/ s3://$BUCKET/evidencias/ --recursive
```

2. En **CloudTrail > Event history**, filtre por **Event source = `dms.amazonaws.com`** y localice `CreateMigrationProject`, `StartMetadataModelConversion`, `CreateReplicationTask`, `StartReplicationTask` y `StopReplicationTask`.
3. Pasados unos minutos, abra un archivo reciente del bucket de CloudTrail y localice un evento de datos `PutObject` o `GetObject` sobre `$username-abdan-migracion-<id-cuenta>`.

### Paso 32. Retirar los accesos de migración

Terminada la migración, los usuarios y secretos de migración dejan de ser necesarios:

```bash
my -e "DROP USER 'dms_user'@'10.0.%'; DROP USER 'sc_user'@'10.0.%';"
pg -c "REVOKE ALL ON ALL TABLES IN SCHEMA ud5 FROM dms_target;" \
   -c "REVOKE ALL ON SCHEMA ud5 FROM dms_target;" \
   -c "ALTER ROLE dms_target NOLOGIN;"
```

En **Secrets Manager**, elimine `$username-abdan-sc-origen` y `$username-abdan-sc-destino` (**Actions > Delete secret**, con el periodo de espera mínimo de 7 días). En un caso real, cambie también la contraseña de `adminud5`.

## 7. Lista de comprobación

Marque cada control únicamente cuando disponga de la evidencia indicada.

| Control                                                                                      | Evidencia exigida                                                              | Paso          | Comprobado |
| -------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |:-------------:|:----------:|
| Los datos viajan cifrados (TLS, SSH o IPsec).                                                | Proveedores y endpoints en `verify-full` y consultas de sesiones TLS de DMS    | 17, 23, 26    | ☐          |
| El destino cifra los datos en reposo (SSE-S3 o SSE-KMS).                                     | Aurora con **Encryption: Enabled** y bucket con SSE-KMS                        | 5, 10         | ☐          |
| El *bucket* deniega las peticiones sin TLS y bloquea el acceso público.                      | Política, bloqueo de acceso público y `AccessDenied` por HTTP                  | 5, 6, 11      | ☐          |
| Los roles y usuarios tienen solo los permisos necesarios.                                    | Roles IAM, privilegios de `dms_user`, `sc_user` y `dms_target`, y su retirada  | 1, 12, 21, 32 | ☐          |
| Los recursos no están expuestos a Internet (subredes privadas, sin IP ni acceso público).    | Subredes privadas, **Public access: No** y direcciones `10.0.x.x`              | 2, 9, 10, 11  | ☐          |
| Las métricas y registros de cada transferencia se envían a CloudWatch.                       | Grupo de registros, panel y alarma                                             | 27            | ☐          |
| Existe una notificación ante errores (EventBridge y SNS).                                    | Regla, suscripción confirmada y correo de la tarea fallida                     | 7, 24         | ☐          |
| CloudTrail registra la actividad sobre los recursos implicados.                              | Registro activo, eventos de DMS y evento de datos de S3                        | 6, 31         | ☐          |
| La integridad final se ha verificado con recuentos y sumas de comprobación.                  | Tablas en **Validated**, cero fallos y `diff` sin diferencias                  | 26, 29, 30    | ☐          |

## 8. Resolución de problemas

| Síntoma                                          | Causa probable                                | Actuación                                                                                                         |
| ------------------------------------------------ | --------------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| No se conecta Session Manager                    | Sin salida a Internet o sin permisos          | Compruebe que la instancia está en una subred privada con ruta al NAT Gateway y que usa el perfil `$username-abdan-admin-role`. |
| **Launch schema conversion** o **Assess** fallan | Red, secreto o rol del proyecto               | Revise que `$username-abdan-mysql-sg` y `$username-abdan-aurora-sg` admiten `$username-abdan-dms-sg`, los secretos y sus roles, y el grupo de registros `dms-tasks-sct*` en CloudWatch. Compruebe también que el perfil de instancia usa subredes privadas de `vpc-abdan`. |
| No se aplica una regla de transformación         | Patrón o nombre de columna incorrecto         | Compruebe el nombre exacto en el panel del origen, modifique el proyecto y repita **Convert**.                    |
| `dnf` agota el tiempo de espera                  | Sin ruta al NAT Gateway                       | Compruebe que la subred usa la tabla `vpc-abdan-private-rt`.                                                      |
| Falla la prueba de conexión por tiempo de espera | Grupo de seguridad                            | Compruebe las entradas desde `$username-abdan-dms-sg`.                                                                        |
| Error de certificado                             | Certificado o nombre de servidor incorrecto   | Use `$username-abdan-rds-ca` y el endpoint exacto de la consola.                                                           |
| Error de autenticación de MySQL                  | Complemento de autenticación                  | Ejecute `ALTER USER 'dms_user'@'10.0.%' IDENTIFIED WITH mysql_native_password BY '<clave>';` y repita la prueba. |
| Tabla en **Table error**                         | Tabla no creada o columna distinta            | Revise el registro de la tarea, la regla de minúsculas de la tarea y el esquema aplicado en el paso 21.           |
| Tabla en error por clave ajena                   | No se ejecutó `02-destino-preparar-carga.sql` | Detenga la tarea, ejecute el script y use **Restart** en la tarea.                                                |
| Falla CDC por el registro binario                | Parámetros no aplicados o copias desactivadas | Revise el paso 8, reinicie `$username-abdan-mysql` y compruebe la retención.                                                  |
| No llega el correo                               | Suscripción sin confirmar o política del tema | Revise el paso 7 y las invocaciones fallidas de la regla.                                                         |

## 9. Limpieza de recursos

Elimine los recursos en este orden para evitar dependencias y consumo de crédito:

1. Tarea `$username-abdan-migracion`, endpoints de DMS y `$username-abdan-dms-ri`.
2. Proyecto `$username-abdan-sc-proyecto`, proveedores de datos, perfil `$username-abdan-sc-perfil`, `$username-abdan-dms-subredes` y el certificado importado.
3. Instancia y clúster `$username-abdan-aurora`, e instancia `$username-abdan-mysql`, sin instantánea final.
4. Grupo de parámetros `$username-abdan-mysql80-params`.
5. Instancia `$username-abdan-admin`.
6. Registro `$username-abdan-trail`, alarma, panel, regla de EventBridge y tema de SNS.
7. Buckets, tras vaciarlos incluyendo sus versiones.
8. Grupos de seguridad. No elimine `vpc-abdan` ni `abdan-grupo-subredes-rds`, que son comunes.
9. Roles `$username-abdan-sc-origen-role`, `$username-abdan-sc-destino-role`, `$username-abdan-sc-s3-role` y `$username-abdan-admin-role`. Conserve `dms-vpc-role` y `dms-cloudwatch-logs-role` si la cuenta tiene otros recursos de DMS.

## 10. Entrega

Entregue una memoria en PDF con:

1. La lista de comprobación completada y las capturas exigidas, sin contraseñas ni valores secretos.
2. El informe de evaluación de DMS Schema Conversion, el código convertido (`evidencias/sc/`) y los archivos `final-mysql.tsv` y `final-aurora.tsv`.
3. La respuesta razonada a estas cuestiones:
   - ¿Por qué se retiran las claves ajenas antes de la carga y se restablecen después de detener la tarea?
   - ¿Qué elementos de acción mostró el informe de evaluación? Para cada regla de transformación, indique qué tipo habría generado la conversión sin ella y qué consecuencia habría tenido en la validación o en las consultas.
   - La intercalación `utf8mb4_0900_ai_ci` no distingue mayúsculas ni acentos. ¿Qué consecuencias tiene para `producto_unique` y `usuario_sistema.email` en PostgreSQL y cómo las resolvería?
   - El secreto de destino usa el usuario maestro `adminud5`. ¿Por qué lo exige DMS Schema Conversion y qué medidas compensan ese privilegio elevado?
   - ¿Qué limitación tiene una suma basada en 32 bits de MD5 y qué alternativa propondría para un entorno auditado?
   - ¿Qué cambiaría en la arquitectura si el origen estuviera en un centro de datos local?
   - El tráfico hacia S3 y las API de AWS sale por el NAT Gateway. ¿Qué endpoints de VPC añadiría para que no saliese de la red de AWS por direcciones públicas y cómo cambiaría el coste?

## Referencias

- [Conversión de esquemas con DMS Schema Conversion](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_SchemaConversion.html)
- [Requisitos previos de DMS Schema Conversion](https://docs.aws.amazon.com/dms/latest/userguide/set-up.html)
- [Reglas de transformación de DMS Schema Conversion](https://docs.aws.amazon.com/dms/latest/userguide/schema-conversion-transformation-rules.html)
- [Uso de MySQL como origen de AWS DMS](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Source.MySQL.html)
- [Uso de PostgreSQL como destino de AWS DMS](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Target.PostgreSQL.html)
- [Validación de datos en AWS DMS](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Validating.html)
- [Uso de SSL con AWS DMS](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Security.SSL.html)
- [Eventos de DMS en Amazon EventBridge](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_EventBridge.html)
- [Supervisión de tareas de AWS DMS](https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Monitoring.html)
- [SSL/TLS en Amazon Aurora](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/UsingWithRDS.SSL.html)
