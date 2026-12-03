# Práctica corta: de Amazon EFS a Amazon S3 con `aws s3 sync` y AWS DataSync

- **Plataforma:** AWS Academy Learner Lab (`us-east-1`)
- **Duración estimada:** 60 minutos
- **Red:** VPC `vpc-abdan`, desplegada con la plantilla `vpc-abdan.yaml` que proporciona el profesorado
- **Relación con los apuntes:** [Amazon S3 como destino de datos](02-amazon-s3-destino-datos.md) y [AWS DataSync](03-aws-datasync.md)

## 1. Planteamiento

La empresa guarda sus facturas y albaranes en un sistema de ficheros Amazon EFS y quiere tener una copia en Amazon S3. Se va a hacer de dos formas para compararlas:

1. Con la **AWS CLI** (`aws s3 sync`), desde una instancia EC2 que tiene montado el EFS.
2. Con **AWS DataSync**, sin instancia intermedia: el servicio lee el EFS y escribe en S3.

En ambos casos se comprobará que la segunda ejecución es **incremental** (solo copia lo que ha cambiado) y que los ficheros temporales `*.tmp` no se copian.

![Arquitectura de la práctica](img/ud5-practica-datasync.png)

*Las dos vías de la práctica: `aws s3 sync` desde la instancia (A) y DataSync directamente entre EFS y S3 (B).*

Todos los recursos que cree se llaman `$username-abdan-<recurso>`, donde `$username` es la primera letra del nombre, la primera del primer apellido y el segundo apellido completo, en minúsculas y sin tildes (por ejemplo, `rgcenteno-abdan-efs`). La excepción es la red que crea la plantilla `vpc-abdan.yaml`, común a todo el grupo, cuyos recursos tienen nombres fijos.

## 2. Preparación (25 minutos)

### Paso 0. Red de la práctica

Despliegue la plantilla `vpc-abdan.yaml` en **CloudFormation → Pilas → Crear pila → Con recursos nuevos**, cargando el fichero, con el nombre de pila `vpc-abdan`. En **Parámetros**, cambie `CrearNatGateway` a **`false`** y deje el resto con su valor predeterminado.

La plantilla es la misma para todo el grupo, y sus recursos tienen nombres fijos: la pila y la VPC se llaman `vpc-abdan`, y las subredes, las tablas de rutas y el resto de la red, como se indica a continuación. Por eso no llevan el prefijo `$username-abdan`.

!!! info "¿Por qué sin NAT Gateway?"
    Un NAT Gateway permite que los recursos de las subredes privadas abran conexiones hacia Internet. En esta práctica no hace falta: la instancia está en la subred pública, los destinos de montaje del EFS solo reciben conexiones y DataSync escribe en S3 desde el propio servicio. Además, un NAT Gateway se factura por hora mientras existe, aunque termine la sesión del Learner Lab. Si otra práctica lo necesita, basta con **actualizar la pila** con `CrearNatGateway = true`.

Cuando la pila esté en **CREATE_COMPLETE**, la VPC `vpc-abdan` (`10.0.0.0/16`) tendrá estas subredes, además del Internet Gateway `vpc-abdan-igw`, las tablas de rutas `vpc-abdan-public-rt` y `vpc-abdan-private-rt`, el endpoint de S3 y el grupo de subredes de RDS `abdan-grupo-subredes-rds`:

| Subred           | CIDR          | Zona de disponibilidad                  | Tipo    | Uso en la práctica                                  |
| ---------------- | ------------- | --------------------------------------- | ------- | --------------------------------------------------- |
| `PublicSubnet`   | `10.0.1.0/24` | Primera zona (normalmente `us-east-1a`) | Pública | Instancia EC2                                       |
| `PrivateSubnet`  | `10.0.2.0/24` | Primera zona                            | Privada | Destino de montaje del EFS e interfaces de DataSync |
| `PrivateSubnet2` | `10.0.3.0/24` | Segunda zona                            | Privada | Destino de montaje del EFS                          |
| `PrivateSubnet3` | `10.0.4.0/24` | Tercera zona                            | Privada | Destino de montaje del EFS                          |

Compruebe en **VPC → Subredes** la zona de disponibilidad real de cada subred: la necesitará en los pasos 2 y 8.

### Paso 1. Grupos de seguridad

Cada elemento tendrá su propio grupo de seguridad, con solo el tráfico que necesita. Así, el EFS no queda abierto a cualquier recurso de `vpc-abdan`, y cada regla indica con claridad quién puede montar el sistema de ficheros.

En **EC2 → Grupos de seguridad → Crear grupo de seguridad**, en la VPC `vpc-abdan`, cree estos tres grupos **en este orden**, porque el último hace referencia a los dos primeros:

| Grupo                         | Se asigna a                       | Reglas de entrada                                                                                             |
| ----------------------------- | --------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `$username-abdan-ec2-sg`      | La instancia EC2                  | SSH (22) desde Mi IP. *Puede ponerse 0.0.0.0/0 si vamos a parar o eliminar la instancia cuando no la usemos.* |
| `$username-abdan-datasync-sg` | Las interfaces de red de DataSync | Ninguna: DataSync solo inicia conexiones hacia el EFS                                                         |
| `$username-abdan-efs-sg`      | Los destinos de montaje del EFS   | NFS (2049) desde `$username-abdan-ec2-sg` y NFS (2049) desde `$username-abdan-datasync-sg`                    |

Las reglas de salida se dejan con el valor predeterminado (todo el tráfico permitido). Las reglas de entrada del EFS no usan direcciones IP sino **grupos de seguridad** como origen: cualquier recurso que lleve uno de esos grupos podrá montar el EFS, y ninguno más.

### Paso 2. Sistema de ficheros EFS

1. **EFS → Sistemas de archivos → Crear sistema de archivos → Personalizar** (*Customize*).

2. **Nombre**: `$username-abdan-efs`. Mantenga el tipo **Regional** y el cifrado activado.

3. En **Acceso a la red**, elija la VPC `vpc-abdan`. La consola propone un destino de montaje por zona de disponibilidad. Configure los tres así, quitando el grupo `default`:

   | Zona de disponibilidad | ID de subred                                                   | Grupo de seguridad       |
   | ---------------------- | -------------------------------------------------------------- | ------------------------ |
   | La de `PrivateSubnet`  | `PrivateSubnet` (no `PublicSubnet`, que está en la misma zona) | `$username-abdan-efs-sg` |
   | La de `PrivateSubnet2` | `PrivateSubnet2`                                               | `$username-abdan-efs-sg` |
   | La de `PrivateSubnet3` | `PrivateSubnet3`                                               | `$username-abdan-efs-sg` |

    Los destinos de montaje van en las subredes privadas: el sistema de ficheros no necesita ser accesible desde Internet, solo desde dentro de la VPC.

4. Cree el sistema de archivos y espere a que los destinos de montaje estén **Disponibles**. Anote el identificador `fs-…`.

5. Aplique una **política del sistema de archivos**. Abra `$username-abdan-efs` → pestaña **Política del sistema de archivos** (*File system policy*) → **Editar**, pegue la siguiente política en el editor, sustituyendo `<id-cuenta>` (aparece en la esquina superior derecha de la consola) y `fs-XXXX`, y pulse **Guardar**:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Sid": "SoloLabRoleDesdeDestinoDeMontaje",
         "Effect": "Allow",
         "Principal": { "AWS": "arn:aws:iam::<id-cuenta>:role/LabRole" },
         "Action": [
           "elasticfilesystem:ClientMount",
           "elasticfilesystem:ClientWrite",
           "elasticfilesystem:ClientRootAccess"
         ],
         "Resource": "arn:aws:elasticfilesystem:us-east-1:<id-cuenta>:file-system/fs-XXXX",
         "Condition": { "Bool": { "elasticfilesystem:AccessedViaMountTarget": "true" } }
       },
       {
         "Sid": "DenegarSinTLS",
         "Effect": "Deny",
         "Principal": { "AWS": "*" },
         "Action": "*",
         "Resource": "arn:aws:elasticfilesystem:us-east-1:<id-cuenta>:file-system/fs-XXXX",
         "Condition": { "Bool": { "aws:SecureTransport": "false" } }
       }
     ]
   }
   ```

   | Declaración                        | Efecto                                                                                                                                                                                                                                                                          |
   | ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
   | `SoloLabRoleDesdeDestinoDeMontaje` | Solo los clientes que se identifican con el rol `LabRole` y llegan a través de un destino de montaje pueden montar el EFS (`ClientMount`), escribir en él (`ClientWrite`) y actuar como `root` (`ClientRootAccess`). Cualquier otro cliente, incluido uno anónimo, queda fuera. |
   | `DenegarSinTLS`                    | Deniega cualquier acceso que no vaya cifrado con TLS. Una denegación explícita prevalece siempre sobre un permiso.                                                                                                                                                              |

    El grupo de seguridad decide **qué equipos** pueden llegar al puerto 2049; la política decide **qué identidad** puede montar el EFS y **cómo** (cifrado). Las dos capas se suman.

    !!! note "¿Por qué `ClientRootAccess`?"
    Sin esta acción, EFS trata al usuario `root` del cliente como un usuario anónimo sin privilegios (*root squashing*). Los datos del paso 5 se crean con `sudo` en la raíz del EFS, que pertenece a `root`, y DataSync también monta el sistema de archivos como `root`. Sin `ClientRootAccess`, ambas operaciones fallarían por falta de permisos.

### Paso 3. Bucket S3

En **S3 → Crear bucket**, cree `$username-abdan-copia-<id-cuenta>` con los valores predeterminados (bloqueo de acceso público activado y cifrado SSE-S3).

### Paso 4. Instancia EC2

En **EC2 → Lanzar instancia**, cree `$username-abdan-ec2`:

| Parámetro                                         | Valor                                                                                        |
| ------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| AMI                                               | Amazon Linux 2023                                                                            |
| Tipo                                              | `t3.micro`                                                                                   |
| Par de claves                                     | `vockey`                                                                                     |
| Red                                               | VPC `vpc-abdan`, subred `PublicSubnet`, **Asignar automáticamente la IP pública**: Habilitar |
| Grupo de seguridad                                | `$username-abdan-ec2-sg`                                                                     |
| Perfil de instancia de IAM (*Detalles avanzados*) | `LabInstanceProfile`                                                                         |

El perfil `LabInstanceProfile` hace que la instancia actúe con el rol `LabRole`, que es el único que la política del EFS permite.

Cuando esté en ejecución, conéctese con **Conectar → EC2 Instance Connect**. La instancia está en la subred pública para poder conectarse a ella; desde allí monta el EFS a través del destino de montaje de su zona, en `PrivateSubnet`.

### Paso 5. Montar el EFS y crear los datos

Con el comando `nano`, cree un fichero en la instancia EC2 llamado `script.sh` con el siguiente contenido:

```sh
nano script.sh
```

Pegue el siguiente contenido en el fichero, sustituyendo `fs-XXXX`:

```bash
sudo dnf install -y amazon-efs-utils
sudo mkdir -p /mnt/efs
# tls: cifrado en tránsito; iam: el cliente se identifica con el rol de la instancia (LabRole)
sudo mount -t efs -o tls,iam fs-XXXX:/ /mnt/efs

# Datos de ejemplo: 100 facturas, 50 albaranes, un fichero grande y uno temporal
sudo mkdir -p /mnt/efs/datos/facturas /mnt/efs/datos/albaranes
for i in $(seq 1 100); do echo "factura;$i;$(date +%F)" | sudo tee /mnt/efs/datos/facturas/factura-$i.csv >/dev/null; done
for i in $(seq 1 50);  do echo "albaran;$i;$(date +%F)" | sudo tee /mnt/efs/datos/albaranes/albaran-$i.csv >/dev/null; done
sudo dd if=/dev/urandom of=/mnt/efs/datos/historico.bin bs=1M count=50 status=none
echo "no copiar" | sudo tee /mnt/efs/datos/borrador.tmp >/dev/null

find /mnt/efs/datos -type f | wc -l     # 152 ficheros
```

Cuando finalice la edición, pulse `Cntrl + X` y posteriormente `Y` para guardar los cambios. 

Dale permisos de ejecución al fichero y ejecutalo:

```sh
chmod u+x script.sh
./script.sh
```

Al finalizar la ejecución del script comprueba que todo ha ido correctamente revisando los ficheros que se han creado en `/mnt/efs/datos`

Defina en la sesión las variables que usarán los pasos siguientes, sustituyendo `<su-username>` y `<id-cuenta>`. Se definen fuera del script porque las variables que se exportan dentro de un script desaparecen al terminar este:

```bash
export username=<su-username>
export BUCKET=$username-abdan-copia-<id-cuenta>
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

Puedes ver el contenido sincronizado con el Bucket S3 si accedes por consola al bucket y exploras el contenido del mismo. Los ficheros sincronizados se encuentran en la subcarpeta `cli/`.

## 4. Parte B: sincronización con AWS DataSync (20 minutos)

### Paso 8. Configurar ubicación de origen (EFS)

1. **DataSync > Panel > Crear tarea**
2. Configurar la ubicación de origen > **Crear nueva ubicación**
3. **Tipo de ubicación**: **Sistema de archivos de Amazon EFS**.
4. **Sistema de archivos**: `$username-abdan-efs`. **Punto de montaje**: `/datos`.
5. **Subred**: `PrivateSubnet`. **Grupos de seguridad**: `$username-abdan-datasync-sg`.
6. **Cifrado en tránsito**: **TLS 1.2**.
7. **Rol de IAM**: `LabRole`. Deje vacío el punto de acceso de EFS.
8. Pulse **Siguiente**.

DataSync crea interfaces de red en `PrivateSubnet` con el grupo `$username-abdan-datasync-sg`. La subred debe estar en `vpc-abdan` y en la misma zona de disponibilidad que algún destino de montaje del EFS; `PrivateSubnet` cumple ambas condiciones. Como el grupo del EFS admite NFS desde ese grupo, DataSync puede llegar al EFS igual que la instancia.

La política del EFS exige además TLS y la identidad `LabRole`. Por eso DataSync debe usar **TLS 1.2** y **asumir `LabRole`** al montar el sistema de archivos: con **Ninguno** o sin rol, la ejecución fallaría. La consola solo permite indicar un rol de IAM si el cifrado en tránsito está activado.

### Paso 9. Configurar ubicación de destino (S3)

1. **Crear ubicación** → **Tipo de ubicación**: **Amazon S3**.
2. **Bucket**: `$username-abdan-copia-<id-cuenta>`. **Clase de almacenamiento**: Standard. **Carpeta**: `datasync`.
3. **Rol de IAM**: `LabRole`. En el Learner Lab no se pueden crear roles, por lo que no use la opción de generarlo automáticamente. Si la consola rechaza `LabRole` por permisos, avise al profesorado.
4. Pulse **Siguiente**.

### Paso 10. Configurar los ajustes

1. **Tareas → Crear tarea** (*Create task*). Origen: **Elegir una ubicación existente** → la ubicación EFS. Destino: la ubicación S3.
2. En **Configurar ajustes**:

| Opción                          | Valor                                      |
| ------------------------------- | ------------------------------------------ |
| Nombre de la tarea              | `$username-abdan-efs-a-s3`                 |
| Contenido a analizar            | Todo                                       |
| Exclusiones                     | `*.tmp`                                    |
| Modo de la tarea                | Básico                                     |
| Modo de transferencia           | Transferir solo los datos que han cambiado |
| Verificación                    | Verificar solo los datos transferidos      |
| Límite de ancho de banda        | Desmarca Conservar los archivos eliminados |
| Programación                    | Sin programar (se ejecutará manualmente)   |
| Nivel de registro               | Registrar todos los objetos y archivos t.  |
| Grupo de registros de CW        | Pulsar "Generar automáticamente"           |
| Crear política de recurso de CW | Marcar check                               |

3. Revise y pulse **Siguiente**.

### Paso 11. Primera ejecución

1. Seleccione la tarea → **Iniciar** → **Iniciar con valores predeterminados**.
2. Abra la ejecución en la pestaña **Historial** y espere a que termine con estado **Correcto**. Pasa por las fases *Lanzamiento → Preparación → Transferencia → Verificación*.
3. Anote los **archivos transferidos**, los **datos transferidos** y los **archivos verificados**. La cifra puede superar ligeramente los 152 ficheros (los 151 iniciales más el albarán añadido en el paso 7), porque DataSync también contabiliza las carpetas.

Compruebe el resultado desde la instancia:

```bash
# Unos 152 objetos (DataSync puede crear además objetos vacíos para las carpetas)
aws s3 ls s3://$BUCKET/datasync/ --recursive --summarize | tail -2
aws s3 ls s3://$BUCKET/datasync/ --recursive | grep -c "\.tmp"    # 0
```

### Paso 12. Segunda ejecución incremental

1. En la instancia, modifique dos facturas y añada una nueva:

```bash
echo "factura;2;corregida" | sudo tee /mnt/efs/datos/facturas/factura-2.csv >/dev/null
echo "factura;3;corregida" | sudo tee /mnt/efs/datos/facturas/factura-3.csv >/dev/null
echo "factura;101;$(date +%F)" | sudo tee /mnt/efs/datos/facturas/factura-101.csv >/dev/null
```

2. Vuelva a iniciar la tarea y compare la nueva ejecución con la primera: solo deben transferirse los **3 ficheros** cambiados (y, como mucho, la carpeta que los contiene), aunque en la fase de preparación DataSync haya revisado todos.

## 5. Limpieza (5 minutos)

1. **DataSync:** elimine la tarea y las dos ubicaciones.
2. **EFS:** elimine `$username-abdan-efs`.
3. **EC2:** termine `$username-abdan-ec2`.
4. **S3:** vacíe y elimine el bucket.
5. **Grupos de seguridad:** elimine primero `$username-abdan-efs-sg`, que hace referencia a los otros dos, y después `$username-abdan-ec2-sg` y `$username-abdan-datasync-sg`. Un grupo no puede eliminarse mientras lo use algún recurso o lo referencie otro grupo.
6. **Red:** elimine la pila `vpc-abdan` en CloudFormation. Debe ser lo último: la pila no puede borrar la VPC mientras contenga grupos de seguridad u otros recursos creados fuera de ella.

## 6. Entrega

Un documento PDF breve con:

1. Captura del intento de montaje sin `iam` rechazado (paso 5).
2. Capturas de la salida del paso 7 y de las dos ejecuciones de DataSync (pasos 11 y 12), donde se vean los ficheros transferidos y el resultado de la verificación.
3. La respuesta a estas preguntas:
   - ¿Qué diferencias has observado entre `aws s3 sync` y DataSync en cuanto a preparación, verificación e información de cada ejecución?
   - ¿Por qué la tarea de DataSync no ha necesitado un agente?
   - ¿Qué ocurriría si otra instancia de `vpc-abdan`, con el grupo `$username-abdan-ec2-sg` pero sin perfil de instancia, intentase montar el EFS? ¿Qué capa de seguridad la detiene?
   - Si la tarea se programase cada noche y cambiasen 20 GB diarios, ¿cuál sería el coste mensual aproximado de DataSync en modo básico? Usa el precio de los apuntes.

## Referencias

- AWS. *Creating your AWS DataSync transfer location for Amazon EFS*. <https://docs.aws.amazon.com/datasync/latest/userguide/create-efs-location.html>
- AWS. *Creating your AWS DataSync transfer location for Amazon S3*. <https://docs.aws.amazon.com/datasync/latest/userguide/create-s3-location.html>
- AWS. *Using IAM to control access to file systems* (Amazon EFS User Guide). <https://docs.aws.amazon.com/efs/latest/ug/iam-access-control-nfs-efs.html>
- AWS. *Mounting with IAM authorization* (Amazon EFS User Guide). <https://docs.aws.amazon.com/efs/latest/ug/mounting-IAM-option.html>
- AWS. *AWS CLI Command Reference: s3 sync*. <https://docs.aws.amazon.com/cli/latest/reference/s3/sync.html>
