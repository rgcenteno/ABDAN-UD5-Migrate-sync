# UD5 · 7. Seguridad, monitorización y auditoría de las transferencias

## 1. Introducción

Una transferencia de datos es uno de los momentos de mayor exposición de la información: los datos salen de su entorno habitual, atraviesan redes y llegan a sistemas nuevos. Por eso, la seguridad y la supervisión no son un añadido final, sino parte del diseño desde el principio.

Este documento reúne, de forma transversal a todos los servicios de la unidad, los mecanismos que garantizan que la información **solo viaja entre los orígenes y destinos autorizados**, que lo hace **cifrada** y que cada operación queda **registrada y supervisada**.

### Objetivos

- Aplicar cifrado en tránsito y en reposo a una transferencia.
- Definir permisos con el principio de mínimo privilegio.
- Establecer conectividad privada con AWS mediante VPN, Direct Connect y *endpoints* de VPC.
- Supervisar las transferencias con CloudWatch y EventBridge, y auditarlas con CloudTrail.

---

## 2. Arquitectura de referencia

![Seguridad, monitorización y auditoría en una transferencia con DataSync](img/ud5-07-seguridad-monitorizacion.png)

*Figura 6. Transferencia privada con AWS DataSync: el agente se conecta mediante VPN o Direct Connect a un endpoint de interfaz de la VPC; los datos se cifran con una clave de KMS y la actividad se registra en CloudWatch, CloudTrail y EventBridge.*

La arquitectura aplica **defensa en profundidad**, con controles en cuatro capas:

| Capa        | Control                                           | Elemento de la figura                          |
| ----------- | ------------------------------------------------- | ---------------------------------------------- |
| Red         | Conectividad privada y sin exposición a Internet. | VPN o Direct Connect y *endpoint* de interfaz. |
| Identidad   | Permisos mínimos para cada servicio.              | Rol IAM.                                       |
| Datos       | Cifrado en tránsito y en reposo.                  | TLS y SSE-KMS.                                 |
| Supervisión | Métricas, eventos y registro de la actividad.     | CloudWatch, EventBridge y CloudTrail.          |

---

## 3. Cifrado

### 3.1. En tránsito

| Servicio             | Mecanismo                                                                  |
| -------------------- | -------------------------------------------------------------------------- |
| AWS CLI y Amazon S3  | HTTPS (TLS).                                                               |
| AWS DataSync         | TLS entre el agente y el servicio; TLS 1.2 con Amazon EFS si se activa.    |
| Amazon EFS           | TLS con el asistente de montaje (`mount -t efs -o tls`).                   |
| AWS Transfer Family  | SSH (SFTP), TLS (FTPS) o firma y cifrado de mensajes (AS2). FTP no cifra.  |
| Conexión entre redes | IPsec en la VPN; Direct Connect puede reforzarse con VPN o cifrado MACsec. |

Para **impedir cualquier acceso sin cifrar** a un *bucket*, se añade una política que deniega las peticiones que no usan TLS:

La política es la misma con cualquier herramienta:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Sid": "DenegarSinTLS",
    "Effect": "Deny",
    "Principal": "*",
    "Action": "s3:*",
    "Resource": [
      "arn:aws:s3:::$username-abdan-destino",
      "arn:aws:s3:::$username-abdan-destino/*"
    ],
    "Condition": { "Bool": { "aws:SecureTransport": "false" } }
  }]
}
```

=== "Consola AWS"

    1. Abrir el *bucket* → pestaña **Permisos** (*Permissions*).
    2. En **Política de bucket**, pulsar **Editar**, pegar la política y **Guardar cambios**.

=== "AWS CLI"

    ```bash
    # La política anterior guardada en politica-tls.json
    aws s3api put-bucket-policy --bucket $username-abdan-destino \
        --policy file://politica-tls.json
    ```

#### Política del sistema de archivos de Amazon EFS

En Amazon EFS, el equivalente a la política de *bucket* es la **política del sistema de archivos**. Mientras no se define ninguna, se aplica una política predeterminada que permite el acceso a **cualquier cliente anónimo** que llegue a un destino de montaje. Con una política propia se puede exigir TLS y limitar qué identidades IAM pueden montar el sistema de archivos. Es la que se usa en la [práctica corta](practica-datasync-efs-s3.md):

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
      "Resource": "arn:aws:elasticfilesystem:eu-south-2:<id-cuenta>:file-system/<fs-id>",
      "Condition": { "Bool": { "elasticfilesystem:AccessedViaMountTarget": "true" } }
    },
    {
      "Sid": "DenegarSinTLS",
      "Effect": "Deny",
      "Principal": { "AWS": "*" },
      "Action": "*",
      "Resource": "arn:aws:elasticfilesystem:eu-south-2:<id-cuenta>:file-system/<fs-id>",
      "Condition": { "Bool": { "aws:SecureTransport": "false" } }
    }
  ]
}
```

- **`Principal`** enumera las identidades autorizadas: el rol de la instancia EC2 y el que asume DataSync.
- **`ClientMount`, `ClientWrite` y `ClientRootAccess`** permiten montar, escribir y actuar como `root`. Sin `ClientRootAccess`, EFS trata al `root` del cliente como un usuario anónimo sin privilegios (*root squashing*).
- **`elasticfilesystem:AccessedViaMountTarget`** limita el acceso a los clientes que llegan a través de un destino de montaje.
- **`aws:SecureTransport`** con valor `false` en una denegación rechaza cualquier conexión sin TLS.

Para que el cliente presente una identidad IAM, debe montar con el asistente de EFS (`amazon-efs-utils`) y las opciones `tls,iam`. En una instancia EC2 se usan las credenciales de su perfil de instancia:

```bash
sudo mount -t efs -o tls,iam <fs-id>:/ /mnt/efs
```

DataSync cumple la misma política si su ubicación EFS usa **TLS 1.2** y asume el rol autorizado (documento 3).

=== "Consola AWS"

    1. Abrir el sistema de archivos → pestaña **Política del sistema de archivos** (*File system policy*) → **Editar**.
    2. Pegar la política en el editor y pulsar **Guardar**.

=== "AWS CLI"

    ```bash
    # La política anterior guardada en politica-efs.json
    aws efs put-file-system-policy --file-system-id <fs-id> \
        --policy file://politica-efs.json
    ```

El grupo de seguridad del destino de montaje y la política del sistema de archivos se complementan: el primero decide qué equipos pueden llegar al puerto NFS (2049); la segunda, qué identidad puede montar y si debe hacerlo cifrando.

### 3.2. En reposo

- **Amazon S3** cifra todos los objetos nuevos por defecto con **SSE-S3** (claves gestionadas por S3).
- Cuando se requiere control sobre las claves, rotación propia o auditoría de su uso, se utiliza **SSE-KMS** con una **clave administrada por el cliente** en AWS KMS. Activar las **claves de bucket** (*S3 Bucket Keys*) reduce el número de llamadas a KMS y, con ello, su coste.
- **Amazon EFS** y **Amazon RDS** permiten activar el cifrado en reposo al crear el recurso.

=== "Consola AWS"

    1. Abrir el *bucket* → pestaña **Propiedades** → **Cifrado predeterminado** → **Editar**.
    2. **Tipo de cifrado**: **Cifrado del servidor con claves de AWS KMS (SSE-KMS)**.
    3. **Clave de AWS KMS**: **Elegir entre sus claves de AWS KMS** y seleccionar la clave administrada por el cliente.
    4. **Clave de bucket**: **Habilitar**. Pulsar **Guardar cambios**.

=== "AWS CLI"

    ```bash
    # Cifrado por defecto del bucket con una clave de KMS y clave de bucket activada
    aws s3api put-bucket-encryption --bucket $username-abdan-destino \
        --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"aws:kms","KMSMasterKeyID":"<arn-clave-kms>"},"BucketKeyEnabled":true}]}'
    ```

---

## 4. Control de acceso

El principio de **mínimo privilegio** implica que cada servicio y cada usuario reciba solo los permisos imprescindibles:

- **DataSync** accede al *bucket* mediante un rol IAM. Ese rol debe limitarse al *bucket* y al prefijo de destino, y a las acciones necesarias (listar, leer, escribir).
- **Transfer Family** asigna a cada usuario un rol y, opcionalmente, una **política de sesión** que lo restringe a su carpeta.
- Las **políticas de bucket** pueden limitar el acceso a determinados roles, a un *endpoint* de VPC concreto (condición `aws:SourceVpce`) o a conexiones cifradas.
- Las **políticas del sistema de archivos** de EFS limitan qué roles pueden montarlo y exigen TLS (apartado 3.1).
- Las **políticas de clave de KMS** controlan quién puede cifrar y descifrar con cada clave.

> **En el Learner Lab** no se pueden crear roles IAM; se utiliza el rol predefinido `LabRole`, que tiene permisos amplios, y algunas acciones, como crear ubicaciones de EFS en DataSync, no están permitidas. Por eso, las dos prácticas de la unidad se realizan en la cuenta de empresa, donde cada servicio usa un rol específico con los permisos mínimos.

---

## 5. Conectividad privada

| Mecanismo                                    | Descripción                                                                                   | Uso en la unidad                                                                                |
| -------------------------------------------- | --------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------- |
| **VPN de sitio a sitio**                     | Túnel IPsec cifrado a través de Internet entre la red local y la VPC.                         | Conexión del centro de datos con AWS.                                                           |
| **AWS Direct Connect**                       | Conexión física dedicada entre la red local y AWS, con ancho de banda y latencia predecibles. | Migraciones grandes y flujos híbridos permanentes.                                              |
| ***Endpoint* de puerta de enlace para S3**   | Permite que los recursos de la VPC accedan a S3 sin salir a Internet. Sin coste adicional.    | Acceso a S3 desde las subredes privadas de `vpc-abdan` en la práctica (apartado 5.1).           |
| ***Endpoint* de interfaz (AWS PrivateLink)** | Interfaz de red con IP privada en una subred, que da acceso privado a la API de un servicio.  | DataSync con *endpoint* de VPC.                                                                 |
| **Grupos de seguridad**                      | Cortafuegos con estado aplicado a las interfaces de red.                                      | Restringir el tráfico al destino de montaje de EFS o a las IP de cada socio en Transfer Family. |

La combinación de **VPN o Direct Connect** con un ***endpoint* de interfaz** garantiza que los datos viajan desde el origen hasta el servicio sin pasar por Internet.

### 5.1. El *endpoint* de puerta de enlace para S3

Una instancia en una subred privada no tiene IP pública. Para llegar a Amazon S3 necesita una salida: sin *endpoint*, su tráfico sale por el **NAT Gateway** hacia las direcciones públicas de S3. Un ***endpoint* de puerta de enlace** (*gateway endpoint*) añade a la tabla de rutas de la subred una ruta cuyo destino es la **lista de prefijos** de S3 de la región (`pl-…`) y cuyo siguiente salto es el *endpoint* (`vpce-…`). Las aplicaciones no cambian: siguen usando el mismo nombre DNS de S3, pero los paquetes ya no pasan por el NAT.

Es la situación de la práctica: `vpc-abdan` tiene un *endpoint* de S3 asociado a su tabla de rutas privada.

**Para qué se hace:**

- **Seguridad:** el tráfico hacia S3 no sale de la red de AWS por direcciones públicas y deja de depender del NAT Gateway.
- **Control:** S3 recibe las peticiones con la **IP privada** de la instancia y el identificador del *endpoint*. La política del *bucket* puede exigir que el acceso llegue por un *endpoint* concreto (condición `aws:SourceVpce`) o desde una VPC (`aws:SourceVpc`).
- **Coste:** el *endpoint* de puerta de enlace no tiene cargo, y el tráfico que va por él ya no paga el procesamiento por GB del NAT Gateway. En una migración de muchos GB hacia S3, el ahorro es apreciable.

**Consecuencias que hay que tener en cuenta:**

| Consecuencia | Detalle |
| --- | --- |
| Solo sirve en su región | Un *endpoint* de eu-south-2 solo encamina el tráfico hacia *buckets* de eu-south-2. El acceso a *buckets* de otras regiones sigue saliendo por el NAT. |
| Solo para la VPC | No lo pueden usar redes conectadas por VPN, Direct Connect, *transit gateway* o *peering*: el centro de datos de la empresa no llega a S3 a través de él. Para eso hace falta un *endpoint* de interfaz. |
| Afecta a toda la subred | La ruta se aplica a todas las subredes asociadas a la tabla de rutas. Al crearlo, se cortan las conexiones TCP abiertas con S3, por lo que conviene hacerlo sin tareas en curso. |
| Política del *endpoint* | Por defecto permite el acceso completo. Si se restringe a ciertos *buckets*, se bloquea cualquier otro, incluidos los que usan servicios de AWS o los repositorios de paquetes. |
| Política `aws:SourceVpce` | Si el *bucket* exige el *endpoint*, deja de ser accesible desde la consola web y desde cualquier equipo fuera de la VPC, incluido el del administrador. |
| `aws:SourceIp` | Deja de funcionar para las peticiones que llegan por el *endpoint*, porque S3 ve direcciones privadas; hay que usar `aws:VpcSourceIp`. |
| Resto de servicios | Solo cubre S3 (y DynamoDB con su propio *endpoint*). Systems Manager, DMS o Secrets Manager siguen saliendo por el NAT, salvo que se creen *endpoints* de interfaz, que sí tienen coste por hora y por GB. |

=== "Consola AWS"

    1. **VPC → Puntos de conexión → Crear punto de conexión** (*Create endpoint*).
    2. **Categoría de servicio**: **Servicios de AWS**. Buscar `com.amazonaws.eu-south-2.s3` y elegir el de **Tipo** **Gateway**.
    3. **VPC**: `vpc-abdan`. **Tablas de enrutamiento**: la tabla privada `vpc-abdan-private-rt`.
    4. **Política**: **Acceso completo**. Pulsar **Crear punto de conexión**.
    5. En la tabla de rutas privada aparece la ruta `pl-…` → `vpce-…`.

=== "AWS CLI"

    ```bash
    aws ec2 create-vpc-endpoint --region eu-south-2 \
        --vpc-id <id-vpc-abdan> --vpc-endpoint-type Gateway \
        --service-name com.amazonaws.eu-south-2.s3 \
        --route-table-ids <id-tabla-privada>

    # Comprobar la ruta hacia la lista de prefijos de S3
    aws ec2 describe-route-tables --route-table-ids <id-tabla-privada> \
        --query "RouteTables[0].Routes[?DestinationPrefixListId]"
    ```

---

## 6. Monitorización

### 6.1. Métricas y registros

| Servicio            | Métricas principales en CloudWatch                                               | Registros                                             |
| ------------------- | -------------------------------------------------------------------------------- | ----------------------------------------------------- |
| AWS DataSync        | Bytes y ficheros preparados, transferidos y verificados.                         | CloudWatch Logs e informes de tarea en S3.            |
| AWS Transfer Family | Bytes y ficheros de entrada y salida; ejecuciones de flujos.                     | Registros estructurados de sesión en CloudWatch Logs. |
| Amazon S3           | Tamaño del *bucket*, número de objetos y, opcionalmente, métricas de peticiones. | Registros de acceso al servidor.                      |

Sobre estas métricas se definen **alarmas de CloudWatch**, por ejemplo cuando no se ha transferido ningún byte en el periodo esperado.

### 6.2. Eventos y notificaciones

**Amazon EventBridge** recibe los cambios de estado de los servicios y permite reaccionar ante ellos. La siguiente regla detecta las ejecuciones de DataSync que terminan con error, para enviarlas, por ejemplo, a un tema de Amazon SNS que notifique por correo electrónico:

```json
{
  "source": ["aws.datasync"],
  "detail-type": ["DataSync Task Execution State Change"],
  "detail": { "State": ["ERROR"] }
}
```

=== "Consola AWS"

    1. **Amazon SNS → Temas → Crear tema**: tipo **Estándar**, nombre `$username-abdan-alertas`. En el tema, **Crear suscripción** con el protocolo **Correo electrónico** y confirmarla desde el correo recibido.
    2. **Amazon EventBridge → Reglas → Crear regla** (*Create rule*), en el bus `default`, con el tipo **Regla con un patrón de eventos**.
    3. En **Patrón de eventos**, elegir **Patrones personalizados (editor JSON)** y pegar el patrón anterior.
    4. **Destino**: **Tema de SNS** → `$username-abdan-alertas`. Pulsar **Crear regla**.

=== "AWS CLI"

    ```bash
    # Tema y suscripción por correo (hay que confirmarla desde el correo recibido)
    aws sns create-topic --name $username-abdan-alertas
    aws sns subscribe --topic-arn <arn-tema> --protocol email \
        --notification-endpoint <correo>

    # Regla con el patrón anterior (guardado en patron-datasync.json) y destino SNS
    aws events put-rule --name $username-abdan-datasync-errores \
        --event-pattern file://patron-datasync.json
    aws events put-targets --rule $username-abdan-datasync-errores \
        --targets Id=sns,Arn=<arn-tema>
    ```

    Si se usa la CLI, la política de acceso del tema debe permitir `sns:Publish` al servicio `events.amazonaws.com`; la consola la añade automáticamente.

---

## 7. Auditoría

- **AWS CloudTrail** registra las llamadas a la API de AWS: quién creó o modificó una tarea de DataSync, un usuario de Transfer Family o una política de *bucket*, cuándo y desde dónde. Por defecto registra los **eventos de administración**; los **eventos de datos** de S3 (lectura y escritura de objetos) deben activarse expresamente.
- Los **informes de tarea de DataSync** y los **registros de Transfer Family** documentan qué ficheros se transfirieron, por quién y con qué resultado.
- Los **registros de acceso al servidor de S3** recogen cada petición recibida por el *bucket*.

Estos registros constituyen la **evidencia** de que la transferencia se ha realizado únicamente entre los orígenes y destinos especificados, tal como exigen los criterios RA5.e y RA6.d.

---

## 8. Lista de comprobación

| Control                                                                                      | Comprobado |
| -------------------------------------------------------------------------------------------- | ---------- |
| Los datos viajan cifrados (TLS, SSH o IPsec).                                                | ☐          |
| El destino cifra los datos en reposo (SSE-S3 o SSE-KMS).                                     | ☐          |
| El *bucket* deniega las peticiones sin TLS y bloquea el acceso público.                      | ☐          |
| Los roles y usuarios tienen solo los permisos necesarios.                                    | ☐          |
| El tráfico no atraviesa Internet cuando el caso lo exige (VPN, Direct Connect, *endpoints*). | ☐          |
| Las métricas y registros de cada transferencia se envían a CloudWatch.                       | ☐          |
| Existe una notificación ante errores (EventBridge y SNS).                                    | ☐          |
| CloudTrail registra la actividad sobre los recursos implicados.                              | ☐          |
| La integridad final se ha verificado con recuentos y sumas de comprobación.                  | ☐          |

---

## 9. Ideas clave

- La seguridad de una transferencia se diseña por capas: red, identidad, datos y supervisión.
- El cifrado en tránsito puede imponerse con políticas de *bucket*; el cifrado en reposo está activo por defecto en S3 y puede reforzarse con KMS.
- Los roles IAM y las políticas de sesión aplican el mínimo privilegio a los servicios y a los usuarios.
- VPN, Direct Connect y los *endpoints* de VPC permiten transferencias sin exposición a Internet.
- CloudWatch y EventBridge supervisan las transferencias; CloudTrail y los registros de cada servicio las auditan.

## 10. Preguntas de autoevaluación

1. ¿Qué diferencia hay entre un *endpoint* de puerta de enlace y un *endpoint* de interfaz?

    ??? success "Solución"

        El *endpoint* de puerta de enlace añade una ruta a la tabla de rutas, solo sirve para S3 y DynamoDB y no tiene coste. El de interfaz crea una interfaz de red con IP privada en la subred (AWS PrivateLink), sirve para muchos servicios, se protege con grupos de seguridad y se factura por hora y por GB.

2. ¿Por qué no basta con el cifrado por defecto SSE-S3 si la organización necesita auditar cada uso de la clave de cifrado?

    ??? success "Solución"

        Con SSE-S3, las claves las gestiona S3 y su uso no queda registrado de forma individual. Con SSE-KMS y una clave administrada por el cliente, cada uso de la clave queda en CloudTrail y la política de la clave controla quién puede cifrar y descifrar.

3. Diseña una regla de EventBridge que avise cuando una ejecución de DataSync termina correctamente. ¿Qué cambiarías respecto a la del apartado 6.2?

    ??? success "Solución"

        El mismo patrón cambiando el estado: `"detail": { "State": ["SUCCESS"] }` en lugar de `["ERROR"]`.

4. Para proteger un *bucket*, se añade una política que deniega todo acceso que no llegue por el *endpoint* de puerta de enlace de la VPC. Al día siguiente, el administrador no puede ver los objetos desde la consola y el centro de datos no puede subir ficheros por la VPN. ¿Por qué ocurre?

    ??? success "Solución"

        La condición `aws:SourceVpce` solo se cumple con peticiones que entran por ese *endpoint*, es decir, desde recursos de la VPC asociados a la tabla de rutas. La consola web y el equipo del administrador acceden por Internet, y un *endpoint* de puerta de enlace no puede usarse desde redes conectadas por VPN o Direct Connect. Habría que permitir también esos orígenes o usar un *endpoint* de interfaz para el centro de datos.

---

## Referencias

- AWS. *Protecting data with encryption* (Amazon S3 User Guide). <https://docs.aws.amazon.com/AmazonS3/latest/userguide/UsingEncryption.html>
- AWS. *What is AWS DataSync?* <https://docs.aws.amazon.com/datasync/latest/userguide/what-is-datasync.html>
- AWS. *Using IAM to control access to file systems* (Amazon EFS User Guide). <https://docs.aws.amazon.com/efs/latest/ug/iam-access-control-nfs-efs.html>
- AWS. *Mounting with IAM authorization* (Amazon EFS User Guide). <https://docs.aws.amazon.com/efs/latest/ug/mounting-IAM-option.html>
- AWS. *What is AWS Transfer Family?* <https://docs.aws.amazon.com/transfer/latest/userguide/what-is-aws-transfer-family.html>
- AWS. *Gateway endpoints for Amazon S3*. <https://docs.aws.amazon.com/vpc/latest/privatelink/vpc-endpoints-s3.html>
- AWS. *What is AWS CloudTrail?* <https://docs.aws.amazon.com/awscloudtrail/latest/userguide/cloudtrail-user-guide.html>
