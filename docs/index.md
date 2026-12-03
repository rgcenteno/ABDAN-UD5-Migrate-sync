Bienvenid@ a la documentación de la Unidad Didáctica 5 del módulo: Administración de bases de datos y almacenamiento en la nube

# Transferencia, sincronización y migración de datos

En esta unidad se estudian los servicios y técnicas de AWS para **mover datos** hacia la nube y entre sus servicios:

- **Amazon S3 y la AWS CLI**: transferencia y sincronización de ficheros con `aws s3 cp` y `aws s3 sync`, replicación bidireccional entre *buckets*, carga multiparte, S3 Transfer Acceleration y verificación de la integridad.
- **AWS DataSync**: servicio administrado de transferencia en línea entre sistemas de ficheros y almacenamiento de objetos, con verificación, transferencia incremental y programación.
- **AWS Transfer Family**: servidores SFTP, FTPS y FTP administrados para el intercambio de ficheros con terceros sobre Amazon S3 o Amazon EFS.
- **Transferencia fuera de línea**: la familia AWS Snow y AWS Data Transfer Terminal, para volúmenes que no pueden trasladarse por red en un plazo razonable.
- **AWS Database Migration Service (DMS)**: conversión del esquema con DMS Schema Conversion y migración de bases de datos con carga completa y captura de datos de cambios (CDC), junto con las técnicas nativas de cada motor.

En las unidades anteriores se trabajó con el almacenamiento de objetos, bloques y ficheros, y con las bases de datos administradas. En esta se aborda el **flujo de información** entre esos sistemas y el exterior: elegir la opción de transferencia adecuada, estimar su tiempo y su coste, configurar conexiones seguras, automatizar la sincronización y supervisar el proceso hasta comprobar que los datos llegan íntegros.

---

## Resultado de aprendizaje

**RA5.** Gestiona los datos tanto desde el exterior, como entre sistemas de almacenamiento y bases de datos soportados por la entidad proveedora de nube, utilizando tanto herramientas gráficas, como de línea de comandos, API y/o IaC, para facilitar el flujo de información en el sistema.

### Criterios de evaluación y dónde se trabajan

| Criterio | Contenido | Apartados |
| --- | --- | --- |
| **a)** Opción de transferencia y sincronización según los requisitos funcionales, de latencia y de seguridad | Estrategias 7R, transferencia en línea o fuera de línea, tiempo de transferencia, comparativas de servicios y de técnicas de migración de bases de datos | [Fundamentos](01-fundamentos-migracion-datos.md#4-transferencia-en-linea-frente-a-fuera-de-linea), [DataSync frente a otras herramientas](03-aws-datasync.md#9-datasync-frente-a-otras-herramientas), [Transfer Family frente a DataSync](04-aws-transfer-family.md#10-transfer-family-frente-a-datasync), [Opciones para grandes volúmenes](05-transferencia-fuera-de-linea.md#5-comparativa-de-opciones-para-grandes-volumenes), [Técnicas de migración](06a-migracion-bases-datos.md#35-comparativa) |
| **b)** Tablas de precios de transferencia y sincronización, teniendo en cuenta todos los costes de uso | Transferencia saliente, precio por GB y por hora, AWS Pricing Calculator | [Modelo de costes](01-fundamentos-migracion-datos.md#6-modelo-de-costes), [Modos de tarea de DataSync](03-aws-datasync.md#4-modos-de-tarea), [Costes de Transfer Family](04-aws-transfer-family.md#9-costes), [Costes de Data Transfer Terminal](05-transferencia-fuera-de-linea.md#42-modelo-de-costes), [Costes de DMS](06b-aws-dms.md#10-costes) |
| **c)** Conexiones con las herramientas del proveedor para un flujo de datos seguro y eficiente | AWS CLI, carga multiparte, ubicaciones y agentes de DataSync, endpoints de Transfer Family, proveedores de datos y puntos de enlace de DMS, conectividad privada | [Amazon S3 como destino](02-amazon-s3-destino-datos.md), [Componentes de DataSync](03-aws-datasync.md#3-componentes), [Tipos de endpoint](04-aws-transfer-family.md#4-tipos-de-endpoint), [DMS Schema Conversion](06b-aws-dms.md#6-conversion-del-esquema-con-dms-schema-conversion), [Creación de la tarea de DMS](06b-aws-dms.md#83-creacion-de-la-instancia-los-puntos-de-enlace-y-la-tarea), [Conectividad privada](07-seguridad-monitorizacion-auditoria.md#5-conectividad-privada) |
| **d)** Provisión de dispositivos para la transferencia fuera de línea, con atención a la seguridad y el cifrado | Ciclo de vida de un trabajo de importación, cifrado con AWS KMS, cadena de custodia, AWS Data Transfer Terminal | [Transferencia fuera de línea](05-transferencia-fuera-de-linea.md) |
| **e)** Visibilidad, acceso, seguridad, monitorización, observabilidad y auditoría, para que los datos solo circulen entre los orígenes y destinos especificados | Cifrado en tránsito y en reposo, IAM y políticas de *bucket*, puntos de enlace de VPC, usuarios de Transfer Family, CloudTrail | [Seguridad, monitorización y auditoría](07-seguridad-monitorizacion-auditoria.md), [Gestión de usuarios de Transfer Family](04-aws-transfer-family.md#5-gestion-de-usuarios), [Seguridad durante la migración](06a-migracion-bases-datos.md#6-seguridad-durante-la-migracion) |
| **f)** Sincronización unidireccional y bidireccional, automática y desatendida, cumpliendo requisitos de latencia | Unidireccional: `aws s3 sync` programado, tareas programadas de DataSync, replicación nativa y CDC de DMS. Bidireccional: replicación de S3 en ambos sentidos con S3 RTC y replicación bidireccional de DMS | [Sincronización con `aws s3 sync`](02-amazon-s3-destino-datos.md#42-sincronizacion-unidireccional-con-aws-s3-sync), [Sincronización bidireccional entre buckets](02-amazon-s3-destino-datos.md#5-sincronizacion-bidireccional-entre-buckets), [Opciones de una tarea de DataSync](03-aws-datasync.md#5-opciones-de-configuracion-de-una-tarea), [Replicación nativa](06a-migracion-bases-datos.md#33-replicacion-nativa), [Tipos de tarea de DMS](06b-aws-dms.md#4-tipos-de-tarea) |
| **g)** Importación o exportación manual o supervisada, cuando no se requiere replicación periódica | `aws s3 cp`, ejecución manual de DataSync, SFTP, volcado lógico y restauración | [Comandos de alto nivel](02-amazon-s3-destino-datos.md#41-comandos-de-alto-nivel), [Ejemplo de Transfer Family](04-aws-transfer-family.md#7-ejemplo-servidor-sftp-con-un-usuario-aislado), [Volcado lógico y restauración](06a-migracion-bases-datos.md#31-volcado-logico-y-restauracion) |
| **h)** Monitorización de la importación, exportación o sincronización para detectar problemas de conectividad o de integridad | Sumas de comprobación, verificación de DataSync, validación de DMS, CloudWatch, EventBridge | [Verificación de la integridad](02-amazon-s3-destino-datos.md#8-verificacion-de-la-integridad), [Monitorización de DataSync](03-aws-datasync.md#8-monitorizacion), [Validación de los datos](06a-migracion-bases-datos.md#5-validacion-de-los-datos), [Validación y monitorización de DMS](06b-aws-dms.md#9-validacion-y-monitorizacion), [Monitorización](07-seguridad-monitorizacion-auditoria.md#6-monitorizacion) |

!!! note "Relación con el RA6"
    Los criterios **e)**, **f)** y **g)** del RA6 (sincronización, importación o exportación y su monitorización en un entorno de nube híbrida) coinciden con los criterios **f)**, **g)** y **h)** del RA5 y se trabajan en los mismos apartados.

---

## Material audiovisual

Los apartados siguen el mismo orden que las sesiones grabadas:

| Sesión | Apartados relacionados |
| --- | --- |
| Estrategias de migración: las 7R | [Estrategias de migración](01-fundamentos-migracion-datos.md#3-estrategias-de-migracion-las-7r) |

!!! info "Núcleo y contenido opcional"
    Las secciones del menú forman el **núcleo** de la unidad: lo que piden los criterios de evaluación y usa la práctica. Algunas páginas terminan con un apartado **Para saber más**, con bloques plegables que amplían ese mismo tema y que no son necesarios para la práctica.

!!! tip "Consola AWS y AWS CLI"
    Las operaciones sobre los recursos de AWS se muestran en dos pestañas: **Consola AWS**, con los pasos en la consola web, y **AWS CLI**, con los comandos equivalentes. Al elegir una pestaña, todas las del sitio cambian a la misma opción. Los nombres de menús y botones corresponden a la consola en **español** (entre paréntesis se indica a veces el nombre en inglés) y pueden variar ligeramente cuando AWS actualiza la interfaz.

    Los comandos que se ejecutan **en el equipo de origen, en la instancia o en el cliente de base de datos** (`aws s3 sync`, `mysqldump`, `mysql`, `psql`, `sftp`…) no tienen equivalente en la consola y se muestran sin pestañas.

!!! note "Nombres de los recursos"
    Todos los recursos de AWS que crea el alumnado se llaman `$username-abdan-<recurso>`, donde `$username` es la primera letra del nombre, la primera letra del primer apellido y el segundo apellido completo, en minúsculas y sin tildes (por ejemplo, `rgcenteno-abdan-mysql`). Los ejemplos de los apuntes siguen la misma convención; en la AWS CLI basta con definir antes la variable: `export username=rgcenteno`.

!!! note "Región y entorno de los ejemplos"
    Los ejemplos de los apuntes utilizan **`us-east-1`**, la región del AWS Academy Learner Lab, y algunos ejercicios la región de **España** (`eu-south-2`) para ilustrar la residencia de los datos. Las dos prácticas (la práctica corta de DataSync y la de migración con DMS) se realizan en **`eu-south-2`**, en la **cuenta de AWS de la empresa** y dentro de la VPC `vpc-abdan`, porque necesitan roles IAM y acciones que el Learner Lab no permite. La transferencia fuera de línea se estudia de forma teórica.
