# Notas para el profesorado

**Documento reservado: contiene los valores de referencia de la verificación.**

## Práctica corta de DataSync: preparación de la cuenta de empresa

La práctica corta se realiza en la cuenta de empresa, en `eu-south-2`, porque el rol `voclabs` del Learner Lab no permite `datasync:CreateLocationEfs`. Antes de la sesión, el profesorado crea estos recursos comunes. Sustituya `<id-cuenta>` por el identificador de la cuenta.

| Recurso | Nombre | Para qué |
| --- | --- | --- |
| Rol + perfil de instancia | `ABDAN-EC2-EFS-S3` | Instancia EC2 del alumnado: Session Manager y `aws s3 sync` hacia `*-abdan-copia-*` |
| Rol | `ABDAN-DataSync-EFS-S3` | Lo asume DataSync para montar el EFS (ubicación con TLS 1.2) y escribir en `*-abdan-copia-*` |
| Grupo de registros | `/aws/datasync/abdan` | Registros de todas las tareas |
| Política de recursos de CloudWatch Logs | `abdan-datasync-logs` | Permite a DataSync escribir en ese grupo |

Los permisos sobre EFS no van en los roles: los concede la política del sistema de archivos que crea cada alumno o alumna.

### 1. Rol `ABDAN-EC2-EFS-S3`

=== "Consola AWS"

    1. **IAM → Roles → Crear rol**. **Tipo de entidad de confianza**: **Servicio de AWS**; **Caso de uso**: **EC2**.
    2. Añada la política administrada `AmazonSSMManagedInstanceCore`.
    3. **Nombre del rol**: `ABDAN-EC2-EFS-S3`. Pulse **Crear rol**. La consola crea automáticamente el perfil de instancia con el mismo nombre.
    4. Abra el rol → **Agregar permisos → Crear política insertada → JSON**, pegue la política `abdan-s3-copia-ec2` y guárdela con ese nombre.

=== "AWS CLI"

    ```bash
    # abdan-s3-copia-ec2.json contiene la política insertada que figura más abajo
    cat > confianza-ec2.json <<'EOF'
    {
      "Version": "2012-10-17",
      "Statement": [{ "Effect": "Allow", "Principal": { "Service": "ec2.amazonaws.com" }, "Action": "sts:AssumeRole" }]
    }
    EOF
    aws iam create-role --role-name ABDAN-EC2-EFS-S3 --assume-role-policy-document file://confianza-ec2.json
    aws iam attach-role-policy --role-name ABDAN-EC2-EFS-S3 \
        --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
    aws iam put-role-policy --role-name ABDAN-EC2-EFS-S3 \
        --policy-name abdan-s3-copia-ec2 --policy-document file://abdan-s3-copia-ec2.json
    aws iam create-instance-profile --instance-profile-name ABDAN-EC2-EFS-S3
    aws iam add-role-to-instance-profile --instance-profile-name ABDAN-EC2-EFS-S3 --role-name ABDAN-EC2-EFS-S3
    ```

Política insertada `abdan-s3-copia-ec2`:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:ListBucket", "s3:GetBucketLocation"],
      "Resource": "arn:aws:s3:::*-abdan-copia-*"
    },
    {
      "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"],
      "Resource": "arn:aws:s3:::*-abdan-copia-*/*"
    }
  ]
}
```

### 2. Rol `ABDAN-DataSync-EFS-S3`

=== "Consola AWS"

    1. **IAM → Roles → Crear rol**. **Tipo de entidad de confianza**: **Política de confianza personalizada**; pegue la política de confianza siguiente.
    2. No añada políticas administradas. **Nombre del rol**: `ABDAN-DataSync-EFS-S3`. Pulse **Crear rol**.
    3. Abra el rol → **Agregar permisos → Crear política insertada → JSON**, pegue la política `abdan-s3-copia-datasync` y guárdela con ese nombre.

=== "AWS CLI"

    ```bash
    # confianza-datasync.json y abdan-s3-copia-datasync.json contienen las políticas que figuran más abajo
    aws iam create-role --role-name ABDAN-DataSync-EFS-S3 \
        --assume-role-policy-document file://confianza-datasync.json
    aws iam put-role-policy --role-name ABDAN-DataSync-EFS-S3 \
        --policy-name abdan-s3-copia-datasync --policy-document file://abdan-s3-copia-datasync.json
    ```

Política de confianza (`confianza-datasync.json`). Las condiciones evitan el problema del *confused deputy*; `:*` al final de `aws:SourceArn` es necesario porque, al crear la ubicación, su ARN aún no existe:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "datasync.amazonaws.com" },
      "Action": "sts:AssumeRole",
      "Condition": {
        "StringEquals": { "aws:SourceAccount": "<id-cuenta>" },
        "ArnLike": { "aws:SourceArn": "arn:aws:datasync:eu-south-2:<id-cuenta>:*" }
      }
    }
  ]
}
```

Política insertada `abdan-s3-copia-datasync`, la que documenta DataSync para un *bucket* de destino:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:GetBucketLocation", "s3:ListBucket", "s3:ListBucketMultipartUploads"],
      "Resource": "arn:aws:s3:::*-abdan-copia-*",
      "Condition": { "StringEquals": { "aws:ResourceAccount": "<id-cuenta>" } }
    },
    {
      "Effect": "Allow",
      "Action": [
        "s3:AbortMultipartUpload", "s3:DeleteObject", "s3:GetObject", "s3:GetObjectTagging",
        "s3:GetObjectVersion", "s3:GetObjectVersionTagging", "s3:ListMultipartUploadParts",
        "s3:PutObject", "s3:PutObjectTagging"
      ],
      "Resource": "arn:aws:s3:::*-abdan-copia-*/*",
      "Condition": { "StringEquals": { "aws:ResourceAccount": "<id-cuenta>" } }
    }
  ]
}
```

### 3. Grupo de registros y política de recursos

Las políticas de recursos de CloudWatch Logs no se pueden crear desde la consola, y la cuenta admite como máximo 10 por región (límite no ampliable). Por eso se crea una sola para toda la clase:

```bash
aws logs create-log-group --log-group-name /aws/datasync/abdan --region eu-south-2
aws logs put-retention-policy --log-group-name /aws/datasync/abdan --retention-in-days 14 --region eu-south-2

cat > abdan-datasync-logs.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "DataSyncLogsToCloudWatchLogs",
      "Effect": "Allow",
      "Principal": { "Service": "datasync.amazonaws.com" },
      "Action": ["logs:PutLogEvents", "logs:CreateLogStream"],
      "Resource": "arn:aws:logs:eu-south-2:<id-cuenta>:log-group:/aws/datasync/abdan:*",
      "Condition": {
        "StringEquals": { "aws:SourceAccount": "<id-cuenta>" },
        "ArnLike": { "aws:SourceArn": "arn:aws:datasync:eu-south-2:<id-cuenta>:task/*" }
      }
    }
  ]
}
EOF
aws logs put-resource-policy --policy-name abdan-datasync-logs \
    --policy-document file://abdan-datasync-logs.json --region eu-south-2

# Comprobación: cuántas políticas de recursos hay ya en la región
aws logs describe-resource-policies --region eu-south-2 --query 'length(resourcePolicies)'
```

### 4. Comprobaciones antes de la sesión

- **`vpc-abdan` con NAT Gateway** (`CrearNatGateway = true`): la instancia está en `PrivateSubnet` sin IP pública, y Session Manager y `dnf` salen por el NAT. La VPC debe tener activados los nombres de host DNS para que se resuelva `fs-….efs.eu-south-2.amazonaws.com`.
- **Permisos del alumnado.** Si sus usuarios no son administradores, necesitan `iam:PassRole` sobre los dos roles `ABDAN-*` (hacia `ec2.amazonaws.com` y `datasync.amazonaws.com`), `iam:ListRoles` e `iam:ListInstanceProfiles` para verlos en la consola, y `ssm:StartSession`.
- **Cuotas.** DataSync admite 100 tareas por cuenta y región; con una tarea por persona no hay problema.
- **Piloto.** Confirme en la consola actual los nombres de los campos del asistente de DataSync (paso 10), en especial la elección de un grupo de registros existente sin crear la política de recursos, y que el montaje sin `iam` del paso 5 devuelve `access denied`.

## Práctica de DMS: estado de la validación

Revisión del 14 de diciembre de 2026: la práctica se reduce a unas 2 h 45 min (21 pasos). El destino pasa a ser **RDS for PostgreSQL 17** y se retiran el *bucket* con SSE-KMS y política de TLS, CloudTrail, EventBridge con SNS, el panel y la alarma de CloudWatch, la tarea de prueba de fallo y la retirada de accesos. Esos temas siguen en los apuntes (07) y en una cuestión de la entrega.

| Elemento | Estado |
|---|---|
| Scripts PostgreSQL 01, 02 y 03 | Ejecutados en PostgreSQL 16 local sobre un esquema equivalente al convertido: se retiran y restablecen las 6 claves ajenas y se ajustan las secuencias, tanto de identidad como con `DEFAULT nextval(...)`. Válidos para RDS for PostgreSQL: no usan nada propio de Aurora. |
| Script PostgreSQL 05 y fórmula de las sumas | Contrastados en la versión anterior. `activo` se convierte a `int` antes de pasar a texto, por si la conversión lo dejase como `BOOLEAN`. |
| Scripts MySQL (00, 04 y 06) | **No ejecutados**: no se dispuso de un servidor MySQL. |
| Pasos de consola, DMS y DMS Schema Conversion | **No ejecutados en AWS.** Basados en la documentación oficial consultada el 14 de diciembre de 2026. |

Se recomienda realizar una ejecución piloto completa antes de utilizarla con el alumnado.

## Preparación de la cuenta para la práctica de DMS

- **Roles de servicio de DMS.** `dms-vpc-role` (`AmazonDMSVPCManagementRole`) y `dms-cloudwatch-logs-role` (`AmazonDMSCloudWatchLogsRole`) tienen nombre fijo y son uno por cuenta. Créelos antes de la sesión si no existen: el alumnado solo comprueba que están.
- **Permisos del alumnado.** Crean sus propios roles `$username-abdan-ud5-2-*`, por lo que necesitan `iam:CreateRole`, `iam:PutRolePolicy`, `iam:AttachRolePolicy` y `iam:PassRole` sobre esos roles (hacia `dms.amazonaws.com` y `ec2.amazonaws.com`). La consola crea automáticamente el perfil de instancia de `$username-abdan-ud5-2-admin`.
- **Red.** `vpc-abdan` con NAT Gateway y endpoint de puerta de enlace de S3, y `abdan-grupo-subredes-rds` con las tres subredes privadas.

## Puntos que debe confirmar la ejecución piloto

1. **MySQL 8.4 como origen de DMS Schema Conversion (riesgo principal).** La lista de orígenes de Schema Conversion nombra MySQL 5.5 a 8.0, pero una nota indica que admite todas las versiones de RDS que figuran como origen de DMS, que incluyen RDS for MySQL 8.4 (DMS 3.5.4 o superior). Si la evaluación o la conversión no reconocen la versión, la alternativa es crear el origen con MySQL 8.0 (con cargo de RDS Extended Support) y el grupo de parámetros `mysql8.0`.
2. **Un solo rol para Schema Conversion (comprobado el 15 de diciembre de 2026).** `$username-abdan-ud5-2-sc` sirve para los dos secretos y para el *bucket*. La consola rechazó el proyecto cuando el permiso `s3:PutObject` se limitaba al prefijo `sc/*`; se amplió a todos los objetos del *bucket*.
3. **Red de DMS Schema Conversion.** Secrets Manager se alcanza por el NAT Gateway y S3 por el endpoint de puerta de enlace. Si **Launch schema conversion** falla, revise el grupo de registros `dms-tasks-sct*`.
4. **Campos de la consola y TLS (resuelto el 16 de diciembre de 2026).** El *bucket* S3 y su rol se indican al crear el proyecto de migración, en **Configuración de acceso al bucket S3**, no en el perfil de instancia. Schema Conversion no admite `verify-ca` ni `verify-full` en los proveedores, y DMS no admite `require` con MySQL (error «Schema conversion does not support the engine type mysql with ssl mode require»). Solución: proveedor MySQL en `none`, `require_secure_transport = 0` en el grupo de parámetros y TLS exigido por usuario (`dms_user` con `REQUIRE SSL`, `sc_user` sin él). El proveedor PostgreSQL usa `require` y los *endpoints* de la tarea, `verify-full`.
5. **Resultado de la conversión.** Compruebe qué tipos y qué tratamiento de `AUTO_INCREMENT` genera la conversión sin reglas, para orientar la primera cuestión, y que las reglas `change-data-type` se aplican con los nombres de tipo indicados (`SMALLINT`, `BIGINT`, `TIMESTAMP` con precisión 0).
6. **Aplicación sobre el esquema.** El esquema `ud5` no existe antes del paso 15; lo crea DMS Schema Conversion con el usuario `adminud5`. Compruebe que `dms_target` puede crear `awsdms_control` y que la validación no encuentra diferencias.
7. **Autenticación.** En RDS for MySQL 8.4, `mysql_native_password` está desactivado por defecto. Si DMS no acepta `caching_sha2_password`, la tabla de resolución de problemas indica cómo activarlo.
8. **Clases de instancia.** Compruebe en eu-south-2 la disponibilidad de `db.t3.micro` para MySQL 8.4 y PostgreSQL 17, `dms.t3.small` y `t3.micro`, y que `postgresql17` está en los repositorios de Amazon Linux 2023.
9. **Tiempo.** Las esperas se concentran en los pasos 5 a 7 (unos 15 minutos) y en **Launch schema conversion**. Si hay que dividir la práctica, el mejor punto es tras el paso 15, deteniendo las instancias de RDS y eliminando la instancia de replicación, que no se puede detener.

## Decisiones de diseño

- **MySQL 8.4 y no MariaDB.** DMS admite MariaDB como origen y destino de datos, pero DMS Schema Conversion no la incluye entre sus orígenes ni sus destinos. Se usa RDS for MySQL 8.4, dentro del soporte estándar.
- **RDS for PostgreSQL y no Aurora.** Es más barato, se aprovisiona antes y DMS Schema Conversion lo admite como destino (14 a 18). En PostgreSQL 15 y posteriores, `rds.force_ssl` vale 1 por defecto, así que no hace falta grupo de parámetros propio en el destino.
- **Nombres.** Todo recurso del alumnado sigue el patrón `$username-abdan-<recurso>`; los roles, `$username-abdan-ud5-2-<rol>`. Excepciones: los roles de servicio de DMS y los recursos comunes de `vpc-abdan`.
- **Credenciales de los endpoints de la tarea sin Secrets Manager.** Los secretos se usan solo en DMS Schema Conversion, que los exige.
- **Secreto de destino con `adminud5`.** DMS Schema Conversion exige `rds_superuser`. Se compensa con secretos de corta vida, que se eliminan en la limpieza.
- **Claves ajenas.** La conversión las crea; `02-destino-preparar-carga.sql` las guarda y retira antes de la carga, y `03-destino-postcarga.sql` las restablece en la conmutación, sin depender de los nombres que genere la conversión.
- **Valores de referencia.** No cambian: los datos de origen son los mismos.

## Valores de referencia

Línea base, antes del paso 19:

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

Valores finales, tras el paso 19. Las tablas no incluidas no cambian:

| Tabla | Filas | `suma_md5` |
|---|---:|---:|
| `log` | 3 | 6344395343 |
| `producto` | 1024 | 2226151266667 |
| `trabajadores` | 742 | 1578673441298 |

## Orientación para las cuestiones

- **Reglas de transformación:** sin la regla de minúsculas, las columnas `salarioBruto` y `retencionIRPF` exigirían comillas; un `BOOLEAN` en `activo` provocaría diferencias en la validación (1 frente a `true`); un `INTEGER` para `INT UNSIGNED` no admitiría valores superiores a 2.147.483.647; un `TIMESTAMP` con fracciones podría diferir del `DATETIME` de origen.
- **Claves ajenas:** DMS no garantiza el orden de carga de las tablas, por lo que, activas, provocarían fallos de inserción.
- **Regla de minúsculas en la tarea:** el proyecto de conversión y la tarea de DMS son independientes; la tarea lee los nombres del origen y, sin la regla, buscaría en el destino columnas con mayúsculas que no existen.
- **Proveedor de MySQL sin TLS:** Schema Conversion no admite `verify-ca`/`verify-full` y DMS no admite `require` con MySQL. Se compensa con red privada, grupo de seguridad que solo admite `$username-abdan-dms-sg`, un usuario que solo lee metadatos y TLS exigido por usuario a `dms_user`. Las filas viajan por los *endpoints* de la tarea, que usan `verify-full`.
- **Secreto con el usuario maestro:** `rds_superuser` es un requisito documentado; se compensa con secretos temporales, su eliminación al terminar y el cambio de la contraseña maestra.
- **Notificación de errores:** regla de Amazon EventBridge sobre los eventos de DMS (`aws.dms`, cambio de estado de la tarea) con destino un tema de Amazon SNS con suscripción de correo; como alternativa, una alarma de CloudWatch sobre las métricas de la tarea.
