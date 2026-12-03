# UD5 · 1. Fundamentos de la migración de datos

![image](img/ud5-01-portada.jpg)

## 1. Introducción

Toda organización que adopta la nube se enfrenta, tarde o temprano, al problema de **mover datos**: ficheros de un servidor departamental, copias de seguridad, bases de datos de producción o intercambios periódicos con terceros. Esta operación, que en apariencia consiste simplemente en «copiar», condiciona en realidad el éxito de todo el proyecto: un traslado mal planificado puede provocar pérdida de datos, interrupciones del servicio o costes no previstos.

Este documento presenta el marco conceptual de la unidad: la terminología básica, las estrategias de migración, los criterios para elegir entre transferencia en línea y fuera de línea, el cálculo del tiempo de transferencia y el modelo de costes asociado.

### Objetivos

Al finalizar esta sesión, el alumnado será capaz de:

- Distinguir entre transferencia, sincronización y migración de datos.
- Identificar la estrategia de migración adecuada (las 7R) para un caso dado.
- Estimar el tiempo de una transferencia a partir del volumen de datos y del ancho de banda disponible.
- Reconocer los componentes de coste de una transferencia en AWS.

---

## 2. Conceptos básicos

| Concepto                          | Definición                                                                                                                 | Ejemplo                                                                        |
| --------------------------------- | -------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| **Transferencia**                 | Copia puntual de un conjunto de datos de un origen a un destino.                                                           | Subir el histórico de facturas de 2020 a un *bucket* S3.                       |
| **Sincronización unidireccional** | Copia periódica que replica en el destino los cambios producidos en el origen.                                             | Cada noche se copian a S3 los ficheros nuevos o modificados del servidor NFS.  |
| **Sincronización bidireccional**  | Los cambios en cualquiera de los extremos se propagan al otro. Exige resolver conflictos.                                  | Carpeta compartida entre la sede y la nube.                                    |
| **Migración**                     | Traslado definitivo de datos (y, a menudo, del sistema que los usa) a un nuevo entorno, con un punto de corte (*cutover*). | Trasladar la base de datos de gestión a Amazon RDS y apagar el servidor local. |

Cualquiera de estas operaciones debe garantizar tres propiedades:

- **Integridad:** los datos llegan completos y sin alteraciones. Se verifica mediante sumas de comprobación (*checksums*) y recuentos.
- **Seguridad:** los datos están cifrados en tránsito y en reposo, y solo los perfiles autorizados intervienen en el proceso.
- **Disponibilidad:** el sistema de origen sigue prestando servicio durante el traslado, o la interrupción se reduce al mínimo aceptable.

---

## 3. Estrategias de migración: las 7R

Una **estrategia de migración** es la forma en que se traslada a la nube una aplicación concreta, junto con sus datos. AWS clasifica las posibles estrategias en siete categorías, conocidas como **las 7R** por su nombre en inglés. Aunque se formulan para aplicaciones completas, cada una determina qué se hace con los datos: si se copian tal cual, si se trasladan a un servicio gestionado, si se transforman o si simplemente se archivan.

La estrategia se decide **aplicación por aplicación**, normalmente en la fase de evaluación del proyecto. Una misma empresa suele aplicar varias a la vez. Para verlo, en este apartado se usa un caso ficticio: la empresa **Distribuciones Atlántico** quiere abandonar su centro de datos y ha inventariado siete aplicaciones.

| Aplicación de Distribuciones Atlántico | Situación | Estrategia |
| --- | --- | --- |
| Intranet antigua | Nadie la usa desde hace meses | Retire |
| Control de la planta de envasado | Depende de maquinaria con hardware propio | Retain |
| Tienda en línea en una máquina virtual | Funciona bien y hay prisa por cerrar el centro de datos | Rehost |
| Base de datos de la tienda en la cuenta de desarrollo de AWS | Debe pasar a la cuenta de producción, en España | Relocate |
| Servidor MySQL del ERP | Copias y parches manuales, sin alta disponibilidad | Replatform |
| CRM desarrollado a medida | Sin mantenimiento; existen productos SaaS equivalentes | Repurchase |
| Aplicación de pedidos | Monolítica; no soporta los picos de campaña | Refactor |

![Las 7R ordenadas por el grado de cambio que introducen](img/ud5-01-7r-panorama.png)

*Las 7R ordenadas de menor a mayor grado de cambio. A la izquierda, lo que no se migra; a la derecha, lo que se transforma más a fondo.*

### 3.1. Retire (retirar)

Se **elimina** la aplicación porque ya no aporta valor. Se apagan sus servidores y no se migra nada, salvo los datos que haya que conservar por obligación legal.

![Retire: la aplicación se apaga y solo se archivan los datos obligatorios](img/ud5-01-7r-retire.png)

- **Cuándo se elige:** la aplicación no aporta valor al negocio, su mantenimiento cuesta más de lo que aporta, usa un sistema operativo sin soporte (un riesgo de seguridad) o no recibe conexiones desde hace tiempo. AWS denomina *aplicaciones zombi* a las que usan de media menos del 5 % de CPU y memoria, y considera un indicio para retirar una aplicación que no haya recibido conexiones en los últimos 90 días.
- **Ejemplo:** la intranet antigua de Distribuciones Atlántico lleva meses sin uso. Se apaga, y los documentos que deben conservarse por motivos legales se archivan.
- **Los datos:** se decide qué se borra y qué se conserva. Lo que se conserva se lleva a un almacenamiento de archivo barato, como **S3 Glacier Deep Archive**, con una regla de ciclo de vida que lo elimine al terminar el plazo legal.

Retirar aplicaciones es la forma más rápida de reducir el tamaño y el coste de una migración: lo que se retira no hay que trasladarlo.

### 3.2. Retain (retener)

La aplicación **se queda**, de momento, en el entorno de origen. No es una renuncia definitiva: se puede migrar más adelante.

![Retain: la aplicación se queda en local, con una sincronización opcional hacia la nube](img/ud5-01-7r-retain.png)

- **Cuándo se elige:**
    - Depende de **hardware específico** sin equivalente en la nube (maquinaria industrial, *mainframes*, sistemas como IBM AS/400).
    - Hay **requisitos normativos** de residencia de los datos que impiden trasladarla.
    - Tiene **dependencias** con otras aplicaciones que deben migrarse antes.
    - Se ha **renovado hace poco** y conviene amortizar la inversión.
    - El fabricante va a publicar pronto una **versión SaaS**.
- **Ejemplo:** el control de la planta de envasado está conectado a las máquinas y no puede moverse.
- **Los datos:** se quedan en local, pero pueden **sincronizarse** periódicamente con la nube, por ejemplo con AWS DataSync hacia S3, para analizarlos. Es el origen de muchas **arquitecturas híbridas**.

### 3.3. Rehost (realojar o *lift and shift*)

La aplicación se traslada **sin ningún cambio**: los mismos servidores, con el mismo sistema operativo, la misma aplicación y los mismos datos, pasan a ser instancias EC2.

![Rehost: la máquina virtual se copia tal cual a una instancia EC2](img/ud5-01-7r-rehost.png)

- **Cuándo se elige:** hay prisa (cierre de un centro de datos, fin de un contrato de alojamiento), hay muchos servidores que trasladar o la aplicación funciona bien y no se quiere arriesgar un cambio.
- **Ejemplo:** la tienda en línea, que se ejecuta en una máquina virtual con Apache, PHP y MySQL, pasa a una instancia EC2 idéntica.
- **Los datos:** viajan **dentro de los discos** de los servidores, que se replican de forma continua hacia volúmenes EBS. La aplicación sigue en servicio durante la replicación, y la parada se limita al **corte**.
- **Herramientas:** **AWS Transform MGN** (antes AWS Application Migration Service) replica los servidores y lanza las instancias equivalentes. Para importar imágenes de máquinas virtuales existe también **VM Import/Export**.

El *rehost* no aprovecha las ventajas de la nube: la base de datos sigue instalada a mano dentro del servidor. Su valor está en que, una vez en AWS, es más fácil optimizar la aplicación después.

### 3.4. Relocate (reubicar)

Se traslada la **plataforma completa** sin cambiar la aplicación ni la forma de operarla. Tiene dos usos:

- Trasladar de una vez **muchos servidores** desde una plataforma de virtualización local a la versión en la nube de **esa misma plataforma**.
- **Mover recursos que ya están en AWS** a otra VPC, otra región u otra cuenta. Por ejemplo, llevar una instancia de Amazon RDS a la cuenta de producción.

![Relocate: una base de datos RDS se traslada a otra cuenta y otra región mediante instantáneas](img/ud5-01-7r-relocate.png)

- **Cuándo se elige:** cuando lo que cambia es el **lugar** (cuenta, región, VPC o centro de datos) y no la tecnología. Es la estrategia más rápida, porque no altera la arquitectura de la aplicación.
- **Ejemplo:** la base de datos de la tienda se creó en la cuenta de desarrollo, en Irlanda (`eu-west-1`). Para producción debe estar en otra cuenta y en España (`eu-south-2`), por la residencia de los datos.
- **Los datos:** viajan mediante **instantáneas compartidas** entre cuentas, **copias de instantáneas** entre regiones o **replicación de S3**. Una instantánea cifrada con la clave predeterminada `aws/rds` no puede compartirse: primero se copia cifrándola con una clave administrada por el cliente, y esa clave también se comparte con la cuenta de destino.

### 3.5. Replatform (redefinir la plataforma o *lift, tinker and shift*)

La aplicación se traslada con **algunas optimizaciones** para aprovechar la nube, sin rediseñarla. Los cambios pueden ser pocos o muchos, según los objetivos.

![Replatform: la aplicación pasa a EC2 y la base de datos a Amazon RDS](img/ud5-01-7r-replatform.png)

- **Cuándo se elige:** se quiere dejar de administrar componentes que AWS ofrece como servicio gestionado, actualizar el sistema operativo, cambiar de Windows a Linux, usar procesadores **Graviton** o pasar de máquinas virtuales a **contenedores**, todo ello sin reescribir el código.
- **Ejemplo:** el servidor MySQL del ERP pasa a **Amazon RDS for MySQL**. La aplicación solo cambia la dirección de conexión, y a cambio obtiene copias automáticas, parches gestionados y alta disponibilidad Multi-AZ.
- **Los datos:** se **migran a un servicio gestionado**. Con el mismo motor, se usan el volcado y la restauración, la replicación nativa o AWS DMS (documento 6). En arquitecturas con contenedores, el estado que guardaba el servidor pasa a EFS, S3 o una base de datos gestionada.

Es la estrategia que más se trabaja en este módulo: las unidades de RDS, Aurora y DynamoDB describen precisamente los servicios de destino de un *replatform*.

### 3.6. Repurchase (recomprar o *drop and shop*)

La aplicación se **sustituye** por otro producto, normalmente un servicio **SaaS** o la versión en la nube del mismo fabricante. Ya no hay servidores que mantener: se paga por uso o por usuario.

![Repurchase: el CRM a medida se sustituye por un CRM SaaS](img/ud5-01-7r-repurchase.png)

- **Cuándo se elige:** se quiere pasar de una licencia tradicional a SaaS, actualizar a la versión en la nube del fabricante o abandonar una aplicación a medida que ya existe en el mercado.
- **Ejemplo:** el CRM desarrollado a medida, que nadie mantiene, se sustituye por un CRM SaaS.
- **Los datos:** es la estrategia en la que los datos **cambian de forma**. Hay que exportarlos (por ejemplo, a CSV), **adaptarlos al modelo de datos del nuevo producto** (sus campos, códigos y relaciones) e importarlos con las herramientas que ofrece el proveedor. Antes de contratar, hay que comprobar dónde guardará el proveedor los datos y si cumple los requisitos de seguridad y de residencia.

Después de la compra queda trabajo: formar a los usuarios, integrar el producto con el sistema de autenticación de la empresa y asegurar la red entre ambos.

### 3.7. Refactor (rediseñar)

La aplicación se **rediseña** para aprovechar los servicios nativos de la nube: se divide en componentes independientes, se adopta una arquitectura sin servidor o basada en eventos y cada parte usa el almacén de datos que mejor le conviene.

![Refactor: la aplicación monolítica se divide en servicios nativos de AWS](img/ud5-01-7r-refactor.png)

- **Cuándo se elige:** la aplicación no soporta la demanda del negocio, es un **monolito** que retrasa cada cambio, nadie sabe mantenerla o no existe su código fuente. También cuando, por normativa, hay que separar una base de datos: unas tablas se migran y otras se quedan en local.
- **Ejemplo:** la aplicación de pedidos no soporta los picos de campaña. Se rediseña con Amazon API Gateway y AWS Lambda; los pedidos pasan a DynamoDB, las imágenes del catálogo a S3 y la facturación a Aurora.
- **Los datos:** se **transforman**. Cambian el esquema, el modelo (por ejemplo, de relacional a clave-valor) y a veces el motor, lo que exige convertir el esquema (DMS Schema Conversion) y procesos de transformación.

Es la estrategia más costosa y arriesgada. Por eso AWS recomienda, en las migraciones grandes, **no rediseñar durante la migración**: es mejor migrar primero con Rehost, Relocate o Replatform y modernizar después, cuando la aplicación ya está en la nube.

### 3.8. Comparativa

| Estrategia | ¿Cambia la aplicación? | Esfuerzo y riesgo | Qué ocurre con los datos | Servicios de esta unidad |
| --- | --- | --- | --- | --- |
| **Retire** | Se elimina | Muy bajo | Archivado o borrado controlado | S3 (clases de archivo) |
| **Retain** | No se migra | Ninguno por ahora | Se quedan en local; sincronización opcional | DataSync |
| **Rehost** | No | Bajo | Viajan dentro de los discos | Replicación de discos a EBS |
| **Relocate** | No | Bajo | Instantáneas, copias entre regiones o cuentas, replicación | Instantáneas, replicación de S3 |
| **Replatform** | Poco | Medio | Se migran a un servicio gestionado | DMS, volcado, replicación nativa |
| **Repurchase** | Se sustituye | Medio | Exportación, adaptación e importación | S3, Transfer Family, DataSync |
| **Refactor** | Mucho | Alto | Transformación del esquema y del modelo | DMS y DMS Schema Conversion |

### 3.9. Cómo elegir la estrategia

El diagrama siguiente resume un orden razonable de preguntas. Es orientativo: en un proyecto real también pesan el coste, los plazos, las licencias y la experiencia del equipo.

![Árbol de decisión para elegir la estrategia de migración](img/ud5-01-7r-decision.png)

*Primero se descarta lo que no hay que migrar; después, lo que cambia de producto o de arquitectura; por último, se decide cómo se traslada el resto.*

En las migraciones grandes, AWS recomienda usar sobre todo **Rehost, Replatform, Relocate y Retire**, y reservar **Refactor** para cuando ninguna otra estrategia es aceptable.

AWS organiza además todo proyecto de migración en tres fases:

1. **Evaluación (*assess*):** inventario de aplicaciones y datos, volúmenes, dependencias y requisitos legales. Aquí se asigna una estrategia a cada aplicación.
2. **Movilización (*mobilize*):** diseño de la arquitectura de destino, pruebas piloto y plan detallado.
3. **Migración y modernización (*migrate and modernize*):** ejecución del traslado, validación y corte.

[Revisa la documentación oficial para más detalles](https://docs.aws.amazon.com/es_es/prescriptive-guidance/latest/large-migration-guide/migration-strategies.html)

---

## 4. Transferencia en línea frente a fuera de línea

La primera decisión técnica es **por dónde viajan los datos**:

- **En línea (*online*):** a través de la red (Internet, VPN o AWS Direct Connect). Es la opción preferente en la gran mayoría de los casos.
- **Fuera de línea (*offline*):** los datos se copian en dispositivos físicos que se transportan hasta un punto de carga de AWS. Solo se justifica con volúmenes muy grandes o conectividad muy limitada.

La figura siguiente muestra el panorama de servicios que se estudiarán en la unidad y el tipo de origen al que responde cada uno.

![Panorama de servicios de transferencia y migración de datos en AWS](img/ud5-01-panorama-servicios.png)

*Figura 1. Servicios de AWS para transferencia, sincronización y migración de datos según el tipo de origen.*

| Servicio                       | Modalidad      | Caso de uso principal                                                                | Documento |
| ------------------------------ | -------------- | ------------------------------------------------------------------------------------ | --------- |
| AWS CLI (`aws s3 cp`/`sync`)   | En línea       | Cargas sencillas y sincronizaciones ligeras hacia S3.                                | 2         |
| AWS DataSync                   | En línea       | Transferencias y sincronizaciones gestionadas de grandes sistemas de ficheros.       | 3         |
| AWS Transfer Family            | En línea       | Intercambio de ficheros con terceros mediante SFTP, FTPS, FTP o AS2.                 | 4         |
| AWS Database Migration Service | En línea       | Migración y replicación de bases de datos.                                           | Semana 2  |
| AWS Data Transfer Terminal     | Fuera de línea | Carga física de dispositivos propios en una instalación de AWS.                      | 5         |
| AWS Snowball Edge              | Fuera de línea | Envío de dispositivos de AWS. Solo para clientes existentes desde noviembre de 2025. | 5         |

---

## 5. Cálculo del tiempo de transferencia

El tiempo necesario para transferir un volumen de datos por red se estima con la expresión:

$$
T\,(\text{s}) = \frac{V\,(\text{bits})}{B\,(\text{bits/s}) \times \eta}
$$

donde *V* es el volumen de datos, *B* el ancho de banda nominal y *η* la eficiencia real del enlace. Como valor de trabajo se suele tomar **η = 0,8** (80 %), ya que nunca se dispone del ancho de banda completo.

> **Atención a las unidades.** El volumen suele expresarse en *bytes* y el ancho de banda en *bits* por segundo. Hay que multiplicar por 8: 1 TB = 8 × 10¹² bits.

**Ejemplo.** Transferir 10 TB por una línea de 100 Mbps al 80 %:

$$
T = \frac{10 \times 8 \times 10^{12}}{100 \times 10^{6} \times 0{,}8} = 10^{6}\ \text{s} \approx 11{,}6\ \text{días}
$$

| Volumen | 100 Mbps  | 1 Gbps    | 10 Gbps    |
| ------- | --------- | --------- | ---------- |
| 1 TB    | 1,2 días  | 2,8 horas | 17 minutos |
| 10 TB   | 11,6 días | 1,2 días  | 2,8 horas  |
| 100 TB  | 116 días  | 11,6 días | 1,2 días   |

*Tabla calculada con η = 0,8 y unidades decimales.*

Como criterio orientativo, la transferencia fuera de línea empieza a considerarse cuando el traslado por red supera **una semana** o cuando ocuparía un enlace que la organización necesita para su actividad diaria. Antes de descartarla, conviene valorar alternativas como ampliar temporalmente el ancho de banda o transferir solo los datos activos.

---

## 6. Modelo de costes

Una transferencia en AWS combina varios componentes de coste. Identificarlos todos es imprescindible para cumplir el criterio RA5.b.

| Componente                           | Descripción                                                   | Referencia orientativa                                                                                    |
| ------------------------------------ | ------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| Entrada de datos a AWS               | Datos que llegan desde Internet.                              | Gratuita.                                                                                                 |
| Salida de datos desde AWS            | Datos que salen hacia Internet.                               | Primeros 100 GB/mes gratuitos (agregados entre servicios); después, precio por GB según región y volumen. |
| Transferencia entre zonas o regiones | Tráfico entre zonas de disponibilidad o entre regiones.       | Precio por GB.                                                                                            |
| Servicio de transferencia            | Coste propio del servicio utilizado.                          | DataSync: 0,0125 USD/GB (modo básico). Transfer Family: 0,30 USD por hora y protocolo, más 0,04 USD/GB.   |
| Peticiones                           | Operaciones sobre el destino (por ejemplo, PUT y LIST en S3). | Precio por cada 1000 peticiones.                                                                          |
| Almacenamiento de destino            | Coste mensual de los datos ya migrados.                       | Según clase de almacenamiento.                                                                            |

*Precios de referencia en US East (N. Virginia), consultados en noviembre de 2026. Pueden variar por región y cambiar con el tiempo.*

**Recomendaciones:**

- Utilizar la **AWS Pricing Calculator** (<https://calculator.aws>) para estimar el coste completo antes de iniciar el proyecto.
- Prestar atención a los **costes fijos por tiempo** (por ejemplo, un servidor de Transfer Family se factura por hora mientras exista, aunque no se use).
- En el **Learner Lab**, el crédito es limitado. Hay que eliminar los recursos al terminar cada práctica.

---

## 7. Selección de la región y residencia de los datos

La región de destino condiciona la latencia, el coste y el cumplimiento normativo:

- **Residencia de los datos:** el Reglamento General de Protección de Datos (RGPD) exige garantías adicionales cuando los datos personales salen del Espacio Económico Europeo. Las regiones europeas (por ejemplo, `eu-south-2`, en España) facilitan su cumplimiento.
- **Disponibilidad de servicios:** no todos los servicios ni todas sus funciones están disponibles en todas las regiones. Se debe consultar la lista de servicios por región.
- **Entorno de prácticas:** el Learner Lab restringe las regiones utilizables (habitualmente `us-east-1` y `us-west-2`), y los ejemplos de los apuntes usan `us-east-1`. Las prácticas de esta unidad se realizan en la cuenta de la empresa, en `eu-south-2`, como se haría en un proyecto real.

---

## 8. Ideas clave

- Transferir, sincronizar y migrar son operaciones distintas; todas deben preservar la integridad, la seguridad y la disponibilidad.
- La estrategia de migración (7R) se decide aplicación por aplicación y determina qué se hace con los datos: archivarlos, dejarlos en local, copiarlos tal cual, trasladarlos a un servicio gestionado, adaptarlos a otro producto o transformarlos.
- En las migraciones grandes conviene migrar primero (Rehost, Relocate, Replatform, Retire) y modernizar después.
- La transferencia en línea es la opción preferente; la fuera de línea se reserva para volúmenes muy grandes o redes insuficientes.
- El tiempo de transferencia se estima con el volumen, el ancho de banda y una eficiencia realista.
- El coste total incluye la salida de datos, el servicio, las peticiones y el almacenamiento, no solo el precio por GB.

## 9. Preguntas de autoevaluación

1. Una empresa quiere trasladar 40 TB por una línea de 500 Mbps. Estima el tiempo de transferencia con una eficiencia del 80 %. ¿Recomendarías una transferencia en línea?

    ??? success "Solución"

        $T = \frac{40 \times 8 \times 10^{12}}{500 \times 10^{6} \times 0{,}8} = 8 \times 10^{5}\ \text{s} \approx 9{,}3\ \text{días}$. Supera el umbral orientativo de una semana y ocuparía la línea durante todo ese tiempo, por lo que habría que valorar alternativas: ampliar temporalmente el ancho de banda, transferir primero solo los datos activos o una carga física inicial (por ejemplo, con AWS Data Transfer Terminal) seguida de una sincronización incremental en línea.

2. ¿Qué estrategia de las 7R aplicarías a un servidor MySQL que se quiere trasladar a Amazon RDS sin modificar la aplicación?

    ??? success "Solución"

        **Replatform**: la base de datos pasa a un servicio gestionado (Amazon RDS) con el mismo motor, sin cambiar la aplicación. Si solo se trasladase el servidor tal cual a una instancia EC2, sería **Rehost**.

3. Clasifica estos casos según las 7R: (a) un servidor de ficheros de una sede que cierra y cuyos documentos deben conservarse cinco años; (b) un programa de nóminas instalado en un servidor propio que se sustituye por un servicio de nóminas en la nube; (c) un bucket S3 que debe pasar de la cuenta de pruebas a la de producción; (d) una aplicación web que se lleva a EC2 sin cambios porque el contrato del centro de datos termina en dos meses.

    ??? success "Solución"

        (a) **Retire**: la aplicación desaparece y los documentos se archivan, por ejemplo en S3 Glacier Deep Archive con una regla de ciclo de vida de cinco años. (b) **Repurchase**: se sustituye por un producto SaaS, y los datos de nóminas hay que exportarlos y adaptarlos a su modelo. (c) **Relocate**: el recurso ya está en AWS y solo cambia de cuenta, por ejemplo con replicación de S3 entre cuentas. (d) **Rehost**: se traslada tal cual porque el plazo no permite cambios; la modernización puede hacerse después.

4. ¿Por qué la entrada de datos a AWS es gratuita, pero no siempre lo es la migración completa?

    ??? success "Solución"

        Porque la entrada es solo uno de los componentes. Una migración completa paga también el servicio de transferencia (DataSync, Transfer Family, DMS), las peticiones sobre el destino, el almacenamiento de los datos migrados, el tráfico entre zonas o regiones y, en su caso, la salida de datos y los costes fijos por tiempo, como un servidor de Transfer Family.

---

## Referencias

- AWS. *Migration strategies* (AWS Prescriptive Guidance). <https://docs.aws.amazon.com/prescriptive-guidance/latest/large-migration-guide/migration-strategies.html>
- AWS. Acerca de las estrategias de migración (AWS Prescriptive Guidance). Español. <https://docs.aws.amazon.com/es_es/prescriptive-guidance/latest/large-migration-guide/migration-strategies.html>
- AWS. *AWS DataSync pricing*. <https://aws.amazon.com/datasync/pricing/>
- AWS. *AWS Transfer Family pricing*. <https://aws.amazon.com/aws-transfer-family/pricing/>
- AWS. *AWS Pricing Calculator*. <https://calculator.aws>
