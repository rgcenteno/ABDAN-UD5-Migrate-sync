# UD5 · 2. Amazon S3 como destino de datos

## 1. Introducción

Amazon S3 es el destino más habitual de cualquier transferencia de datos a AWS. Su capacidad prácticamente ilimitada, su durabilidad (diseñada para el 99,999999999 %) y su integración con el resto de servicios lo convierten en la «zona de aterrizaje» natural de los datos migrados. Desde S3, los datos pueden archivarse, analizarse o cargarse en otros sistemas.

Este documento aborda cómo preparar un *bucket* para recibir datos y cómo transferirlos con la AWS CLI, incluyendo la sincronización unidireccional y bidireccional, la carga multiparte, la aceleración y la verificación de integridad.

### Objetivos

- Preparar un *bucket* S3 como destino seguro de una transferencia.
- Utilizar `aws s3 cp` y `aws s3 sync` para cargas puntuales y sincronizaciones unidireccionales.
- Configurar una sincronización bidireccional entre dos *buckets* con la replicación de S3.
- Comprender el funcionamiento de la carga multiparte y de S3 Transfer Acceleration.
- Verificar la integridad de los objetos transferidos.

---

## 2. Arquitectura de referencia

La figura muestra las dos vías por las que un servidor local puede cargar datos en S3: directamente contra el *endpoint* regional o a través de una ubicación de borde mediante Transfer Acceleration. En la parte inferior se representa el mecanismo de carga multiparte.

![Carga de datos en Amazon S3 desde un servidor local](img/ud5-02-s3-destino.png)

*Figura 2. Vías de carga hacia Amazon S3 y funcionamiento de la carga multiparte.*

---

## 3. Preparación del bucket de destino

Antes de transferir datos conviene configurar el *bucket* con criterios de seguridad y de coste:

| Configuración             | Recomendación                                                           | Motivo                                                                      |
| ------------------------- | ----------------------------------------------------------------------- | --------------------------------------------------------------------------- |
| Región                    | La más próxima a los usuarios y compatible con la normativa.            | Latencia, coste y residencia de los datos.                                  |
| Espacio de nombres        | Regional de la cuenta, cuando el servicio lo permita.                   | El nombre queda reservado para la cuenta y no hay que buscar uno libre.     |
| Bloqueo de acceso público | Activado (valor por defecto).                                           | Evita exposiciones accidentales.                                            |
| Cifrado por defecto       | SSE-S3 (activo por defecto) o SSE-KMS si se requiere control de claves. | Cifrado en reposo de todos los objetos.                                     |
| Control de versiones      | Activado si se va a sincronizar con borrado.                            | Permite recuperar objetos sobrescritos o eliminados por error.              |
| Regla de ciclo de vida    | Abortar cargas multiparte incompletas tras 7 días.                      | Las partes huérfanas ocupan espacio y se facturan.                          |
| Clase de almacenamiento   | Elegida según el uso posterior de los datos.                            | Los datos de archivo pueden cargarse directamente en clases más económicas. |

Por defecto, los nombres de los *buckets* de uso general son únicos en un **espacio de nombres global**, compartido por todas las cuentas de AWS. Desde marzo de 2026 también se pueden crear en el **espacio de nombres regional de la cuenta**: se elige un prefijo y S3 añade un sufijo con el identificador de la cuenta, la región y `-an` (por ejemplo, `$username-abdan-destino-111122223333-eu-south-2-an`). Solo la propia cuenta puede crear *buckets* con ese sufijo, y el *bucket* admite las mismas funciones y servicios que uno global. Hay que tener en cuenta que el sufijo cuenta para el límite de 63 caracteres y que forma parte del nombre en los ARN de las políticas. La práctica evaluable de la unidad lo utiliza.

=== "Consola AWS"

    1. **S3 → Buckets de uso general → Crear bucket** (*Create bucket*).
    2. **Tipo de bucket**: **Uso general**. **Nombre del bucket**: `$username-abdan-destino`, en la región `us-east-1`.
    3. Mantener **Bloquear todo el acceso público** activado y el **Cifrado predeterminado** con **SSE-S3**.
    4. En **Control de versiones de buckets** (*Bucket Versioning*), elegir **Habilitar**.
    5. Pulsar **Crear bucket**.
    6. Para la regla de ciclo de vida, abrir el *bucket* → pestaña **Administración** → **Crear regla de ciclo de vida**, aplicarla a todos los objetos y marcar **Eliminar marcadores de eliminación de objetos caducados o cargas multiparte incompletas**, con 7 días para las cargas incompletas.

=== "AWS CLI"

    ```bash
    # Crear el bucket y activar el control de versiones
    aws s3 mb s3://$username-abdan-destino --region us-east-1
    aws s3api put-bucket-versioning --bucket $username-abdan-destino \
        --versioning-configuration Status=Enabled

    # Abortar las cargas multiparte incompletas a los 7 días
    aws s3api put-bucket-lifecycle-configuration --bucket $username-abdan-destino \
        --lifecycle-configuration '{"Rules":[{"ID":"abortar-multiparte","Status":"Enabled","Filter":{},"AbortIncompleteMultipartUpload":{"DaysAfterInitiation":7}}]}'
    ```

---

## 4. Transferencia con la AWS CLI

### 4.1. Comandos de alto nivel

| Comando       | Función                                                                                          |
| ------------- | ------------------------------------------------------------------------------------------------ |
| `aws s3 cp`   | Copia ficheros u objetos. Con `--recursive`, copia directorios completos.                        |
| `aws s3 mv`   | Mueve ficheros u objetos (copia y borra el origen).                                              |
| `aws s3 sync` | Sincroniza un directorio con un prefijo de S3, o viceversa, copiando solo lo nuevo o modificado. |

### 4.2. Sincronización unidireccional con `aws s3 sync`

`aws s3 sync` compara el origen y el destino y copia únicamente los ficheros **nuevos** o cuyo **tamaño o fecha de modificación** difieren. Por tanto, es **incremental**: la segunda ejecución solo transfiere los cambios.

```bash
# Primera ejecución: copia completa
aws s3 sync /datos s3://$username-abdan-destino/datos/

# Simulación: muestra qué se haría sin ejecutar nada
aws s3 sync /datos s3://$username-abdan-destino/datos/ --dryrun

# Excluir ficheros temporales e incluir solo CSV
aws s3 sync /datos s3://$username-abdan-destino/datos/ \
    --exclude "*" --include "*.csv"

# Replicar también los borrados del origen
aws s3 sync /datos s3://$username-abdan-destino/datos/ --delete

# Cargar directamente en una clase de almacenamiento de acceso poco frecuente
aws s3 sync /datos s3://$username-abdan-destino/archivo/ --storage-class STANDARD_IA
```

Aspectos que conviene recordar:

- **Por defecto no se borra nada en el destino.** La opción `--delete` elimina en el destino los objetos que ya no existen en el origen. Debe usarse con precaución y, preferiblemente, con el control de versiones activado.
- **El orden de los filtros importa.** `--exclude` e `--include` se evalúan en el orden escrito, y el último que coincide prevalece.
- **`--dryrun` es obligatorio antes de cualquier sincronización con `--delete`** en un entorno real.

Para automatizar la sincronización, basta con programarla, por ejemplo con `cron`:

```bash
# Sincronización diaria a las 02:00, con registro de la ejecución
0 2 * * * aws s3 sync /datos s3://$username-abdan-destino/datos/ >> /var/log/s3sync.log 2>&1
```

Esta solución es válida para volúmenes moderados. Para millones de ficheros, verificación avanzada o informes de ejecución, es preferible AWS DataSync (documento 3).

!!! note "Comandos de transferencia"
    `aws s3 cp`, `aws s3 sync` y la configuración de la CLI se ejecutan en el equipo o servidor que contiene los datos. Son herramientas de línea de comandos sin un equivalente directo en la consola (la consola solo permite cargar ficheros manualmente desde el navegador), por lo que se muestran sin pestañas.

---

## 5. Sincronización bidireccional entre buckets

`aws s3 sync` y DataSync son **unidireccionales**: copian del origen al destino. Lanzar dos sincronizaciones en sentidos opuestos no es una sincronización bidireccional, porque ninguna de las dos sabe qué cambio es el más reciente y una puede deshacer el trabajo de la otra.

Cuando dos ubicaciones deben escribir sobre los mismos datos (por ejemplo, dos sedes en regiones distintas que comparten documentación), Amazon S3 ofrece la **replicación bidireccional**. Se configuran dos reglas de replicación, una en cada sentido, con la opción **sincronización de modificaciones de réplicas** (*replica modification sync*) activada en ambas.

![Replicación bidireccional entre dos buckets de Amazon S3](img/ud5-02-replicacion-bidireccional.png)

*Figura 2b. Cada bucket replica en el otro los objetos que recibe directamente. Las réplicas no se vuelven a replicar, lo que evita los bucles.*

| Elemento | Funcionamiento |
| --- | --- |
| **Objetos nuevos** | Un objeto escrito en `A` se replica en `B`, y uno escrito en `B` se replica en `A`. Una réplica no se vuelve a replicar, por lo que no se producen bucles. |
| **Modificaciones de réplicas** | Con la sincronización de modificaciones de réplicas, los cambios de metadatos de una réplica (etiquetas, ACL, configuración de Object Lock) vuelven al objeto original. |
| **Borrados** | Los marcadores de eliminación **no** se replican por defecto; hay que activar la **replicación de marcadores de eliminación** en cada regla. El borrado de una versión concreta nunca se replica, como protección frente a borrados malintencionados. |
| **Requisitos** | Control de versiones activado en ambos *buckets* y un rol IAM que S3 asume para replicar. |
| **Latencia** | Por defecto, la mayoría de los objetos se replican en segundos, sin garantía. **S3 Replication Time Control** (RTC) se compromete a replicar el 99,9 % de los objetos en 15 minutos y activa métricas de replicación en CloudWatch, con un coste adicional. |
| **Conflictos** | S3 no resuelve conflictos. Si las dos sedes escriben la misma clave casi a la vez, prevalece la última versión replicada. Conviene que cada sede escriba en su propio prefijo. |

=== "Consola AWS"

    1. Comprobar que los dos *buckets* (`$username-abdan-sede-a` y `$username-abdan-sede-b`) tienen el **control de versiones** habilitado.
    2. Abrir `$username-abdan-sede-a` → pestaña **Administración** (*Management*) → **Reglas de replicación** → **Crear regla de replicación**.
    3. **Nombre de la regla**: `a-hacia-b`. **Estado**: **Habilitado**. **Ámbito**: **Aplicar a todos los objetos del bucket**.
    4. **Destino**: **Elegir un bucket en esta cuenta** → `$username-abdan-sede-b`.
    5. **Rol de IAM**: **Crear un nuevo rol** (en el Learner Lab, elegir `LabRole`).
    6. En **Opciones adicionales de replicación**, marcar **Replicación de marcadores de eliminación** y **Sincronización de modificaciones de réplicas**. Si hay un requisito de latencia, marcar también **Replication Time Control (RTC)**.
    7. Guardar. Cuando la consola pregunta si se desean replicar los objetos existentes, responder **No** (para ello se usaría S3 Batch Replication).
    8. Repetir los pasos 2 a 7 en `$username-abdan-sede-b`, con la regla `b-hacia-a` y destino `$username-abdan-sede-a`.

=== "AWS CLI"

    ```bash
    # Fichero regla-a-hacia-b.json (la regla b-hacia-a es igual, cambiando el bucket de destino)
    cat > regla-a-hacia-b.json <<FIN
    {
      "Role": "arn:aws:iam::<cuenta>:role/<rol-replicacion>",
      "Rules": [{
        "ID": "a-hacia-b",
        "Status": "Enabled",
        "Priority": 1,
        "Filter": {},
        "DeleteMarkerReplication": { "Status": "Enabled" },
        "SourceSelectionCriteria": { "ReplicaModifications": { "Status": "Enabled" } },
        "Destination": { "Bucket": "arn:aws:s3:::$username-abdan-sede-b" }
      }]
    }
    FIN

    aws s3api put-bucket-replication --bucket $username-abdan-sede-a \
        --replication-configuration file://regla-a-hacia-b.json
    aws s3api put-bucket-replication --bucket $username-abdan-sede-b \
        --replication-configuration file://regla-b-hacia-a.json

    # Comprobar el estado de replicación de un objeto (PENDING, COMPLETED, FAILED o REPLICA)
    aws s3api head-object --bucket $username-abdan-sede-a --key informe.pdf \
        --query ReplicationStatus
    ```

    Para S3 RTC se añaden a `Destination` los bloques `"ReplicationTime": {"Status": "Enabled", "Time": {"Minutes": 15}}` y `"Metrics": {"Status": "Enabled", "EventThreshold": {"Minutes": 15}}`.

En bases de datos, el equivalente es la **replicación bidireccional de AWS DMS**, que se resume en el apartado «Para saber más» del documento 6.2.

---

## 6. Carga multiparte

La **carga multiparte** (*multipart upload*) divide un fichero grande en partes que se transfieren en paralelo y se ensamblan en S3 al final. Aporta tres ventajas: mayor rendimiento, reintento individual de las partes fallidas y posibilidad de pausar y reanudar.

| Parámetro                               | Valor                                            |
| --------------------------------------- | ------------------------------------------------ |
| Tamaño máximo en una sola operación PUT | 5 GB                                             |
| Tamaño de cada parte                    | De 5 MiB a 5 GiB (la última puede ser menor)     |
| Número máximo de partes                 | 10 000                                           |
| Tamaño máximo de un objeto              | 50 TB (ampliado desde 5 TB en diciembre de 2025) |

La AWS CLI aplica la carga multiparte **automáticamente** a partir de 8 MB. Su comportamiento puede ajustarse:

```bash
aws configure set default.s3.multipart_threshold 64MB
aws configure set default.s3.multipart_chunksize 16MB
aws configure set default.s3.max_concurrent_requests 20
```

Si una carga multiparte se interrumpe y no se completa ni se aborta, las partes ya subidas permanecen en el *bucket* y **se facturan**. Por eso se recomienda la regla de ciclo de vida indicada en el apartado 3.

---

## 7. S3 Transfer Acceleration

**S3 Transfer Acceleration** encamina las cargas a través de la ubicación de borde de AWS más cercana al cliente. Desde allí, los datos viajan por la red troncal de AWS hasta la región del *bucket*. Mejora el rendimiento cuando el cliente está lejos de la región o cuando la ruta por Internet es deficiente.

- Se activa por *bucket*. El nombre del *bucket* debe ser compatible con DNS y no puede contener puntos.
- Se usa un *endpoint* específico: `<bucket>.s3-accelerate.amazonaws.com`.
- Tiene un coste adicional por GB, que solo se cobra cuando la aceleración mejora realmente la transferencia.
- AWS ofrece una herramienta de comparación de velocidad para comprobar el beneficio antes de activarla.

=== "Consola AWS"

    1. Abrir el *bucket* → pestaña **Propiedades** (*Properties*).
    2. En **Aceleración de transferencias** (*Transfer acceleration*), pulsar **Editar**, elegir **Habilitar** y **Guardar cambios**.
    3. La sección muestra el *endpoint* acelerado que deben usar los clientes.

=== "AWS CLI"

    ```bash
    aws s3api put-bucket-accelerate-configuration \
        --bucket $username-abdan-destino --accelerate-configuration Status=Enabled
    # Indicar a la CLI que use el endpoint acelerado
    aws configure set default.s3.use_accelerate_endpoint true
    aws s3 cp fichero.zip s3://$username-abdan-destino/
    ```

---

## 8. Verificación de la integridad

Desde finales de 2024, Amazon S3 aplica **protecciones de integridad por defecto**: las versiones actuales de los SDK y de la AWS CLI calculan una suma de comprobación basada en CRC para cada carga y S3 la valida antes de almacenar el objeto. En la AWS CLI v2, el algoritmo por defecto es **CRC64NVME**, y la suma queda guardada en los metadatos del objeto.

=== "Consola AWS"

    1. Abrir el *bucket* y seleccionar el objeto (`datos/clientes.csv`).
    2. En la pestaña **Propiedades**, la sección **Sumas de comprobación adicionales** (*Additional checksums*) muestra el algoritmo y el valor almacenado.

=== "AWS CLI"

    ```bash
    # Consultar la suma de comprobación almacenada de un objeto
    aws s3api head-object --bucket $username-abdan-destino \
        --key datos/clientes.csv --checksum-mode ENABLED
    ```

Además de la verificación automática, una migración debe incluir una **comprobación final** independiente:

- Comparar el **número de ficheros** y el **tamaño total** en origen y destino (`aws s3 ls --recursive --summarize`).
- Repetir `aws s3 sync --dryrun`: si no propone ninguna copia, origen y destino coinciden.
- En datos críticos, comparar sumas de comprobación de una muestra de ficheros.

> **Nota.** La ETag de un objeto **no** equivale siempre a su hash MD5. En cargas multiparte o cifradas con SSE-KMS tiene otro formato, por lo que no debe usarse como verificación de integridad.

---

## 9. Ideas clave

- S3 es el destino habitual de las transferencias; el *bucket* debe prepararse antes con cifrado, bloqueo de acceso público y, si procede, control de versiones.
- `aws s3 sync` realiza sincronizaciones unidireccionales incrementales; `--delete` replica los borrados y debe usarse con precaución.
- La sincronización bidireccional entre *buckets* se consigue con dos reglas de replicación y la sincronización de modificaciones de réplicas; S3 RTC añade un compromiso de latencia.
- La carga multiparte es automática en la CLI para ficheros grandes; las cargas incompletas deben limpiarse con una regla de ciclo de vida.
- Transfer Acceleration mejora las transferencias desde ubicaciones lejanas a cambio de un coste adicional.
- S3 verifica la integridad por defecto mediante sumas CRC, pero la migración debe validarse también de forma independiente.

## 10. Preguntas de autoevaluación

1. Ejecutas `aws s3 sync` dos veces seguidas sin cambios en el origen. ¿Qué ocurre en la segunda ejecución? ¿Y si has borrado un fichero en el origen entre ambas?

    ??? success "Solución"

        En la segunda ejecución no se copia nada, porque ningún fichero es nuevo ni ha cambiado de tamaño o fecha. Si se ha borrado un fichero en el origen, el objeto **se mantiene** en el destino, salvo que se use `--delete`, que lo elimina (con el control de versiones activado, se crea un marcador de eliminación).

2. ¿Por qué se recomienda activar el control de versiones en un *bucket* que recibe sincronizaciones con `--delete`?

    ??? success "Solución"

        Porque `--delete` elimina en el destino lo que falta en el origen: un error en la ruta o en los filtros puede borrar datos válidos. Con el control de versiones, los objetos borrados o sobrescritos se conservan como versiones anteriores y pueden recuperarse.

3. Un fichero de 12 GB no puede subirse con una sola operación PUT. ¿Qué mecanismo lo resuelve y cuántas partes de 16 MB generaría aproximadamente?

    ??? success "Solución"

        La **carga multiparte**, que la AWS CLI aplica automáticamente. Con partes de 16 MiB, 12 GiB generan 12 × 1024 / 16 = **768 partes**, muy por debajo del máximo de 10 000.

4. Dos sedes deben compartir una carpeta de documentación y cada una necesita ver los cambios de la otra en menos de 15 minutos. ¿Qué configurarías en S3 y qué recomendación darías para evitar conflictos?

    ??? success "Solución"

        Dos reglas de replicación, una en cada sentido, con el control de versiones activado en ambos *buckets*, la **sincronización de modificaciones de réplicas**, la replicación de marcadores de eliminación y **S3 Replication Time Control** para garantizar el 99,9 % de los objetos en 15 minutos. Como S3 no resuelve conflictos, cada sede debería escribir en su propio prefijo.

---

## Referencias

- AWS. *Namespaces for general purpose buckets*. <https://docs.aws.amazon.com/AmazonS3/latest/userguide/gpbucketnamespaces.html>
- AWS. *AWS CLI Command Reference: s3 sync*. <https://docs.aws.amazon.com/cli/latest/reference/s3/sync.html>
- AWS. *Uploading and copying objects using multipart upload*. <https://docs.aws.amazon.com/AmazonS3/latest/userguide/mpuoverview.html>
- AWS. *Configuring fast, secure file transfers using Amazon S3 Transfer Acceleration*. <https://docs.aws.amazon.com/AmazonS3/latest/userguide/transfer-acceleration.html>
- AWS. *Replicating metadata changes with replica modification sync* (replicación bidireccional). <https://docs.aws.amazon.com/AmazonS3/latest/userguide/replication-for-metadata-changes.html>
- AWS. *What does Amazon S3 replicate?* <https://docs.aws.amazon.com/AmazonS3/latest/userguide/replication-what-is-isnot-replicated.html>
- AWS. *Meeting compliance requirements with S3 Replication Time Control*. <https://docs.aws.amazon.com/AmazonS3/latest/userguide/replication-time-control.html>
- AWS. *Checking object integrity in Amazon S3*. <https://docs.aws.amazon.com/AmazonS3/latest/userguide/checking-object-integrity.html>
- AWS. *Data Integrity Protections for Amazon S3* (AWS SDKs and Tools Reference Guide). <https://docs.aws.amazon.com/sdkref/latest/guide/feature-dataintegrity.html>
- AWS. *Amazon S3 increases the maximum object size to 50 TB* (diciembre de 2025). <https://aws.amazon.com/about-aws/whats-new/2025/12/amazon-s3-maximum-object-size-50-tb/>
