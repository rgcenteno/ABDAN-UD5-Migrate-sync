# Práctica corta: de Amazon EFS a Amazon S3 con `aws s3 sync` y AWS DataSync

- **Plataforma:** AWS Academy Learner Lab (`us-east-1`)
- **Duración estimada:** 50 minutos
- **Relación con los apuntes:** [Amazon S3 como destino de datos](02-amazon-s3-destino-datos.md) y [AWS DataSync](03-aws-datasync.md)

## 1. Planteamiento

La empresa guarda sus facturas y albaranes en un sistema de ficheros Amazon EFS y quiere tener una copia en Amazon S3. Se va a hacer de dos formas para compararlas:

1. Con la **AWS CLI** (`aws s3 sync`), desde una instancia EC2 que tiene montado el EFS.
2. Con **AWS DataSync**, sin instancia intermedia: el servicio lee el EFS y escribe en S3.

En ambos casos se comprobará que la segunda ejecución es **incremental** (solo copia lo que ha cambiado) y que los ficheros temporales `*.tmp` no se copian.

![Arquitectura de la práctica](img/ud5-practica-datasync.png)

*Las dos vías de la práctica: `aws s3 sync` desde la instancia (A) y DataSync directamente entre EFS y S3 (B).*

Todos los recursos se llaman `$username-abdan-<recurso>`, donde `$username` es la primera letra del nombre, la primera del primer apellido y el segundo apellido completo, en minúsculas y sin tildes (por ejemplo, `rgcenteno-abdan-efs`).

## 2. Preparación (15 minutos)

### Paso 1. Grupo de seguridad

En **EC2 → Grupos de seguridad → Crear grupo de seguridad**, en la VPC predeterminada, cree `$username-abdan-sg` con estas reglas de entrada:

| Tipo | Puerto | Origen                                                                                         | Para qué                                  |
| ---- | ------ | ---------------------------------------------------------------------------------------------- | ----------------------------------------- |
| SSH  | 22     | Mi IP. *Puede ponerse 0.0.0.0/24 si vamos a parar o eliminar la instacia cuando no la usemos.* | Conectarse a la instancia                 |
| NFS  | 2049   | El propio grupo `$username-abdan-sg`                                                           | Que la instancia y DataSync monten el EFS |

> Para añadir la regla NFS con el propio grupo como origen, cree primero el grupo con la regla SSH y después edite las reglas de entrada.

### Paso 2. Sistema de ficheros EFS

1. **EFS → Sistemas de archivos → Crear sistema de archivos → Personalizar** (*Customize*).
2. **Nombre**: `$username-abdan-efs`. Mantenga el tipo **Regional** y el cifrado activado.
3. En **Acceso a la red**, deje la VPC predeterminada y, en **cada** destino de montaje, sustituya el grupo de seguridad `default` por `$username-abdan-sg`.
4. Cree el sistema de archivos y espere a que los destinos de montaje estén **Disponibles**. Anote el identificador `fs-…`.

### Paso 3. Bucket S3

En **S3 → Crear bucket**, cree `$username-abdan-copia-<id-cuenta>` con los valores predeterminados (bloqueo de acceso público activado y cifrado SSE-S3).

### Paso 4. Instancia EC2

En **EC2 → Lanzar instancia**, cree `$username-abdan-ec2`:

| Parámetro                                         | Valor                                                             |
| ------------------------------------------------- | ----------------------------------------------------------------- |
| AMI                                               | Amazon Linux 2023                                                 |
| Tipo                                              | `t3.micro`                                                        |
| Par de claves                                     | `vockey`                                                          |
| Red                                               | VPC predeterminada, cualquier subred pública, IP pública activada |
| Grupo de seguridad                                | `$username-abdan-sg`                                              |
| Perfil de instancia de IAM (*Detalles avanzados*) | `LabInstanceProfile`                                              |

Cuando esté en ejecución, conéctese con **Conectar → EC2 Instance Connect**.

### Paso 5. Montar el EFS y crear los datos

En la instancia, sustituya `fs-XXXX` y `<id-cuenta>` y ejecute:

```bash
export username=<su-username>
export BUCKET=$username-abdan-copia-<id-cuenta>

sudo dnf install -y amazon-efs-utils
sudo mkdir -p /mnt/efs
sudo mount -t efs -o tls fs-XXXX:/ /mnt/efs

# Datos de ejemplo: 100 facturas, 50 albaranes, un fichero grande y uno temporal
sudo mkdir -p /mnt/efs/datos/facturas /mnt/efs/datos/albaranes
for i in $(seq 1 100); do echo "factura;$i;$(date +%F)" | sudo tee /mnt/efs/datos/facturas/factura-$i.csv >/dev/null; done
for i in $(seq 1 50);  do echo "albaran;$i;$(date +%F)" | sudo tee /mnt/efs/datos/albaranes/albaran-$i.csv >/dev/null; done
sudo dd if=/dev/urandom of=/mnt/efs/datos/historico.bin bs=1M count=50 status=none
echo "no copiar" | sudo tee /mnt/efs/datos/borrador.tmp >/dev/null

find /mnt/efs/datos -type f | wc -l     # 153 ficheros
```

## 3. Parte A: sincronización con `aws s3 sync` (10 minutos)

### Paso 6. Primera sincronización

```bash
aws s3 sync /mnt/efs/datos s3://$BUCKET/cli/ --exclude "*.tmp"
aws s3 ls s3://$BUCKET/cli/ --recursive --summarize | tail -2
```

Deben aparecer **152 objetos**: todos los ficheros menos `borrador.tmp`.

### Paso 7. Sincronización incremental

```bash
# Simulación sin cambios: no debe proponer ninguna copia
aws s3 sync /mnt/efs/datos s3://$BUCKET/cli/ --exclude "*.tmp" --dryrun

# Se modifica una factura y se añade un albarán
echo "factura;1;corregida" | sudo tee /mnt/efs/datos/facturas/factura-1.csv >/dev/null
echo "albaran;51;$(date +%F)" | sudo tee /mnt/efs/datos/albaranes/albaran-51.csv >/dev/null

aws s3 sync /mnt/efs/datos s3://$BUCKET/cli/ --exclude "*.tmp"
```

La segunda ejecución solo debe copiar **2 ficheros**. Guarde la salida de este comando como evidencia.

## 4. Parte B: sincronización con AWS DataSync (20 minutos)

### Paso 8. Ubicación de origen (EFS)

1. **DataSync → Transferencia de datos → Ubicaciones → Crear ubicación** (*Create location*).
2. **Tipo de ubicación**: **Sistema de archivos de Amazon EFS**.
3. **Sistema de archivos**: `$username-abdan-efs`. **Punto de montaje**: `/datos`.
4. **Subred**: la de la zona de disponibilidad donde está la instancia. **Grupos de seguridad**: `$username-abdan-sg`.
5. Pulse **Crear ubicación**.

DataSync crea interfaces de red en esa subred y, gracias a la regla NFS del grupo de seguridad, puede montar el EFS igual que la instancia.

### Paso 9. Ubicación de destino (S3)

1. **Crear ubicación** → **Tipo de ubicación**: **Amazon S3**.
2. **Bucket**: `$username-abdan-copia-<id-cuenta>`. **Clase de almacenamiento**: Standard. **Carpeta**: `datasync`.
3. **Rol de IAM**: `LabRole`. En el Learner Lab no se pueden crear roles, por lo que no use la opción de generarlo automáticamente. Si la consola rechaza `LabRole` por permisos, avise al profesorado.
4. Pulse **Crear ubicación**.

### Paso 10. Tarea

1. **Tareas → Crear tarea** (*Create task*). Origen: **Elegir una ubicación existente** → la ubicación EFS. Destino: la ubicación S3.
2. En **Configurar ajustes**:

| Opción                | Valor                                      |
| --------------------- | ------------------------------------------ |
| Nombre de la tarea    | `$username-abdan-efs-a-s3`                 |
| Modo de la tarea      | Básico                                     |
| Verificación          | Verificar solo los datos transferidos      |
| Modo de transferencia | Transferir solo los datos que han cambiado |
| Exclusiones           | `*.tmp`                                    |
| Programación          | Sin programar (se ejecutará manualmente)   |
| Registro de tareas    | Crear un grupo de registros de CloudWatch  |

3. Revise y pulse **Crear tarea**.

### Paso 11. Primera ejecución

1. Seleccione la tarea → **Iniciar** → **Iniciar con valores predeterminados**.
2. Abra la ejecución en la pestaña **Historial** y espere a que termine con estado **Correcto**. Pasa por las fases *Lanzamiento → Preparación → Transferencia → Verificación*.
3. Anote los **archivos transferidos**, los **datos transferidos** y los **archivos verificados**. La cifra puede superar ligeramente los 152 ficheros, porque DataSync también contabiliza las carpetas.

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
5. **Grupo de seguridad:** elimine `$username-abdan-sg` cuando ya no lo usen el EFS ni la instancia.

## 6. Entrega

Un documento PDF breve con:

1. Capturas de la salida del paso 7 y de las dos ejecuciones de DataSync (pasos 11 y 12), donde se vean los ficheros transferidos y el resultado de la verificación.
2. La respuesta a estas preguntas:
   - ¿Qué diferencias has observado entre `aws s3 sync` y DataSync en cuanto a preparación, verificación e información de cada ejecución?
   - ¿Por qué la tarea de DataSync no ha necesitado un agente?
   - Si la tarea se programase cada noche y cambiasen 20 GB diarios, ¿cuál sería el coste mensual aproximado de DataSync en modo básico? Usa el precio de los apuntes.

## Referencias

- AWS. *Creating your AWS DataSync transfer location for Amazon EFS*. <https://docs.aws.amazon.com/datasync/latest/userguide/create-efs-location.html>
- AWS. *Creating your AWS DataSync transfer location for Amazon S3*. <https://docs.aws.amazon.com/datasync/latest/userguide/create-s3-location.html>
- AWS. *AWS CLI Command Reference: s3 sync*. <https://docs.aws.amazon.com/cli/latest/reference/s3/sync.html>
