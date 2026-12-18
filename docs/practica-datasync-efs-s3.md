# Práctica corta: de Amazon EFS a Amazon S3 con `aws s3 sync` y AWS DataSync

- **Plataforma:** cuenta de AWS de la empresa, región **Europa (España) `eu-south-2`**
- **Duración estimada:** 55 minutos
- **Red:** VPC `vpc-abdan`, ya desplegada por el profesorado
- **Relación con los apuntes:** [Amazon S3 como destino de datos](02-amazon-s3-destino-datos.md), [AWS DataSync](03-aws-datasync.md) y [Seguridad](07-seguridad-monitorizacion-auditoria.md)

## 1. Planteamiento

La empresa guarda sus facturas y albaranes en un sistema de ficheros Amazon EFS y quiere tener una copia en Amazon S3. Se va a hacer de dos formas para compararlas:

1. Con la **AWS CLI** (`aws s3 sync`), desde una instancia EC2 que tiene montado el EFS.
2. Con **AWS DataSync**, sin instancia intermedia: el servicio lee el EFS y escribe en S3.

En ambos casos se comprobará que la segunda ejecución es **incremental** (solo copia lo que ha cambiado) y que los ficheros temporales `*.tmp` no se copian. Además, el EFS se protege con una **política del sistema de archivos** que solo admite conexiones cifradas con TLS y de identidades IAM concretas.

![Arquitectura de la práctica](img/ud5-practica-datasync.png)

*Las dos vías de la práctica: `aws s3 sync` desde la instancia (A) y DataSync directamente entre EFS y S3 (B).*

!!! info "¿Por qué Amazon EFS y no un servidor NFS local?"
    El caso habitual de esta migración es un **servidor de ficheros de la propia empresa** (un NAS o un servidor Linux que comparte carpetas por NFS) cuyo contenido se quiere copiar a Amazon S3. Reproducirlo exigiría instalar y configurar un servidor NFS en un equipo local o en una máquina virtual, y conectarlo de forma segura con AWS. Para centrar la práctica en la transferencia, se usa **Amazon EFS**, que es un sistema de ficheros NFS gestionado por AWS y que se crea en pocos minutos.

    La operativa sería muy similar con un servidor NFS local:

    - **Con `aws s3 sync`**, no cambia nada: se monta la carpeta compartida en un equipo con la AWS CLI y se ejecutan los mismos comandos.
    - **Con DataSync**, la tarea, las opciones (exclusiones, verificación, ejecución incremental) y la ubicación de destino en S3 son las mismas. La diferencia está en el origen: se crea una ubicación de tipo **NFS** en lugar de **Amazon EFS**, y hace falta desplegar un **agente** de DataSync junto al servidor, como máquina virtual o como instancia EC2, que lee los ficheros y los envía cifrados a AWS. Con EFS no hay agente, porque DataSync accede directamente al sistema de ficheros desde la VPC.

    Los agentes y las ubicaciones NFS se explican en el apartado [AWS DataSync](03-aws-datasync.md) de los apuntes.

Todos los recursos que cree se llaman `$username-abdan-<recurso>`, donde `$username` es la primera letra del nombre, la primera del primer apellido y el segundo apellido completo, en minúsculas y sin tildes (por ejemplo, `rgcenteno-abdan-efs`). Las excepciones son los recursos comunes que ya existen en la cuenta, descritos en el paso 0.

!!! warning "Cuenta compartida"
    Toda la clase trabaja en la misma cuenta y en la misma región. Seleccione siempre **`eu-south-2`**, use solo los recursos que llevan su `$username` y no modifique los recursos comunes.

## 2. Preparación (20 minutos)

### Paso 0. Recursos comunes

El profesorado ha creado estos recursos, que comparte toda la clase. No los cree ni los modifique: solo se seleccionan.

| Recurso                          | Nombre                      | Uso en la práctica                                                                            |
| -------------------------------- | --------------------------- | --------------------------------------------------------------------------------------------- |
| VPC                              | `vpc-abdan` (`10.0.0.0/16`) | Red de todos los recursos                                                                     |
| Rol de IAM y perfil de instancia | `ABDAN-EC2-EFS-S3`          | Identidad de la instancia EC2: Session Manager y escritura en los *buckets* `*-abdan-copia-*` |
| Rol de IAM                       | `ABDAN-DataSync-EFS-S3`     | Identidad que asume DataSync para montar el EFS y escribir en los *buckets* `*-abdan-copia-*` |
| Grupo de registros de CloudWatch | `/aws/datasync/abdan`       | Registros de las tareas de DataSync                                                           |

Las subredes de `vpc-abdan` que se usan son:

| Subred           | CIDR          | Zona de disponibilidad                   | Uso en la práctica                                                 |
| ---------------- | ------------- | ---------------------------------------- | ------------------------------------------------------------------ |
| `PrivateSubnet`  | `10.0.2.0/24` | Primera zona (normalmente `eu-south-2a`) | Instancia EC2, destino de montaje del EFS e interfaces de DataSync |
| `PrivateSubnet2` | `10.0.3.0/24` | Segunda zona                             | Destino de montaje del EFS                                         |
| `PrivateSubnet3` | `10.0.4.0/24` | Tercera zona                             | Destino de montaje del EFS                                         |

La instancia no necesita IP pública: se accede a ella con **Session Manager**, y sale a Internet a través del NAT Gateway de `vpc-abdan`. `PublicSubnet` no se utiliza.

### Paso 1. Grupos de seguridad

Cada elemento tendrá su propio grupo de seguridad, con solo el tráfico que necesita. Así, el EFS no queda abierto a cualquier recurso de `vpc-abdan`, que comparte toda la clase, y cada regla indica con claridad quién puede montar el sistema de ficheros.

En **EC2 → Grupos de seguridad → Crear grupo de seguridad**, en la VPC `vpc-abdan`, cree estos tres grupos **en este orden**, porque el último hace referencia a los dos primeros:

| Grupo                         | Se asigna a                       | Reglas de entrada                                                                          |
| ----------------------------- | --------------------------------- | ------------------------------------------------------------------------------------------ |
| `$username-abdan-ec2-sg`      | La instancia EC2                  | Ninguna: Session Manager no necesita puertos de entrada                                    |
| `$username-abdan-datasync-sg` | Las interfaces de red de DataSync | Ninguna: DataSync solo inicia conexiones hacia el EFS                                      |
| `$username-abdan-efs-sg`      | Los destinos de montaje del EFS   | NFS (2049) desde `$username-abdan-ec2-sg` y NFS (2049) desde `$username-abdan-datasync-sg` |

Las reglas de salida se dejan con el valor predeterminado (todo el tráfico permitido). Las reglas de entrada del EFS no usan direcciones IP sino **grupos de seguridad** como origen: solo los recursos que lleven uno de esos dos grupos podrán llegar al EFS.

### Paso 2. Sistema de ficheros EFS

1. **EFS → Sistemas de archivos → Crear sistema de archivos → Personalizar** (*Customize*).
2. **Nombre**: `$username-abdan-efs`. Mantenga el tipo **Regional** y el cifrado activado.
3. En **Acceso a la red**, elija la VPC `vpc-abdan`. La consola propone un destino de montaje por zona de disponibilidad. Configúrelos según la tabla siguiente, quitando el grupo `default`.
4. Sin copias de seguridad automáticas.
5. Resto de configuraciones por defecto.
6. Cree el sistema de archivos y espere a que los destinos de montaje estén **Disponibles**. Anote el identificador `fs-…`.

| Zona de disponibilidad | ID de subred                                                   | Grupo de seguridad       |
| ---------------------- | -------------------------------------------------------------- | ------------------------ |
| La de `PrivateSubnet`  | `PrivateSubnet` (no `PublicSubnet`, que está en la misma zona) | `$username-abdan-efs-sg` |
| La de `PrivateSubnet2` | `PrivateSubnet2`                                               | `$username-abdan-efs-sg` |
| La de `PrivateSubnet3` | `PrivateSubnet3`                                               | `$username-abdan-efs-sg` |

Los destinos de montaje van en las subredes privadas: el sistema de ficheros no necesita ser accesible desde Internet, solo desde dentro de la VPC.

#### Política del sistema de archivos

Abra `$username-abdan-efs` → pestaña **Política del sistema de archivos** (*File system policy*) → **Editar**. Pegue la siguiente política en el editor, sustituyendo `<id-cuenta>` (aparece en la esquina superior derecha de la consola) y `fs-XXXX`, y pulse **Guardar**:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "SoloRolesABDANDesdeDestinoDeMontaje",
      "Effect": "Allow",
      "Principal": {
        "AWS": [
          "arn:aws:iam::<id-cuenta>:role/ABDAN-EC2-EFS-S3",
          "arn:aws:iam::<id-cuenta>:role/ABDAN-DataSync-EFS-S3"
        ]
      },
      "Action": [
        "elasticfilesystem:ClientMount",
        "elasticfilesystem:ClientWrite",
        "elasticfilesystem:ClientRootAccess"
      ],
      "Resource": "arn:aws:elasticfilesystem:eu-south-2:<id-cuenta>:file-system/fs-XXXX",
      "Condition": { "Bool": { "elasticfilesystem:AccessedViaMountTarget": "true" } }
    },
    {
      "Sid": "DenegarSinTLS",
      "Effect": "Deny",
      "Principal": { "AWS": "*" },
      "Action": "*",
      "Resource": "arn:aws:elasticfilesystem:eu-south-2:<id-cuenta>:file-system/fs-XXXX",
      "Condition": { "Bool": { "aws:SecureTransport": "false" } }
    }
  ]
}
```

| Declaración                           | Efecto                                                                                                                                                                                                                                                                                                                                |
| ------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `SoloRolesABDANDesdeDestinoDeMontaje` | Solo los clientes que se identifican con `ABDAN-EC2-EFS-S3` (la instancia) o `ABDAN-DataSync-EFS-S3` (DataSync) y llegan a través de un destino de montaje pueden montar el EFS (`ClientMount`), escribir en él (`ClientWrite`) y actuar como `root` (`ClientRootAccess`). Cualquier otro cliente, incluido uno anónimo, queda fuera. |
| `DenegarSinTLS`                       | Deniega cualquier acceso que no vaya cifrado con TLS. Una denegación explícita prevalece siempre sobre un permiso.                                                                                                                                                                                                                    |

El grupo de seguridad decide **qué equipos** pueden llegar al puerto 2049; la política decide **qué identidad** puede montar el EFS y **cómo** (cifrado). Las dos capas se suman: como el rol de la instancia es común a la clase, es el grupo de seguridad el que impide que la instancia de otra persona llegue a su EFS.

!!! note "¿Por qué `ClientRootAccess`?"
    Sin esta acción, EFS trata al usuario `root` del cliente como un usuario anónimo sin privilegios (*root squashing*). Los datos del paso 5 se crean con `sudo` en la raíz del EFS, que pertenece a `root`, y DataSync también monta el sistema de archivos como `root`. Sin `ClientRootAccess`, ambas operaciones fallarían por falta de permisos.

### Paso 3. Bucket S3

En **S3 → Crear bucket**, en la región `eu-south-2` (espacio de nombres regional), cree `$username-abdan-copia-<id-cuenta>` con los valores predeterminados (bloqueo de acceso público activado y cifrado SSE-S3). Los roles comunes solo dan acceso a los *buckets* cuyo nombre contiene `-abdan-copia-`, por lo que el nombre debe seguir exactamente este patrón.

### Paso 4. Instancia EC2

En **EC2 → Lanzar instancia**, cree `$username-abdan-ec2`:

| Parámetro                                         | Valor                                                                                            |
| ------------------------------------------------- | ------------------------------------------------------------------------------------------------ |
| AMI                                               | Amazon Linux 2023                                                                                |
| Tipo                                              | `t3.micro`                                                                                       |
| Par de claves                                     | **Continuar sin un par de claves**                                                               |
| Red                                               | VPC `vpc-abdan`, subred `PrivateSubnet`, **Asignar automáticamente la IP pública**: Deshabilitar |
| Grupo de seguridad                                | `$username-abdan-ec2-sg`                                                                         |
| Perfil de instancia de IAM (*Detalles avanzados*) | `ABDAN-EC2-EFS-S3`                                                                               |

El perfil `ABDAN-EC2-EFS-S3` hace que la instancia actúe con el rol del mismo nombre, que es uno de los dos que admite la política del EFS. También le da permiso para usar Session Manager.

Cuando la instancia supere las comprobaciones de estado, conéctese con **Conectar → Session Manager → Conectar**. La sesión se abre con el usuario `ssm-user` en una carpeta del sistema; ejecute primero:

```bash
bash
cd ~
```

### Paso 5. Montar el EFS y crear los datos

Con el comando `nano`, cree en la instancia EC2 un fichero llamado `script.sh`:

```sh
nano script.sh
```

Pegue el siguiente contenido en el fichero, sustituyendo `fs-XXXX`:

```bash
sudo dnf install -y amazon-efs-utils
sudo mkdir -p /mnt/efs
# tls: cifrado en tránsito; iam: el cliente se identifica con el rol de la instancia
sudo mount -t efs -o tls,iam fs-XXXX:/ /mnt/efs

# Datos de ejemplo: 100 facturas, 50 albaranes, un fichero grande y uno temporal
sudo mkdir -p /mnt/efs/datos/facturas /mnt/efs/datos/albaranes
for i in $(seq 1 100); do echo "factura;$i;$(date +%F)" | sudo tee /mnt/efs/datos/facturas/factura-$i.csv >/dev/null; done
for i in $(seq 1 50);  do echo "albaran;$i;$(date +%F)" | sudo tee /mnt/efs/datos/albaranes/albaran-$i.csv >/dev/null; done
sudo dd if=/dev/urandom of=/mnt/efs/datos/historico.bin bs=1M count=50 status=none
echo "no copiar" | sudo tee /mnt/efs/datos/borrador.tmp >/dev/null

find /mnt/efs/datos -type f | wc -l     # 152 ficheros
```

Cuando finalice la edición, pulse `Ctrl + X`, después `Y` y, por último, `Intro` para guardar los cambios.

Dé permisos de ejecución al fichero y ejecútelo:

```sh
chmod u+x script.sh
./script.sh
```

Al finalizar la ejecución del script, compruebe que todo ha ido correctamente revisando los ficheros que se han creado en `/mnt/efs/datos`.

Defina en la sesión las variables que usarán los pasos siguientes, sustituyendo `<su-username>` y `<id-cuenta>`. Se definen fuera del script porque las variables que se exportan dentro de un script desaparecen al terminar este:

```bash
export AWS_DEFAULT_REGION=eu-south-2
export username=<su-username>
export BUCKET=<nombre-bucket>
```

Por último, compruebe que la política del EFS funciona: el mismo montaje **sin la opción `iam`** debe ser rechazado, porque el cliente se presenta como anónimo.

```bash
sudo mkdir -p /mnt/prueba
sudo mount -t efs -o tls fs-XXXX:/ /mnt/prueba   # Debe fallar: access denied by server
```

## 3. Parte A: sincronización con `aws s3 sync` (10 minutos)

### Paso 6. Primera sincronización

```bash
aws s3 sync /mnt/efs/datos s3://$BUCKET/cli/ --exclude "*.tmp"
aws s3 ls s3://$BUCKET/cli/ --recursive --summarize | tail -2
```

Deben aparecer **151 objetos**: todos los ficheros menos `borrador.tmp`.

### Paso 7. Sincronización incremental

```bash
# Simulación sin cambios: no debe proponer ninguna copia
aws s3 sync /mnt/efs/datos s3://$BUCKET/cli/ --exclude "*.tmp" --dryrun

# Se modifica una factura y se añade un albarán
echo "factura;1;corregida" | sudo tee /mnt/efs/datos/facturas/factura-1.csv >/dev/null
echo "albaran;51;$(date +%F)" | sudo tee /mnt/efs/datos/albaranes/albaran-51.csv >/dev/null

aws s3 sync /mnt/efs/datos s3://$BUCKET/cli/ --exclude "*.tmp"
```

La segunda ejecución solo debe copiar **2 ficheros**.

Puede ver el contenido sincronizado si abre el *bucket* en la consola de S3. Los ficheros se encuentran en la carpeta `cli/`.

## 4. Parte B: sincronización con AWS DataSync (20 minutos)

La tarea se crea con el asistente de DataSync, que en cuatro pantallas configura el origen, el destino, los ajustes y la revisión.

### Paso 8. Configurar la ubicación de origen (EFS)

1. **DataSync → Panel → Crear tarea**.
2. En **Configurar la ubicación de origen**, elija **Crear nueva ubicación**.
3. **Tipo de ubicación**: **Sistema de archivos de Amazon EFS**.
4. **Sistema de archivos**: `$username-abdan-efs`. **Punto de montaje**: `/datos`.
5. **Subred**: `PrivateSubnet`. **Grupos de seguridad**: `$username-abdan-datasync-sg`.
6. **Cifrado en tránsito**: **TLS 1.2**.
7. **Rol de IAM**: `ABDAN-DataSync-EFS-S3`. Deje vacío el punto de acceso de EFS.
8. Pulse **Siguiente**.

DataSync crea interfaces de red en `PrivateSubnet` con el grupo `$username-abdan-datasync-sg`. La subred debe estar en `vpc-abdan` y en la misma zona de disponibilidad que algún destino de montaje del EFS; `PrivateSubnet` cumple ambas condiciones. Como el grupo del EFS admite NFS desde ese grupo, DataSync puede llegar al EFS igual que la instancia.

La política del EFS exige además TLS y una de las dos identidades autorizadas. Por eso DataSync debe usar **TLS 1.2** y **asumir `ABDAN-DataSync-EFS-S3`** al montar el sistema de archivos: con **Ninguno** o sin rol, la ejecución fallaría. La consola solo permite indicar un rol de IAM si el cifrado en tránsito está activado.

### Paso 9. Configurar la ubicación de destino (S3)

1. En **Configurar la ubicación de destino**, elija **Crear nueva ubicación** → **Tipo de ubicación**: **Amazon S3**.
2. **Bucket**: `$username-abdan-copia-<id-cuenta>`. **Clase de almacenamiento**: Standard. **Carpeta**: `datasync`.
3. **Rol de IAM**: `ABDAN-DataSync-EFS-S3`. No use la opción de generar un rol automáticamente.
4. Pulse **Siguiente**.

### Paso 10. Configurar los ajustes

| Opción                             | Valor                                                      |
| ---------------------------------- | ---------------------------------------------------------- |
| Nombre de la tarea                 | `$username-abdan-efs-a-s3`                                 |
| Contenido a analizar               | Todo                                                       |
| Exclusiones                        | `*.tmp`                                                    |
| Modo de la tarea                   | Básico                                                     |
| Modo de transferencia              | Transferir solo los datos que han cambiado                 |
| Verificación                       | Verificar solo los datos transferidos                      |
| Archivos eliminados                | Desmarque **Conservar los archivos eliminados**            |
| Programación                       | Sin programar (se ejecutará manualmente)                   |
| Nivel de registro                  | Registrar todos los objetos y archivos transferidos        |
| Grupo de registros de CloudWatch   | `/aws/datasync/abdan` (no use **Generar automáticamente**) |
| Política de recursos de CloudWatch | No marque la casilla para crearla                          |

Pulse **Siguiente**, revise el resumen y pulse **Crear tarea**.

!!! info "¿Por qué un grupo de registros común?"
    Para escribir en CloudWatch Logs, DataSync necesita una **política de recursos** de CloudWatch Logs que se lo permita. Cada cuenta admite como máximo 10 políticas de este tipo por región, y ese límite no se puede ampliar. Si cada persona generase la suya, la clase lo agotaría. Por eso el profesorado ha creado un grupo común, `/aws/datasync/abdan`, con una única política. Cada tarea escribe en él su propio flujo de registros.

### Paso 11. Primera ejecución

1. Seleccione la tarea → **Iniciar** → **Iniciar con valores predeterminados**.
2. Abra la ejecución en la pestaña **Historial** y espere a que termine con estado **Listo**. Pasa por las fases *Lanzamiento → Preparación → Transferencia → Verificación*.
3. Anote los **archivos transferidos**, los **datos transferidos** y los **archivos verificados**. La cifra puede superar ligeramente los 152 ficheros (los 151 iniciales más el albarán añadido en el paso 7), porque DataSync también contabiliza las carpetas.

Compruebe el resultado desde la instancia:

```bash
# Unos 152 objetos (DataSync puede crear además objetos vacíos para las carpetas)
aws s3 ls s3://$BUCKET/datasync/ --recursive --summarize | tail -2
aws s3 ls s3://$BUCKET/datasync/ --recursive | grep -c "\.tmp"    # 0
```

### Paso 12. Segunda ejecución incremental

En la instancia, modifique dos facturas y añada una nueva:

```bash
echo "factura;2;corregida" | sudo tee /mnt/efs/datos/facturas/factura-2.csv >/dev/null
echo "factura;3;corregida" | sudo tee /mnt/efs/datos/facturas/factura-3.csv >/dev/null
echo "factura;101;$(date +%F)" | sudo tee /mnt/efs/datos/facturas/factura-101.csv >/dev/null
```

Vuelva a iniciar la tarea y compare la nueva ejecución con la primera: solo deben transferirse los **3 ficheros** cambiados (y, como mucho, la carpeta que los contiene), aunque en la fase de preparación DataSync haya revisado todos.

## 5. Limpieza (5 minutos)

Elimine solo sus recursos, en este orden. Los recursos comunes del paso 0 no se tocan.

1. **DataSync:** elimine la tarea y las dos ubicaciones.
2. **EFS:** elimine `$username-abdan-efs`.
3. **EC2:** termine `$username-abdan-ec2`.
4. **S3:** vacíe y elimine el bucket.
5. **Grupos de seguridad:** elimine primero `$username-abdan-efs-sg`, que hace referencia a los otros dos, y después `$username-abdan-ec2-sg` y `$username-abdan-datasync-sg`. Un grupo no puede eliminarse mientras lo use algún recurso o lo referencie otro grupo.

## 6. Entrega

Un documento PDF breve con:

1. Captura del intento de montaje sin `iam` rechazado (paso 5).
2. Capturas de la salida del paso 7 y de las dos ejecuciones de DataSync (pasos 11 y 12), donde se vean los ficheros transferidos y el resultado de la verificación.
3. La respuesta a estas preguntas:
   - ¿Qué diferencias has observado entre `aws s3 sync` y DataSync en cuanto a preparación, verificación e información de cada ejecución?
   - ¿Por qué la tarea de DataSync no ha necesitado un agente?
   - ¿Qué ocurriría si otra instancia de `vpc-abdan`, con el grupo `$username-abdan-ec2-sg` pero sin perfil de instancia, intentase montar el EFS? ¿Y la instancia de otra persona de la clase, que sí tiene el perfil `ABDAN-EC2-EFS-S3`? Indica qué capa de seguridad detiene cada intento.
   - Si la tarea se programase cada noche y cambiasen 20 GB diarios, ¿cuál sería el coste mensual aproximado de DataSync en modo básico? Usa el precio de los apuntes.

## Referencias

- AWS. *Creating your AWS DataSync transfer location for Amazon EFS*. <https://docs.aws.amazon.com/datasync/latest/userguide/create-efs-location.html>
- AWS. *Creating your AWS DataSync transfer location for Amazon S3*. <https://docs.aws.amazon.com/datasync/latest/userguide/create-s3-location.html>
- AWS. *Monitoring data transfers with Amazon CloudWatch Logs* (AWS DataSync User Guide). <https://docs.aws.amazon.com/datasync/latest/userguide/configure-logging.html>
- AWS. *CloudWatch Logs quotas*. <https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/cloudwatch_limits_cwl.html>
- AWS. *Using IAM to control access to file systems* (Amazon EFS User Guide). <https://docs.aws.amazon.com/efs/latest/ug/iam-access-control-nfs-efs.html>
- AWS. *Mounting with IAM authorization* (Amazon EFS User Guide). <https://docs.aws.amazon.com/efs/latest/ug/mounting-IAM-option.html>
- AWS. *AWS CLI Command Reference: s3 sync*. <https://docs.aws.amazon.com/cli/latest/reference/s3/sync.html>
