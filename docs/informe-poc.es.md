# Golden Path Java en EKS · Documento de referencia y guía de formación

> Estado a 8 de diciembre de 2026. Versión en francés: [rapport-poc.fr.md](rapport-poc.fr.md).
> Resumen rápido en inglés: [README](../README.md). Runbooks: [slo-burn](runbooks/slo-burn.md) ·
> [consumer-lag](runbooks/consumer-lag.md).

Este documento explica **todo** el repositorio: qué hace cada fichero, por qué se hizo así, cómo
comprobarlo con tus propios ojos y qué ejercicios hacer para aprenderlo. Está pensado para leerse con el
código abierto al lado.

## Índice

0. [Cómo estudiar con este documento](#0-cómo-estudiar-con-este-documento)
1. [Qué es esto y para qué sirve](#1-qué-es-esto-y-para-qué-sirve)
2. [Conceptos para principiantes](#2-conceptos-para-principiantes)
3. [Arquitectura](#3-arquitectura)
4. [Estructura del repositorio, fichero a fichero](#4-estructura-del-repositorio-fichero-a-fichero)
5. [Puesta en marcha paso a paso](#5-puesta-en-marcha-paso-a-paso)
6. [El Makefile por dentro](#6-el-makefile-por-dentro)
7. [Infraestructura: Floci y Terraform](#7-infraestructura-floci-y-terraform)
8. [Identidad y permisos (IAM)](#8-identidad-y-permisos-iam)
9. [El chart Helm `java-service`](#9-el-chart-helm-java-service)
10. [Las aplicaciones de ejemplo](#10-las-aplicaciones-de-ejemplo)
11. [Observabilidad](#11-observabilidad)
12. [SLOs, alertas y lag](#12-slos-alertas-y-lag)
13. [Parametrización completa](#13-parametrización-completa)
14. [Pruebas](#14-pruebas)
15. [Ejercicios prácticos](#15-ejercicios-prácticos)
16. [Preguntas de autoevaluación](#16-preguntas-de-autoevaluación)
17. [Problemas encontrados y soluciones](#17-problemas-encontrados-y-soluciones)
18. [Limitaciones](#18-limitaciones)
19. [Cómo evolucionar la plataforma](#19-cómo-evolucionar-la-plataforma)
20. [Resolución de problemas](#20-resolución-de-problemas)
21. [Versiones](#21-versiones)

---

## 0. Cómo estudiar con este documento

### 0.1 Ruta de aprendizaje recomendada

Cada etapa se apoya en la anterior. No hace falta terminar una para mirar la siguiente, pero el orden
evita encontrarse términos sin explicar.

| Etapa | Lee | Haz | Sabrás |
|---|---|---|---|
| 1. Visión general | §1, §2, §3 | dibuja de memoria el diagrama de §3.1 | qué piezas hay y cómo se hablan |
| 2. Arrancar | §5, §6 | `make up` y sigue cada paso con las verificaciones | levantar y destruir el entorno |
| 3. Infraestructura | §7 | ejercicios 1 y 2 (§15) | qué crea Terraform y cómo llegan los datos a Kubernetes |
| 4. Seguridad | §8 | ejercicio 3 | cómo se entra en RDS sin contraseña |
| 5. Despliegue | §9, §10 | ejercicios 4, 5 y 6 | qué genera el chart y cómo se inyecta el agente |
| 6. Telemetría | §11 | ejercicios 7, 8 y 9 | seguir una petición en trazas, métricas y logs |
| 7. Fiabilidad | §12 | ejercicios 10 y 11 | leer un SLO, calcular un burn rate y provocar una alerta |
| 8. Calidad | §14 | ejercicio 12 | qué prueba cada test y cómo añadir uno |
| 9. Repaso | §16 | responde sin mirar | detectar lo que aún no dominas |

### 0.2 Convenciones

- `make <objetivo>` se ejecuta desde la raíz del repositorio.
- `<release>` es el nombre de la instalación Helm (`orders-service` o `shipping-service`); `<namespace>`
  es `orders` o `shipping`.
- El nombre de los objetos Kubernetes de un servicio es `<release>-java-service` (ver §9.2): por ejemplo
  `deploy/orders-service-java-service`.
- Un bloque «**Compruébalo**» contiene un comando que puedes ejecutar con el entorno levantado para ver
  con tus propios ojos lo que se acaba de explicar.

---

## 1. Qué es esto y para qué sirve

Un **Golden Path** («camino pavimentado») es una forma recomendada y ya preparada de poner un servicio en
producción. El equipo de plataforma resuelve una vez lo que todos los equipos necesitan (despliegue, seguridad,
observabilidad, alertas) y cada equipo de desarrollo solo escribe su código y un fichero de pocas líneas.

La idea no es prohibir otros caminos, sino que el camino recomendado sea **el más cómodo**: si un equipo lo
sigue, obtiene sin esfuerzo seguridad, trazas, dashboard y alertas. Si se sale, tendrá que construir todo eso
por su cuenta.

Esta PoC (prueba de concepto) lo hace para microservicios **Java / Spring Boot** que usan:

- una base de datos **Amazon RDS PostgreSQL**;
- un bus de mensajes **Amazon MSK** (Apache Kafka gestionado por AWS);
- el orquestador **Amazon EKS** (Kubernetes gestionado por AWS).

Todo se ejecuta en un portátil Linux (Fedora, 32 GB): **Floci** imita AWS y **minikube** imita EKS. No hace
falta cuenta de AWS ni se genera ningún coste.

Se tomó como referencia el proyecto `java-aks-golden-path` (la misma idea sobre Azure): estructura de carpetas,
`Makefile`, stack de observabilidad, dashboard RED y los cuatro SLOs.

### 1.1 Qué obtiene un equipo sin hacer nada

| Capacidad | Cómo | Dónde se ve |
|---|---|---|
| Trazas, métricas y logs | un agente se inyecta al arrancar el pod; el código no cambia | Grafana → Explore |
| Una traza que cruza servicios y Kafka | el agente propaga el contexto en las cabeceras Kafka (`traceparent`) | Tempo |
| Dashboard de peticiones, errores y duración | un dashboard genérico que lista todos los servicios | Grafana → Golden Path |
| 4 SLOs con alertas | reglas Prometheus genéricas: toda serie con el formato esperado entra | Prometheus → Alerts |
| Alerta de consumidor parado | el lag se mide en el broker, no en el consumidor | Alertmanager |
| Configuración segura | un esquema JSON rechaza los errores antes de desplegar | `helm install` falla |
| Credenciales fuera del código | Secrets en local; roles IAM en EKS | `kubectl get secret` |
| Contenedor endurecido | no root, sistema de ficheros de solo lectura, sin capacidades Linux | `kubectl get pod -o yaml` |

### 1.2 Qué hace el equipo de desarrollo y qué hace la plataforma

```mermaid
flowchart LR
  subgraph dev["Equipo de desarrollo"]
    code["Código Spring Boot<br/>(sin telemetría)"]
    df["Dockerfile"]
    vals["values.yaml<br/>(~10 líneas)"]
  end
  subgraph plat["Equipo de plataforma"]
    chart["chart java-service<br/>+ esquema"]
    tf["Terraform<br/>(RDS, MSK, IAM)"]
    obs["Observabilidad<br/>+ SLOs + dashboard"]
  end
  code --> df
  df --> img["imagen"]
  img --> chart
  vals --> chart
  tf --> chart
  chart --> pod["pod con agente,<br/>credenciales y sondas"]
  pod --> obs
```

### 1.3 Qué se ha probado y qué no

- **Probado de verdad:** todo el entorno local, de extremo a extremo (13 comprobaciones de `make smoke`,
  8 de `make iam-test` y los tres simulacros de incidente).
- **Solo simulado:** el modo AWS real (`target = "aws"`). Se valida con un proveedor ficticio de Terraform
  (`terraform test`) y renderizando el chart en los modos EKS. **Nunca se ha ejecutado contra una cuenta de AWS.**

---

## 2. Conceptos para principiantes

Si un término de este documento no te suena, está aquí. Están agrupados por tema.

### 2.1 Contenedores y Kubernetes

| Término | Explicación sencilla |
|---|---|
| Imagen | plantilla de solo lectura con un programa y todo lo que necesita (sistema base, JVM, `.jar`) |
| Contenedor | una imagen en ejecución, aislada del resto del sistema (Docker lo ejecuta) |
| Docker Compose | herramienta para arrancar varios contenedores descritos en un YAML (`compose.yaml`) |
| Kubernetes | sistema que arranca, vigila y reinicia contenedores en un grupo de máquinas |
| minikube | un Kubernetes de una sola máquina para desarrollo; aquí hace de EKS |
| Perfil de minikube | un clúster minikube con nombre; puede haber varios en la misma máquina |
| Nodo | máquina (real o virtual) donde corren los pods |
| Pod | la unidad de Kubernetes: uno o varios contenedores que comparten red y volúmenes |
| initContainer | contenedor que se ejecuta y termina **antes** de que arranque la aplicación |
| Deployment | objeto que mantiene N copias idénticas de un pod y gestiona las actualizaciones |
| ReplicaSet | lo que crea un Deployment por cada versión; `revisionHistoryLimit` dice cuántos se guardan |
| Service | nombre DNS estable y balanceador interno delante de los pods (`<svc>.<ns>.svc.cluster.local`) |
| Namespace | carpeta lógica dentro del clúster para separar cosas |
| Secret | objeto de Kubernetes para guardar datos sensibles (codificados en base64, no cifrados por defecto) |
| ConfigMap | como un Secret pero para datos no sensibles; aquí lleva el dashboard de Grafana |
| ServiceAccount | la identidad de un pod dentro de Kubernetes |
| Downward API | forma de que un pod lea sus propios datos (nombre, namespace, nodo) como variables de entorno |
| Sonda (probe) | petición periódica de Kubernetes al contenedor: *startup* (¿ha arrancado?), *liveness* (¿sigue vivo?), *readiness* (¿puede recibir tráfico?) |
| `emptyDir` | volumen vacío que vive lo que vive el pod |
| `securityContext` | restricciones de seguridad del pod o del contenedor (usuario, capacidades, etc.) |
| `port-forward` | túnel temporal de un puerto de tu máquina a un Service o pod del clúster |
| Contexto de `kubectl` | a qué clúster habla `kubectl`; minikube crea uno con el nombre del perfil |

### 2.2 Helm

| Término | Explicación sencilla |
|---|---|
| Helm | gestor de paquetes de Kubernetes |
| Chart | plantilla parametrizable de manifiestos Kubernetes |
| Release | una instalación concreta de un chart, con nombre (`orders-service`) |
| Values | los parámetros del chart; `values.yaml` tiene los valores por defecto y `-f fichero` los sobrescribe |
| `values.schema.json` | esquema JSON que Helm comprueba **antes** de renderizar; si falla, no se instala nada |
| Plantilla / `_helpers.tpl` | ficheros con sintaxis Go template (`{{ ... }}`); los helpers son funciones reutilizables |
| `helm template` | renderiza el chart a YAML sin tocar el clúster (útil para aprender y para pruebas) |
| `helm upgrade --install` | instala si no existe, actualiza si existe: idempotente |
| `NOTES.txt` | texto que Helm imprime al terminar la instalación |

### 2.3 Infraestructura y AWS

| Término | Explicación sencilla |
|---|---|
| Terraform | describe la infraestructura en ficheros `.tf` y la crea, modifica o borra |
| Proveedor (provider) | plugin de Terraform para hablar con una API (aquí `aws` y `random`) |
| Estado de Terraform | fichero (`terraform.tfstate`) donde Terraform anota lo que ha creado |
| Workspace | estado independiente dentro del mismo directorio (`default` local, `aws` real) |
| `terraform_data` + `local-exec` | recurso que ejecuta un comando de shell; aquí, `rpk` y `psql` |
| Emulador | programa que se comporta como un servicio en la nube, pero en local |
| Floci | emulador de AWS que, para RDS y MSK, arranca contenedores reales (PostgreSQL, Redpanda) |
| VPC / subred | red privada en AWS / trozo de esa red en una zona de disponibilidad |
| Security group | cortafuegos de AWS asociado a recursos |
| RDS | base de datos gestionada por AWS |
| MSK | Kafka gestionado por AWS |
| Redpanda | broker compatible con el protocolo de Kafka; aquí hace de MSK |
| ARN | identificador único de un recurso AWS: `arn:aws:<servicio>:<región>:<cuenta>:<recurso>` |
| IAM | el sistema de permisos de AWS: usuarios, roles y políticas |
| Usuario IAM | identidad con claves de acceso de larga duración |
| Rol IAM | identidad sin claves propias; quien lo «asume» recibe credenciales temporales |
| Política de confianza | dice **quién** puede asumir un rol |
| Política de permisos | dice **qué** puede hacer quien tiene el rol |
| STS | servicio de AWS que entrega credenciales temporales |
| IRSA | *IAM Roles for Service Accounts*: el pod cambia un token OIDC de su ServiceAccount por credenciales del rol |
| Pod Identity | sistema más reciente de EKS: una «asociación» une ServiceAccount y rol; un agente del nodo entrega las credenciales |
| OIDC | estándar de identidad; el clúster EKS firma tokens que AWS puede verificar |
| Autenticación IAM en RDS | en vez de contraseña, el cliente envía un token firmado con SigV4 válido 15 minutos |
| SigV4 | algoritmo con el que AWS firma peticiones a partir de las claves |
| Secrets Manager | servicio de AWS que guarda secretos; RDS puede guardar ahí la contraseña de administrador |

### 2.4 Kafka

| Término | Explicación sencilla |
|---|---|
| Kafka | registro de mensajes distribuido; los mensajes se guardan y se leen en orden |
| Broker | servidor de Kafka |
| Bootstrap servers | lista de brokers a la que el cliente se conecta primero para descubrir el resto |
| Dirección anunciada | la dirección que el broker **dice** a los clientes que usen; debe ser alcanzable por ellos |
| Topic | canal con nombre donde se publican mensajes |
| Partición | trozo de un topic; el paralelismo máximo de un grupo de consumidores es el número de particiones |
| Productor / consumidor | quien envía / quien lee mensajes |
| Grupo de consumidores | conjunto de consumidores que se reparten las particiones; Kafka guarda su posición |
| Offset | posición de un mensaje en una partición; el *offset confirmado* es hasta dónde ha leído el grupo |
| Lag | mensajes que esperan ser leídos: último offset del topic − offset confirmado del grupo |
| Cabeceras (headers) | metadatos de un mensaje; el agente OTel escribe ahí el contexto de traza |
| `auto-offset-reset=earliest` | un grupo nuevo empieza a leer desde el principio del topic |
| DLT | *Dead Letter Topic*: topic donde se dejan los mensajes que no se pudieron procesar |
| `rpk` | la CLI de Redpanda |

### 2.5 Observabilidad

| Término | Explicación sencilla |
|---|---|
| Telemetría | datos que un programa emite sobre sí mismo: trazas, métricas y logs |
| OpenTelemetry (OTel) | estándar abierto para emitir telemetría |
| Agente Java de OTel | `.jar` que, con `-javaagent`, modifica el bytecode al cargarlo para medir HTTP, JDBC, Kafka, etc. |
| OTLP | el protocolo de OpenTelemetry (puertos 4317 gRPC y 4318 HTTP) |
| Colector OTel | servicio que recibe, transforma y reenvía telemetría (*receivers → processors → exporters*) |
| Traza / span | el recorrido de una petición; cada paso es un *span* con inicio, duración y estado |
| Contexto de traza | `trace_id` + `span_id` que viajan entre servicios (cabecera W3C `traceparent`) |
| Tipo de span (*kind*) | `SERVER`, `CLIENT`, `PRODUCER`, `CONSUMER` o `INTERNAL` |
| Atributos de recurso | etiquetas que describen quién emite (`service.name`, `k8s.pod.name`...) |
| Muestreo (*sampling*) | guardar solo una fracción de las trazas; aquí se guardan todas (100 %) |
| Métrica | número a lo largo del tiempo |
| Contador / histograma | métrica que solo crece / métrica que reparte valores en cubos (*buckets*) |
| Bucket `le="0.5"` | cuántas observaciones fueron **menores o iguales** a 0,5 s |
| Exemplar | un `trace_id` pegado a un punto de una métrica: permite saltar de la gráfica a la traza |
| Log | línea de texto que escribe la aplicación |
| Prometheus | base de datos de métricas y motor de reglas y alertas |
| PromQL | lenguaje de consultas de Prometheus |
| `rate(x[5m])` | velocidad media de crecimiento de un contador en los últimos 5 minutos, por segundo |
| Regla de grabación | consulta que Prometheus calcula periódicamente y guarda como nueva serie |
| Regla de alerta | consulta que, si devuelve resultados (durante `for`), dispara una alerta |
| Alertmanager | recibe alertas de Prometheus, las agrupa y las envía a quien corresponda |
| Tempo | base de datos de trazas; consultas en TraceQL |
| Span metrics | métricas que Tempo calcula a partir de los spans (llamadas, errores, duración) |
| Loki | base de datos de logs; consultas en LogQL |
| Metadatos estructurados | pares clave-valor de una línea de log en Loki que no son etiquetas (aquí `trace_id`) |
| Grafana | interfaz para ver y cruzar métricas, trazas y logs |
| LGTM | **L**oki (logs), **G**rafana (pantallas), **T**empo (trazas), y métricas (aquí Prometheus en lugar de Mimir) |
| RED | **R**ate (tráfico), **E**rrors (errores), **D**uration (duración): las tres gráficas básicas de un servicio |

### 2.6 Fiabilidad (SRE)

| Término | Explicación sencilla |
|---|---|
| SLI | indicador: proporción de eventos buenos (p. ej. peticiones sin 5xx / todas las peticiones) |
| SLO | objetivo para ese indicador en un periodo (p. ej. 99,5 % en 30 días) |
| Presupuesto de error | lo que el SLO permite fallar: `1 − objetivo` (0,5 % de los eventos) |
| Burn rate | velocidad a la que se gasta ese presupuesto; 1 = se agota justo en 30 días |
| Ventana larga / corta | periodos sobre los que se calcula el burn rate; la alerta exige las dos |
| Página (*page*) | alerta que despierta a la persona de guardia: actuar ya |
| Ticket | alerta que no despierta a nadie: corregir esta semana |
| Runbook | procedimiento escrito para responder a una alerta |
| Silencio | regla temporal de Alertmanager que calla alertas durante un mantenimiento |
| Simulacro (*drill*) | incidente provocado a propósito para comprobar que las alertas funcionan |

---

## 3. Arquitectura

### 3.1 Vista general (local)

```mermaid
flowchart TB
  subgraph host["Tu máquina"]
    tf["Terraform"]
    subgraph docker["Docker, red golden-path-eks"]
      floci["Floci<br/>API de AWS :4566"]
      pg[("PostgreSQL<br/>proxy RDS :7001")]
      kafka[["Redpanda = MSK<br/>:9300"]]
    end
    subgraph mk["minikube, perfil golden-path-eks"]
      subgraph ns1["namespace orders"]
        orders["orders-service"]
      end
      subgraph ns2["namespace shipping"]
        ship["shipping-service"]
      end
      subgraph obs["namespace observability"]
        col["OTel Collector"]
        lag["kafka-lag-collector"]
        tempo["Tempo"]
        prom["Prometheus"]
        loki["Loki"]
        graf["Grafana"]
        am["Alertmanager"]
      end
    end
  end
  tf --> floci
  floci --> pg
  floci --> kafka
  orders -- "SQL con token IAM" --> pg
  orders -- produce --> kafka
  kafka -- consume --> ship
  lag -- "lee offsets" --> kafka
  orders -- OTLP --> col
  ship -- OTLP --> col
  col --> tempo
  col --> prom
  col --> loki
  tempo -- "métricas de spans" --> prom
  lag -- OTLP --> prom
  prom --> am
  graf --> prom
  graf --> tempo
  graf --> loki
```

### 3.2 Redes: quién llega a quién y por qué

Hay **dos mundos de red** distintos y el truco de la PoC es conectarlos:

| Red | Quién vive ahí | Cómo se nombran |
|---|---|---|
| Red Docker `golden-path-eks` | Floci, PostgreSQL, Redpanda | por nombre de contenedor |
| Red interna de minikube | todos los pods | DNS de Kubernetes (`svc.cluster.local`) |
| Tu máquina (anfitrión) | Terraform, `kubectl`, puertos publicados | `localhost` |

- Los **pods** no ven la red Docker. Llegan a la máquina anfitriona con el nombre especial
  `host.minikube.internal`, que minikube resuelve a la IP del anfitrión. Por eso RDS (puertos `7001-7010`) y
  Redpanda (`9300`) se publican en el anfitrión y se **anuncian** con ese nombre.
- **Terraform** corre en tu máquina y habla con Floci por `localhost:4566`. Ese puerto se publica solo en
  `127.0.0.1`: ningún otro equipo de la red puede llamar a la API de AWS emulada.
- Terraform también usa `docker exec` para entrar en los contenedores de PostgreSQL y Redpanda (crear el
  usuario de base de datos y el topic), así que no necesita red hacia ellos.

**Compruébalo:**

```bash
docker network inspect golden-path-eks --format '{{range .Containers}}{{.Name}} {{end}}'
minikube -p golden-path-eks ssh -- grep host.minikube.internal /etc/hosts
```

### 3.3 Recorrido de una petición

```mermaid
sequenceDiagram
  participant U as Usuario
  participant O as orders-service
  participant DB as RDS PostgreSQL
  participant K as MSK
  participant S as shipping-service
  U->>O: GET /order
  O->>DB: SELECT now()::text
  O->>K: envía "order <hora>" al topic orders
  K-->>O: confirmación (ack)
  O-->>U: ok <hora>
  K->>S: entrega el mensaje
  S->>S: log "order shipped"
```

Todo ese recorrido aparece como **una sola traza** en Tempo, sin código de trazas en ninguna aplicación.

### 3.4 Cómo se convierte eso en una sola traza

Es la pieza más «mágica» de la PoC, así que conviene entenderla paso a paso. El agente Java de OpenTelemetry
instrumenta Spring MVC, JDBC y el cliente de Kafka:

```mermaid
sequenceDiagram
  participant U as curl
  participant O as orders-service (agente)
  participant K as Kafka
  participant S as shipping-service (agente)
  U->>O: GET /order (sin traceparent)
  Note over O: span SERVER "GET /order"<br/>nuevo trace_id = T
  O->>O: span CLIENT "SELECT orders" (JDBC), padre = GET /order
  O->>K: span PRODUCER "orders publish"<br/>cabecera Kafka traceparent = 00-T-<span>-01
  K->>S: mensaje con su cabecera traceparent
  Note over S: el agente lee la cabecera:<br/>span CONSUMER "orders process"<br/>mismo trace_id = T
  S->>S: log "order shipped" con trace_id = T
```

1. La petición HTTP llega sin contexto: el agente crea un `trace_id` nuevo y el span `GET /order`.
2. Cada llamada JDBC crea un span hijo (la consulta SQL).
3. Al enviar a Kafka, el agente crea un span *producer* y **escribe la cabecera `traceparent`** en el mensaje.
4. En `shipping-service`, el agente intercepta el listener, **lee esa cabecera** y crea el span *consumer*
   `process` como hijo del span *producer*: mismo `trace_id`.
5. Los logs que se escriben dentro de un span llevan `trace_id` y `span_id`, así que Grafana puede saltar de la
   traza a sus logs.

Si el listener lanza una excepción, el agente marca el span `process` con estado `ERROR`. Eso es lo que cuenta
el SLO `events-availability` (§12).

**Compruébalo** (ver un mensaje con sus cabeceras):

```bash
broker=$(docker ps --format '{{.Names}}' --filter name=floci-aws-msk | head -1)
docker exec "$broker" rpk topic consume orders --num 1 --offset end   # luego haz una petición a /order
```

En la salida JSON busca `headers` y dentro la clave `traceparent`.

### 3.5 Decisiones de diseño

| Decisión | Alternativa | Motivo |
|---|---|---|
| MSK (Kafka) | Kinesis | el agente OTel propaga la traza en cabeceras Kafka; con Kinesis no hay un equivalente automático (criterio de diseño, no se hizo prueba comparativa) |
| Agente por initContainer | agente dentro de la imagen | la plataforma actualiza el agente sin reconstruir las aplicaciones |
| `JAVA_TOOL_OPTIONS` | cambiar el `ENTRYPOINT` de la imagen | la JVM lee la variable sola: sirve para cualquier imagen Java |
| Un único colector OTLP | cada app envía a cada backend | cambiar un backend no afecta a los equipos |
| Prometheus con receptor OTLP | exportador Prometheus en cada pod + *scrape* | sin configuración por servicio, y las métricas llegan con los atributos de recurso |
| Métricas de consumidores desde spans (Tempo) | métricas del cliente Kafka | el span `process` lleva el estado de error real del listener |
| Colector de lag separado | añadirlo al colector principal | un problema con el broker no puede cortar la telemetría |
| Lag medido en el broker | métricas del propio consumidor | un consumidor parado no emite métricas |
| Esquema que rechaza claves desconocidas | ignorarlas | una errata debe fallar el despliegue |
| SLOs generados por un script | reglas escritas a mano | 4 SLOs × 7 ventanas × 2 reglas = 56 reglas: escribirlas a mano invita a errores |
| IAM local con usuarios IAM | contraseña de la base | se prueba la **misma política** que en EKS |

---

## 4. Estructura del repositorio, fichero a fichero

```text
.
├── Makefile                          # un objetivo por paso (§6)
├── README.md                         # resumen en inglés
├── LICENSE                           # MIT
├── .gitignore                        # excluye estado de Terraform, .tfvars, target/, .idea/
├── .gitattributes                    # marca carpetas como "vendored" para las estadísticas de GitHub
├── .github/workflows/ci.yml          # integración continua (§14.4)
├── infra/
│   ├── floci/compose.yaml            # el emulador de AWS (§7.1)
│   └── terraform/
│       ├── infra-floci-aws.tf        # MSK, RDS, IAM, red; local y AWS (§7.2)
│       ├── create-k8s-secrets.sh     # salidas de Terraform → Secrets (§7.4)
│       ├── .terraform.lock.hcl       # versiones exactas de los proveedores
│       └── tests/eks_identity.tftest.hcl   # pruebas del modo AWS (§14.1)
├── charts/java-service/
│   ├── Chart.yaml                    # nombre y versión del chart
│   ├── values.yaml                   # valores por defecto, comentados (§13.3)
│   ├── values.schema.json            # guardrails (§9.7)
│   ├── templates/
│   │   ├── _helpers.tpl              # nombres, etiquetas, JAVA_TOOL_OPTIONS, atributos OTel
│   │   ├── deployment.yaml           # el pod: agente, variables, sondas, seguridad
│   │   ├── service.yaml              # Service ClusterIP
│   │   ├── serviceaccount.yaml       # solo en modos EKS
│   │   └── NOTES.txt                 # mensaje tras instalar
│   └── examples/                     # LO ÚNICO que escribe un equipo
│       ├── orders-service-local.yaml
│       └── shipping-service-local.yaml
├── examples/                         # dos aplicaciones de muestra (§10)
│   ├── orders-service/               # pom.xml, Dockerfile, App.java
│   └── shipping-service/             # ídem + application.properties
├── platform/observability/
│   ├── install.sh                    # instala todo el stack (§11.2)
│   ├── *-values.yaml                 # configuración de cada componente
│   ├── prometheus-slo-values.yaml    # GENERADO por slo/generate.py
│   ├── dashboards/java-service-red.json   # dashboard RED como código
│   └── slo/
│       ├── generate.py               # define los SLOs y genera las reglas (§12.6)
│       ├── rules.yaml                # GENERADO: reglas en formato Prometheus
│       └── rules.test.yaml           # pruebas unitarias de las reglas
├── scripts/
│   ├── smoke-test.sh                 # 13 comprobaciones de extremo a extremo
│   ├── test-iam.sh                   # 8 comprobaciones de permisos
│   ├── test-chart.sh                 # pruebas estáticas del chart
│   └── slo-drill.sh                  # simulacros de incidente
└── docs/
    ├── informe-poc.es.md             # este documento
    ├── rapport-poc.fr.md             # versión en francés
    └── runbooks/                     # qué hacer cuando salta una alerta
```

| Ruta | Responsable | Cuándo se toca |
|---|---|---|
| `charts/java-service/examples/*.yaml` | **equipo del servicio** | al crear o cambiar un servicio |
| `examples/` | equipo del servicio (aquí, muestra) | al cambiar el código |
| todo lo demás | plataforma | al cambiar la plataforma para todos |

`.gitignore` excluye el estado de Terraform porque **contiene secretos** (contraseña del administrador y claves
IAM del emulador). `.terraform.lock.hcl` sí se versiona: fija el hash exacto de los proveedores para que todos
usen el mismo binario.

---

## 5. Puesta en marcha paso a paso

### 5.0 Requisitos

Se necesitan `docker` (con `docker compose`), `minikube`, `kubectl`, `helm` (3 o 4), `terraform` (1.7 o superior),
`curl`, `jq`, `make` y `python3`.

En Fedora:

```bash
sudo dnf install helm jq make
sudo dnf install dnf-plugins-core
sudo dnf config-manager addrepo --from-repofile=https://rpm.releases.hashicorp.com/fedora/hashicorp.repo
sudo dnf install terraform
```

| Recurso | Necesario | Por qué |
|---|---|---|
| Puerto `4566` | libre | API de Floci |
| Puertos `7001-7010` | libres | rango del proxy de RDS de Floci (aquí la instancia usa el 7001) |
| Puerto `9300` | libre | Kafka (Redpanda) para los pods |
| CPU / RAM | 6 CPU y 8 GB para minikube | el stack de observabilidad es lo que más consume |
| Internet | la primera vez | se descargan imágenes, charts y dependencias Maven |

**Compruébalo:** `make tools` no debe imprimir ningún `missing`. Para ver si un puerto está ocupado:
`ss -ltnp | grep -E ':(4566|700[1-9]|7010|9300) '`.

### 5.1 Todo de una vez

```bash
make up     # crea todo y ejecuta las comprobaciones (la primera vez tarda más: descargas)
make down   # borra todo
```

`make up` ejecuta en orden `tools cluster aws observability app smoke iam-test`. Se puede repetir tras un
fallo: cada paso es idempotente (lo que ya existe no se vuelve a crear).

```mermaid
flowchart LR
  tools --> cluster --> aws --> observability --> app --> smoke --> iam["iam-test"]
```

### 5.2 Paso 1: el clúster

```bash
make cluster
```

**Qué pasa por dentro:** si el perfil `golden-path-eks` ya está en marcha, solo cambia el contexto de `kubectl`
(volver a ejecutar `minikube start` reiniciaría todos los pods). Si no, ejecuta
`minikube start -p golden-path-eks --cpus 6 --memory 8g`.

**Compruébalo:** `kubectl config current-context` devuelve `golden-path-eks` y `kubectl get nodes` muestra un
nodo `Ready`.

### 5.3 Pasos 2 y 3: «AWS» local

```bash
make aws
```

**Qué pasa por dentro:**

1. `docker compose -f infra/floci/compose.yaml up -d --wait` arranca Floci y espera a que esté listo.
2. `terraform init` descarga los proveedores `aws` y `random`.
3. `terraform apply` crea, en este orden aproximado: security group, clúster MSK (Floci arranca un contenedor
   Redpanda), instancia RDS (Floci arranca un PostgreSQL; tarda alrededor de un minuto), el topic `orders` con
   4 particiones (`rpk` dentro del contenedor), roles IAM, usuarios IAM locales con sus claves y políticas, y el
   usuario PostgreSQL `orders_service` con permiso `rds_iam`.

**Compruébalo:**

```bash
docker ps --format '{{.Names}}'            # golden-path-floci, floci-aws-rds-..., floci-aws-msk-...
terraform -chdir=infra/terraform output    # direcciones y roles (los valores sensibles salen ocultos)
terraform -chdir=infra/terraform state list   # todo lo que Terraform ha creado
```

### 5.4 Paso 4: observabilidad

```bash
make observability
```

**Qué pasa por dentro:**

1. Crea el Secret `kafka-lag-collector-msk` en el namespace `observability` con la dirección del broker.
2. `install.sh` añade cuatro repositorios Helm e instala, con versiones fijas: Prometheus (+ Alertmanager y
   kube-state-metrics), Loki, Tempo, el ConfigMap del dashboard, Grafana, el colector OTel y el colector de lag.
3. Espera a que todos los Deployments y StatefulSets terminen de desplegarse y a que todos los pods estén `Ready`
   (hasta 10 minutos cada espera).

**Compruébalo:** `kubectl -n observability get pods`: todos `Running` y `READY` completo.
`helm -n observability list` muestra los seis releases.

### 5.5 Pasos 5 y 6: las aplicaciones

```bash
make app
```

**Qué pasa por dentro**, para cada servicio de la lista `SERVICES` del `Makefile`:

1. Lee `image.repository` e `image.tag` del fichero de valores del servicio (una sola fuente de verdad).
2. `minikube image build` construye la imagen **dentro** de minikube, así que no hace falta registro.
3. `create-k8s-secrets.sh` crea el namespace y los Secrets que ese servicio necesita (y nada más).
4. `helm upgrade --install` despliega el chart con su fichero de valores.

**Compruébalo:**

```bash
kubectl get pods -A -l app.kubernetes.io/part-of=golden-path-java   # los pods de los dos servicios
kubectl -n orders get pod -l app.kubernetes.io/instance=orders-service \
  -o jsonpath='{.items[0].spec.initContainers[0].name}{"\n"}'   # otel-agent
helm -n orders get notes orders-service           # el mensaje de NOTES.txt
```

### 5.6 Paso 7: comprobar

```bash
make smoke      # 13 comprobaciones de extremo a extremo
make iam-test   # 8 comprobaciones de permisos
```

Cada línea debe empezar por `PASS`. Las comprobaciones de `smoke` se reintentan durante unos 2 minutos: los
datos tardan en llegar (el agente exporta métricas cada 30 s, Tempo agrupa trazas, etc.). El detalle de cada
comprobación está en §14.2.

### 5.7 Mirar los datos

```bash
kubectl -n observability port-forward svc/grafana 3000:80        # http://localhost:3000  admin/admin
kubectl -n orders port-forward svc/orders-service-java-service 8080:80
for i in $(seq 20); do curl -s http://localhost:8080/order; echo; done
```

(Los dos `port-forward` ocupan su terminal: usa terminales distintas.)

| Dónde en Grafana | Consulta | Qué se ve |
|---|---|---|
| Dashboards → Golden Path → Java service · RED | elegir el servicio | tráfico, errores, duración y lag |
| Explore → Tempo | `{resource.service.name="orders-service"}` | la traza con SQL y Kafka |
| Explore → Tempo | `{resource.service.name="orders-service"} >> {kind=consumer}` | trazas que llegaron al consumidor |
| Explore → Prometheus | `kafka_consumer_group_lag_sum` | mensajes esperando |
| Explore → Prometheus | `slo:sli_error:ratio_rate5m` | proporción de errores de cada SLO |
| Explore → Loki | `{service_name="shipping-service"}` | logs del consumidor |
| Explore → Loki | `{service_name="orders-service"} \| trace_id="<id>"` | logs de una traza concreta |

Otros puertos útiles:

```bash
kubectl -n observability port-forward svc/prometheus-server 9090:80            # http://localhost:9090
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093    # http://localhost:9093
```

### 5.8 Destruir

```bash
make down
```

Borra el clúster minikube, los contenedores que Floci creó, el propio Floci, **solo** los volúmenes Docker
cuyos identificadores aparecen en el estado de Terraform de este proyecto, y el estado. Detalle en §6.3.

---

## 6. El Makefile por dentro

El `Makefile` es la interfaz de todo el proyecto. Leerlo es la mejor forma de entender el orden de las cosas.

### 6.1 Cabecera

```make
SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help
```

- Cada receta se ejecuta con `bash -euo pipefail`: se detiene en el primer error (`-e`), falla si se usa una
  variable no definida (`-u`) y una tubería falla si falla cualquier comando de ella (`pipefail`).
- `make` sin argumentos muestra la ayuda.
- `make help` busca las líneas con `## ` y las formatea: por eso cada objetivo tiene un comentario `## ...`.

### 6.2 La lista de servicios

```make
SERVICES := orders-service:orders:rds-iam,msk \
            shipping-service:shipping:msk
```

Formato `<release>:<namespace>:<componentes>`. El productor va primero para que el topic tenga mensajes cuando
el consumidor arranca. Los componentes dicen qué Secrets crea `create-k8s-secrets.sh` (§7.4).

### 6.3 Objetivos

| Objetivo | Comandos clave | Detalles a notar |
|---|---|---|
| `tools` | `command -v` por herramienta y `docker compose version` | acumula los que faltan y sale con error al final |
| `cluster` | `minikube status` → `minikube start` o `kubectl config use-context` | evita reiniciar un clúster en marcha |
| `aws` | `compose up -d --wait`, `terraform init`, `terraform apply -auto-approve` | `-input=false` para que nunca pregunte |
| `observability` | Secret del colector de lag, `install.sh`, `rollout status`, `wait --for=condition=Ready` | el Secret debe existir antes de instalar el colector |
| `app` | `sed` para leer repo y tag, `minikube image build`, Secrets, `helm upgrade --install` | `IFS=: read` separa los tres campos de cada servicio |
| `smoke` | `scripts/smoke-test.sh` | |
| `iam-test` | `scripts/test-iam.sh` | |
| `test` | `test-chart.sh`, `terraform init -backend=false` + `terraform test`, `generate.py --check`, `promtool test rules` | no necesita clúster; `:Z` en el volumen es para SELinux |
| `slo-drill` | `scripts/slo-drill.sh $(MODE)` | `$(or $(MODE),http)`: `http` por defecto |
| `down` | ver abajo | los `-` delante de un comando ignoran su error |

`make down` en detalle:

1. `minikube delete -p golden-path-eks`.
2. `docker ps -aq --filter network=golden-path-eks | xargs -r docker rm -f -v`: borra los contenedores que Floci
   creó (PostgreSQL, Redpanda) y sus volúmenes anónimos. `xargs -r` no hace nada si la lista está vacía.
3. `docker compose down`: para y borra Floci.
4. Busca en `terraform.tfstate*` los identificadores `floci-aws-msk-<hex>` y `db-<24 caracteres>` y borra
   **solo** los volúmenes Docker con esos nombres: si tienes otros proyectos Floci en la máquina, no se tocan.
5. Borra el estado de Terraform, porque los recursos que describía ya no existen.

---

## 7. Infraestructura: Floci y Terraform

### 7.1 Floci (`infra/floci/compose.yaml`)

```yaml
services:
  floci:
    image: floci/floci:2.6.0
    ports:
      - "127.0.0.1:4566:4566"
      - "7001-7010:7001-7010"
```

| Ajuste | Para qué |
|---|---|
| `name: golden-path-eks` | nombre del proyecto Compose |
| `127.0.0.1:4566` | la API solo es accesible desde tu máquina |
| `7001-7010` | proxy de RDS, accesible desde los pods (todas las interfaces) |
| `FLOCI_SERVICES_DOCKER_NETWORK` | los contenedores que crea van a la red `golden-path-eks` |
| `FLOCI_SERVICES_IAM_ENFORCEMENT_ENABLED` | aplica las políticas IAM, incluido `rds-db:connect` |
| `FLOCI_SERVICES_RDS_ENDPOINT_HOST` | dirección que anuncia RDS; los tokens IAM quedan ligados a ella |
| `FLOCI_SERVICES_MSK_DEFAULT_IMAGE` | versión fija de Redpanda (`v26.3.1`) |
| `FLOCI_SERVICES_MSK_BOOTSTRAP_HOSTNAME` | dirección del broker que los pods pueden alcanzar |
| `/var/run/docker.sock` | Floci crea contenedores hablando con el Docker de tu máquina |
| `security_opt: label=disable` | necesario con SELinux (Fedora) para poder usar `docker.sock` |
| `networks.default.name` | crea la red con nombre fijo, la misma que usa Floci para sus contenedores |

La clave de acceso `test` (la que usa Terraform) siempre está permitida: es el «administrador» del emulador.

**¿Por qué importa `FLOCI_SERVICES_RDS_ENDPOINT_HOST`?** Un token IAM de RDS es una URL firmada que incluye
el nombre de host y el puerto. El servidor solo lo acepta si coincide con su propia dirección. Como los pods
se conectan a `host.minikube.internal`, el token se genera para ese nombre y RDS debe anunciarse con él.

**Importante:** Floci pierde RDS, MSK e IAM al reiniciarse (comprobado). Tras reiniciar Floci o el equipo:
`make down && make up`.

### 7.2 Terraform (`infra/terraform/infra-floci-aws.tf`)

Un único fichero para dos destinos, elegidos con la variable `target`. Está organizado en bloques:

| Bloque | Qué contiene |
|---|---|
| `terraform {}` | versión mínima 1.7, proveedores `aws ~> 6.0` y `random ~> 3.6` |
| Variables | cada una con descripción y, cuando tiene sentido, `validation` (fallar pronto) |
| `locals` | `is_emulator`, `is_aws`, `account_id`, etiquetas comunes |
| `provider "aws"` | en local: claves `test`, sin validar credenciales, todos los endpoints a Floci |
| Datos de red | en local usa la VPC por defecto de Floci y sus dos primeras subredes |
| Red | security group; en AWS, reglas de entrada 5432 y 9098 solo desde el SG de los pods |
| MSK | clúster, topic (local con `rpk`, AWS con `aws_msk_topic`) |
| RDS | contraseña aleatoria (local), instancia, usuario por servicio |
| IAM | rol por servicio, políticas, asociaciones Pod Identity o proveedor OIDC |
| IAM local | usuario IAM + clave + política idéntica a la del rol |
| Colector de lag | rol y política de solo lectura de offsets |
| Salidas | exactamente lo que consume el chart |

Diferencias por destino:

| Recurso | Local (`floci`) | AWS (`aws`) |
|---|---|---|
| Red | VPC por defecto de Floci | tu VPC y subredes privadas |
| Security group | creado | solo los pods acceden a 5432 y 9098 |
| MSK | 1 broker, sin autenticación | 1 broker por subred, TLS y solo IAM |
| Topic `orders` | creado con `rpk` dentro del contenedor | recurso `aws_msk_topic`, réplica `min(3, subredes)` |
| RDS | PostgreSQL 16, contraseña aleatoria del administrador | contraseña en Secrets Manager, cifrado, backups 7 días, protegido contra borrado, snapshot final |
| Usuario de BD por servicio | `docker exec psql` | `psql` desde dentro de la VPC |
| Rol IAM por servicio | creado | creado |
| Usuario IAM + clave por servicio | creado | **no existe** |
| Asociación Pod Identity o proveedor OIDC | no | sí |
| Rol del colector de lag | creado | creado |

#### Detalles que vale la pena leer en el código

**El topic en local.** El Redpanda de Floci no crea topics automáticamente. El recurso
`terraform_data.floci_topic` espera hasta 60 s (`30 × 2 s`) a que `rpk cluster health` diga `Healthy: true`, y
crea el topic solo si no existe. El nombre del contenedor sale de la primera dirección de `bootstrap_brokers`
(`<contenedor>:9092,...`). Si el contenedor se recrea:
`terraform apply -replace='terraform_data.floci_topic[0]'`.

**El usuario de base de datos.** Se llama como el servicio con `_` en vez de `-` (`orders_service`). El SQL:

```sql
DO $$ BEGIN CREATE ROLE orders_service LOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
GRANT rds_iam TO orders_service;          -- solo puede entrar con token IAM, nunca con contraseña
GRANT USAGE, CREATE ON SCHEMA public TO orders_service;
```

El bloque `DO ... EXCEPTION` hace que sea idempotente. El rol `rds_iam` es lo que obliga a usar token IAM.

**Los ARN de Kafka.** Los permisos de MSK se dan sobre ARN derivados del ARN del clúster:

```text
clúster: arn:aws:kafka:<región>:<cuenta>:cluster/golden-path/<uuid>
topic:   arn:aws:kafka:<región>:<cuenta>:topic/golden-path/<uuid>/orders
grupo:   arn:aws:kafka:<región>:<cuenta>:group/golden-path/<uuid>/shipping-service
```

Por eso el grupo de consumidores **debe** llamarse como el servicio: la política solo permite ese grupo.

**La dirección del broker para los pods.** Redpanda anuncia varias direcciones; la salida
`msk_bootstrap_servers` elige la que empieza por `host.minikube.internal:` (variable `data_plane_host`).

Salidas principales:

| Salida | Contenido | Quién la usa |
|---|---|---|
| `msk_bootstrap_servers` | `host.minikube.internal:9300` (local) o brokers IAM (AWS) | `create-k8s-secrets.sh` |
| `rds_jdbc_url`, `rds_username`, `rds_password` | conexión con contraseña de administrador (modo `secrets`) | `create-k8s-secrets.sh` |
| `rds_iam_jdbc_url` | URL JDBC con plugin IAM (local) | `create-k8s-secrets.sh`, `test-iam.sh` |
| `rds_iam_usernames` | `{"orders-service": "orders_service"}` | `create-k8s-secrets.sh` |
| `local_access_keys` (sensible) | clave de cada usuario IAM local | `create-k8s-secrets.sh`, `test-iam.sh` |
| `workload_role_arns`, `lag_monitor_role_arn` | ARN de los roles | información |
| `helm_values` (solo AWS) | valores del chart por servicio, sin secretos | `helm -f` |

El estado local (`terraform.tfstate`) contiene contraseñas y claves del emulador. Está en `.gitignore`.

### 7.3 La URL JDBC con IAM, parámetro a parámetro

```text
jdbc:aws-wrapper:postgresql://host.minikube.internal:7001/orders
  ?wrapperPlugins=iam
  &iamHost=host.minikube.internal
  &iamDefaultPort=7001
  &iamRegion=eu-west-1
  &sslmode=require
```

| Parte | Significado |
|---|---|
| `jdbc:aws-wrapper:postgresql` | usa el *AWS Advanced JDBC Wrapper*, que envuelve el driver de PostgreSQL |
| `wrapperPlugins=iam` | antes de cada conexión, genera un token IAM y lo usa como contraseña |
| `iamHost`, `iamDefaultPort` | para qué host y puerto se firma el token (deben coincidir con lo que anuncia RDS) |
| `iamRegion` | región con la que se firma |
| `sslmode=require` | la autenticación IAM exige TLS; cifra pero no verifica el certificado (ver §18) |

En AWS la URL es más corta: el host real de RDS ya es el correcto y la región se deduce.

### 7.4 Secrets (`create-k8s-secrets.sh`)

```bash
./infra/terraform/create-k8s-secrets.sh <release> <namespace> <componentes>
```

| Componente | Secret | Claves |
|---|---|---|
| `rds-iam` | `<release>-rds` y `<release>-aws` | `url`, `username` / `access-key-id`, `secret-access-key` |
| `rds` | `<release>-rds` | `url`, `username`, `password` (administrador; modo `secrets`) |
| `msk` | `<release>-msk` | `bootstrap-servers` |

Detalles de implementación:

- Crea el namespace si no existe.
- Usa `kubectl create secret ... --dry-run=client -o yaml | kubectl apply -f -`: el truco estándar para que
  crear un Secret sea idempotente (`create` falla si ya existe; `apply` lo actualiza).
- La función `out` **rechaza valores vacíos**: sin estado, `terraform output` no falla, simplemente no imprime
  nada, y se crearía un Secret vacío que haría fallar al pod mucho más tarde y de forma confusa.
- Cada servicio recibe solo lo que usa: `shipping-service` no tiene nada de la base de datos.

**Compruébalo:**

```bash
kubectl -n orders get secrets
kubectl -n orders get secret orders-service-rds -o jsonpath='{.data.url}' | base64 -d; echo
```

---

## 8. Identidad y permisos (IAM)

### 8.1 Los cuatro modos (`aws.identity.mode`)

| Modo | Dónde | Cómo se autentica | Secrets usados |
|---|---|---|---|
| `local-iam` | Floci | usuario IAM propio; entra a RDS con un token IAM, sin contraseña | `<release>-rds` (url, usuario), `<release>-aws` (claves), `<release>-msk` |
| `secrets` (por defecto del chart) | cualquiera | contraseña desde un Secret | `<release>-rds` (con contraseña), `<release>-msk` |
| `pod-identity` | EKS | rol IAM mediante una asociación | ninguno |
| `irsa` | EKS | rol IAM mediante el proveedor OIDC | ninguno |

```mermaid
flowchart LR
  subgraph local["Local: local-iam"]
    s["Secret con clave del usuario IAM"] --> p1["pod"]
    p1 -- "token firmado" --> r1[("RDS: Floci comprueba rds-db:connect")]
  end
  subgraph eks["EKS: pod-identity o irsa"]
    sa["ServiceAccount"] --> p2["pod"]
    role["rol IAM"] -. "credenciales temporales" .-> p2
    p2 -- "token firmado" --> r2[("RDS")]
  end
```

¿Por qué en local no se usa IRSA? Floci no puede validar los tokens de las ServiceAccounts de minikube. Se usa
un usuario IAM con **exactamente la misma política** que el rol de EKS. Así se prueba la política, aunque no el
mecanismo para obtener las credenciales.

### 8.2 Cómo consigue el pod sus credenciales AWS

El SDK de AWS (que usan el JDBC Wrapper y `aws-msk-iam-auth`) busca credenciales en una **cadena por defecto**,
en orden. Cada modo rellena un eslabón distinto, y por eso el código de la aplicación es el mismo en todos:

| Modo | Qué aparece en el pod | Quién lo pone |
|---|---|---|
| `local-iam` | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | el chart, desde el Secret `<release>-aws` |
| `pod-identity` | `AWS_CONTAINER_CREDENTIALS_FULL_URI` y un token proyectado | EKS, al ver la asociación de la ServiceAccount |
| `irsa` | `AWS_ROLE_ARN`, `AWS_WEB_IDENTITY_TOKEN_FILE` y un token proyectado | el webhook de EKS, al ver la anotación `eks.amazonaws.com/role-arn` |

Con IRSA el SDK llama a STS (`AssumeRoleWithWebIdentity`): por eso las aplicaciones incluyen la dependencia
`sts`.

### 8.3 Entrar en RDS con un token IAM

```mermaid
sequenceDiagram
  participant App as App (JDBC Wrapper)
  participant SDK as SDK AWS
  participant RDS as RDS (PostgreSQL)
  participant IAM as IAM (Floci o AWS)
  App->>SDK: credenciales (cadena por defecto)
  SDK-->>App: clave de acceso
  App->>App: firma SigV4 "connect a host:puerto como orders_service" (válido 15 min)
  App->>RDS: login usuario=orders_service, contraseña=<token>, TLS
  RDS->>IAM: ¿firma válida y política con rds-db:connect para este usuario?
  IAM-->>RDS: sí / no
  RDS-->>App: conexión aceptada o "authentication failed"
```

El permiso que se comprueba es exactamente este (de la política de `orders-service`):

```json
{
  "Sid": "RdsIamConnect",
  "Effect": "Allow",
  "Action": ["rds-db:connect"],
  "Resource": ["arn:aws:rds-db:eu-west-1:<cuenta>:dbuser:<resource_id>/orders_service"]
}
```

### 8.4 Políticas de confianza (quién puede asumir el rol)

Pod Identity (por defecto): confía en el servicio de EKS; la asociación decide qué ServiceAccount lo recibe.

```json
{ "Effect": "Allow", "Principal": { "Service": "pods.eks.amazonaws.com" },
  "Action": ["sts:AssumeRole", "sts:TagSession"] }
```

IRSA: confía en el proveedor OIDC del clúster, **solo** para una ServiceAccount concreta:

```json
{ "Effect": "Allow",
  "Principal": { "Federated": "arn:aws:iam::<cuenta>:oidc-provider/<emisor>" },
  "Action": "sts:AssumeRoleWithWebIdentity",
  "Condition": { "StringEquals": {
    "<emisor>:sub": "system:serviceaccount:orders:orders-service-java-service",
    "<emisor>:aud": "sts.amazonaws.com" } } }
```

Por eso el nombre de la ServiceAccount que crea el chart (`<release>-java-service`) debe coincidir con el
que calcula Terraform (`local.service_accounts`).

### 8.5 Permisos por servicio

| Identidad | Kafka | RDS |
|---|---|---|
| `orders-service` | `Connect`, `WriteDataIdempotently` (clúster); `DescribeTopic`, `WriteData` (topic) | `rds-db:connect` como `orders_service` |
| `shipping-service` | `Connect` (clúster); `DescribeTopic`, `ReadData` (topic); `DescribeGroup`, `AlterGroup` (su grupo) | nada |
| `kafka-lag-collector` | `Connect`, `DescribeTopic`, `DescribeGroup` en clúster, todos los topics y grupos | nada |

Lo que decide cada línea es la variable `workloads` de Terraform: `rds = true/false` y
`msk = produce | consume | none`. Las políticas se construyen con `concat` de bloques condicionales en
`local.statements`.

### 8.6 Qué se aplica de verdad en local

| Control | ¿Se aplica? | Cómo se comprueba (`make iam-test`) |
|---|---|---|
| API de AWS | sí | la clave de `orders-service` no puede hacer `iam list-users` (`AccessDenied`) |
| Login en RDS | sí | `orders-service` entra; con la clave de `shipping-service` el login falla |
| Permisos de Kafka | **no** | solo se evalúan con `iam simulate-principal-policy` |

---

## 9. El chart Helm `java-service`

### 9.1 Lo único que escribe un equipo

```yaml
# charts/java-service/examples/orders-service-local.yaml
owner:
  team: orders
image:
  repository: localhost/orders-service
  tag: "0.1.0"
environment: local
aws:
  identity:
    mode: local-iam       # login IAM a RDS, comprobado por Floci
  msk:
    topic: orders
```

```yaml
# charts/java-service/examples/shipping-service-local.yaml
owner:
  team: shipping
image:
  repository: localhost/shipping-service
  tag: "0.1.0"
environment: local
aws:
  rds:
    enabled: false        # mínimo privilegio: sin credenciales de base de datos
  msk:
    topic: orders
    consumerGroup: shipping-service   # un grupo por servicio consumidor
```

Fíjate en que `shipping-service` no declara `identity.mode`: usa el defecto `secrets`, pero como no tiene RDS,
solo recibe el Secret de MSK.

### 9.2 Qué genera

| Objeto | Nombre | Cuándo |
|---|---|---|
| `Deployment` | `<release>-java-service` | siempre |
| `Service` (ClusterIP, puerto 80 → `http`) | `<release>-java-service` | siempre |
| `ServiceAccount` | `<release>-java-service` | solo `pod-identity` e `irsa` |

**Cómo se calcula el nombre** (`java-service.fullname` en `_helpers.tpl`): si `fullnameOverride` está
definido, se usa; si el nombre del release ya contiene `java-service`, se usa el release; si no,
`<release>-java-service`. Siempre truncado a 63 caracteres (límite de Kubernetes).

**Etiquetas** que llevan todos los objetos: `app.kubernetes.io/name`, `instance`, `version` (= etiqueta de la
imagen), `managed-by`, `part-of: golden-path-java`, `helm.sh/chart` y `team`. El selector solo usa `name` e
`instance`, que no cambian entre versiones (un selector de Deployment no se puede modificar).

**Anotación** `golden-path/otel-agent`: versión del agente o `disabled`. Además de informar, cambiar la versión
del agente cambia la plantilla del pod y provoca un despliegue nuevo.

### 9.3 Inyección del agente OpenTelemetry

```mermaid
sequenceDiagram
  participant K as Kubernetes
  participant I as initContainer otel-agent
  participant V as volumen emptyDir /otel-agent
  participant J as contenedor app (JVM)
  K->>I: arranca (imagen autoinstrumentation-java:2.11.0)
  I->>V: cp /javaagent.jar /otel-agent/opentelemetry-javaagent.jar
  I-->>K: termina con código 0
  K->>J: arranca con JAVA_TOOL_OPTIONS y OTEL_*
  J->>V: la JVM carga -javaagent (volumen de solo lectura)
```

La JVM lee sola la variable `JAVA_TOOL_OPTIONS` (verás en los logs `Picked up JAVA_TOOL_OPTIONS: ...`), así que
funciona aunque la imagen solo haga `java -jar app.jar`.

El helper `java-service.javaToolOptions` construye la variable en este orden:

1. `-XX:MaxRAMPercentage=75` (siempre);
2. `-javaagent:/otel-agent/opentelemetry-javaagent.jar` (si `observability.enabled`);
3. cada elemento de `observability.extraAgentOptions` (si `observability.enabled`);
4. `jvm.extraOptions` del equipo (al final).

### 9.4 Variables de entorno que pone el chart

| Variable | Valor | De dónde sale |
|---|---|---|
| `K8S_NAMESPACE_NAME`, `K8S_POD_NAME`, `K8S_NODE_NAME` | datos del propio pod | Downward API |
| `JAVA_TOOL_OPTIONS` | ver §9.3 | helper |
| `OTEL_SERVICE_NAME` | `serviceName` o el nombre del release | helper `java-service.serviceName` |
| `OTEL_RESOURCE_ATTRIBUTES` | ver abajo | helper |
| `OTEL_EXPORTER_OTLP_ENDPOINT` / `_PROTOCOL` | `http://otel-collector.observability.svc.cluster.local:4318`, `http/protobuf` | `observability.exporter` |
| `OTEL_TRACES_EXPORTER`, `OTEL_METRICS_EXPORTER`, `OTEL_LOGS_EXPORTER` | `otlp` o `none` | `observability.*.enabled` |
| `OTEL_TRACES_SAMPLER` / `_ARG` | `parentbased_traceidratio` / `1.0` | `observability.traces` |
| `OTEL_METRIC_EXPORT_INTERVAL` | `30000` (ms) | `observability.metrics` |
| `OTEL_INSTRUMENTATION_LOGBACK_APPENDER_EXPERIMENTAL_*` | copiar atributos del logger y todo el MDC a los logs | fijo |
| `AWS_REGION` | `eu-west-1` | `aws.region` |
| `SPRING_DATASOURCE_URL`, `_USERNAME` | Secret `<release>-rds` (local) o valores (EKS) | `aws.rds` |
| `SPRING_DATASOURCE_DRIVERCLASSNAME` | `software.amazon.jdbc.Driver` | modos IAM |
| `SPRING_DATASOURCE_PASSWORD` | Secret `<release>-rds` | solo modo `secrets` |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | Secret `<release>-aws` | solo `local-iam` |
| `SPRING_KAFKA_BOOTSTRAPSERVERS` | Secret `<release>-msk` (local) o valor (EKS) | `aws.msk` |
| `SPRING_KAFKA_PROPERTIES_SECURITY_PROTOCOL` / `SASL_*` | `SASL_SSL`, `AWS_MSK_IAM`, módulo y *callback* IAM | solo modos EKS |
| `SPRING_KAFKA_TEMPLATE_DEFAULTTOPIC` | `orders` | `aws.msk.topic` |
| `SPRING_KAFKA_CONSUMER_GROUPID` | `consumerGroup` o el nombre del release | `aws.msk` |
| lo que haya en `env` | valores del equipo | `env` (al final) |

Spring Boot convierte las variables en propiedades con su *relaxed binding*: `SPRING_KAFKA_BOOTSTRAPSERVERS`
equivale a `spring.kafka.bootstrap-servers`. Por eso la aplicación no necesita ninguna configuración propia.

`OTEL_RESOURCE_ATTRIBUTES` queda así para `orders-service`:

```text
k8s.namespace.name=$(K8S_NAMESPACE_NAME),k8s.pod.name=$(K8S_POD_NAME),k8s.node.name=$(K8S_NODE_NAME),
k8s.deployment.name=orders-service-java-service,service.namespace=orders,service.version=0.1.0,
deployment.environment.name=local
```

La sintaxis `$(VAR)` la expande **Kubernetes** (no el shell) con variables definidas antes en la misma lista:
por eso las tres `K8S_*` van primero. `service.namespace` es el equipo, y eso tiene una consecuencia importante
en Prometheus (§11.3).

**Compruébalo:**

```bash
kubectl -n orders exec deploy/orders-service-java-service -c app -- env | grep -E '^(OTEL|SPRING|JAVA|AWS_REGION)' | sort
```

### 9.5 Sondas

Spring Boot Actuator activa solo `/actuator/health/liveness` y `/actuator/health/readiness` cuando detecta
Kubernetes.

| Sonda | Ruta | Periodo | Efecto si falla |
|---|---|---|---|
| startup | `/actuator/health/liveness` | 5 s, hasta 30 fallos (150 s) | tras 150 s, Kubernetes reinicia el contenedor |
| liveness | `/actuator/health/liveness` | 10 s | reinicio del contenedor |
| readiness | `/actuator/health/readiness` | 5 s | el pod sale del Service (no recibe tráfico) |

Mientras la sonda *startup* no tiene éxito, las otras dos no se ejecutan: una JVM lenta en arrancar no se
reinicia por error.

### 9.6 Seguridad por defecto

| Ajuste | Dónde | Qué evita |
|---|---|---|
| `runAsNonRoot: true`, usuario y grupo 10001 | pod | ejecutar como root aunque la imagen lo pida |
| `fsGroup: 10001` | pod | problemas de permisos en los volúmenes |
| `seccompProfile: RuntimeDefault` | pod | llamadas al sistema peligrosas |
| `automountServiceAccountToken: false` | pod y ServiceAccount | que un atacante use la API de Kubernetes |
| `allowPrivilegeEscalation: false` | contenedores | `setuid` y similares |
| `readOnlyRootFilesystem: true` | contenedores | modificar binarios o dejar ficheros |
| `capabilities.drop: [ALL]` | contenedores | cualquier privilegio de Linux |
| `/tmp` como `emptyDir` de 256 Mi | app | la JVM y Tomcat necesitan escribir en `/tmp` |
| volumen del agente de 64 Mi, montado en solo lectura en la app | app | que la app modifique el agente |
| `limits.memory` obligatorio + `MaxRAMPercentage=75` | app | que la JVM supere el límite y la mate el kernel |

Con IRSA y Pod Identity, EKS monta su **propio** token proyectado (solo válido para AWS), independiente de
`automountServiceAccountToken`.

¿Por qué el 75 %? El 25 % restante es para lo que no es *heap*: metaspace, hilos, buffers directos y el propio
agente OTel (unos 50-100 MiB).

### 9.7 Guardrails (`values.schema.json`)

Helm valida este esquema (JSON Schema draft-07) **antes** de renderizar. Si falla, no se crea nada y el error
dice `values don't meet the specifications of the schema`.

| Regla | Cómo está escrita | Ejemplo rechazado |
|---|---|---|
| `owner.team` obligatorio, minúsculas y guiones | `required` + `pattern: ^[a-z][a-z0-9-]{1,40}$` | `--set owner.team=` |
| imagen obligatoria, sin `latest` | `required` + `not: {enum: [latest]}` | `--set image.tag=latest` |
| `resources.limits.memory` obligatorio | `required: [memory]` | `--set resources.limits.memory=null` |
| agente con versión exacta | `pattern: ^[0-9]+\.[0-9]+\.[0-9]+$` | `--set observability.agent.tag=latest` |
| claves desconocidas | `additionalProperties: false` en raíz, `observability`, `aws` y sus hijos | `--set observabilty.enabled=false` |
| `env` no toca lo de la plataforma | `propertyNames.not.pattern` con la lista prohibida | `--set env.OTEL_TRACES_SAMPLER=always_on` |
| modo de identidad válido | `enum` | `--set aws.identity.mode=keys` |
| modos EKS: URL IAM sin contraseña | `if/then` + `pattern` + `not.pattern` | URL `jdbc:postgresql://...` |
| modos EKS: brokers en 9098 | `pattern: ^[^,]+:9098(,[^,]+:9098)*$` | `x:9092` |
| IRSA necesita ARN de rol válido | `if mode=irsa then required roleArn` | `--set aws.identity.roleArn=` |
| `local-iam` solo en local | `if mode=local-iam then environment=local` | `--set environment=prod` |
| `jvm.maxRamPercentage` entre 25 y 85 | `minimum` / `maximum` | `90` |
| muestreo entre 0 y 1 como texto | `pattern` | `"1.5"` |
| intervalo de métricas ≥ 5 s | `minimum: 5000` | `1000` |
| `extraAgentOptions` solo `-Dclave=valor` | `pattern: ^-D...=.*$` | `-Xmx2g` |

**Un detalle técnico instructivo.** Helm valida con expresiones regulares RE2 (Go), que no admiten
*lookahead* (`(?!...)`). Para decir «cualquier nombre **excepto** estos», el esquema combina dos reglas:

```json
"propertyNames": {
  "pattern": "^[A-Za-z_][A-Za-z0-9_.-]*$",
  "not": { "pattern": "^(JAVA_TOOL_OPTIONS|OTEL_.*|AWS_.*|SPRING_DATASOURCE_(URL|...)|...)$" }
}
```

La lista cubre también las variantes con guion bajo (`SPRING_KAFKA_BOOTSTRAP_SERVERS`), porque Spring acepta
las dos formas. En cambio, `SPRING_DATASOURCE_HIKARI_MAXIMUMPOOLSIZE` sí está permitida: es ajuste del equipo.

**Botón de emergencia:** `observability.enabled=false` arranca la aplicación sin initContainer, sin
`-javaagent` y sin variables `OTEL_*`. `NOTES.txt` avisa con un `WARNING`. Útil si una versión del agente rompe
algo en producción.

### 9.8 `NOTES.txt`

Tras instalar, Helm imprime: el equipo, la versión del agente y adónde envía, cómo encontrar trazas, métricas y
logs de ese servicio en Grafana, y qué Secrets necesita (o que no usa ninguno en modos EKS). Es documentación
viva: siempre coincide con lo desplegado.

---

## 10. Las aplicaciones de ejemplo

Java 21, Spring Boot 3.4.1. No tienen **ninguna línea de telemetría** ni de credenciales.

### 10.1 `orders-service`

```java
@GetMapping("/order")
public String order(@RequestParam(required = false) String fail) {
  String now = jdbc.queryForObject("SELECT now()::text", String.class);
  if ("http".equals(fail)) {
    throw new ResponseStatusException(HttpStatus.INTERNAL_SERVER_ERROR, "simulated failure");
  }
  kafka.sendDefault("order " + now + ("event".equals(fail) ? " FAIL" : "")).join();
  log.info("order processed at {}", now);
  return "ok " + now;
}
```

- `JdbcTemplate` y `KafkaTemplate` los configura Spring Boot a partir de las variables del chart.
- `sendDefault` usa el topic de `spring.kafka.template.default-topic`.
- `.join()` **espera la confirmación del broker**: si el envío falla, la petición falla con 500. Sin `join()`,
  la aplicación respondería `ok` aunque el mensaje se perdiera.
- Inyección de fallos para los simulacros: `?fail=http` responde 500 (después de consultar la base);
  `?fail=event` envía un mensaje terminado en ` FAIL` que el consumidor no podrá procesar.

Dependencias (`pom.xml`): `web`, `actuator`, `spring-kafka`, `jdbc`, `postgresql`, `aws-advanced-jdbc-wrapper`
y `rds` del SDK (token IAM), `aws-msk-iam-auth` y `sts` (solo EKS, no se usan en local).

### 10.2 `shipping-service`

```java
@KafkaListener(topics = "${spring.kafka.template.default-topic}")
void onOrder(String body) {
  if (body.endsWith(" FAIL")) {
    throw new IllegalStateException("simulated processing failure: " + body);
  }
  log.info("order shipped: {}", body);
}

@Bean
DefaultErrorHandler errorHandler() {
  return new DefaultErrorHandler(new FixedBackOff(0, 0));
}
```

- El topic sale de la misma propiedad que fija el chart: un solo valor en el fichero del equipo.
- El grupo de consumidores sale de `SPRING_KAFKA_CONSUMER_GROUPID` (= `shipping-service`).
- `application.properties` solo contiene `spring.kafka.consumer.auto-offset-reset=earliest`: la primera vez que
  el grupo arranca, lee desde el principio.
- `FixedBackOff(0, 0)`: 0 ms de espera y **0 reintentos**. Por defecto Spring Kafka reintenta 9 veces; cada
  intento es un span `process` fallido, así que un solo mensaje malo contaría 10 veces en el SLO. Un servicio
  real enviaría el mensaje a un DLT.
- Incluye `spring-boot-starter-web` aunque no tiene endpoints propios: Actuator necesita un servidor HTTP para
  las sondas.

### 10.3 El `Dockerfile`

```dockerfile
FROM maven:3.9-eclipse-temurin-21 AS b        # etapa de compilación
WORKDIR /s
COPY . .
RUN mvn -q -B package -DskipTests
FROM eclipse-temurin:21-jre                   # etapa final: solo JRE
COPY --from=b /s/target/app.jar /app.jar
ENTRYPOINT ["java","-jar","/app.jar"]
```

*Multi-stage build*: Maven y el código fuente no llegan a la imagen final. El `ENTRYPOINT` no menciona el
agente: lo añade `JAVA_TOOL_OPTIONS`. La imagen no define usuario, pero el chart la ejecuta como 10001; funciona
porque `/app.jar` es legible por todos.

### 10.4 Contrato con los equipos

- `spring-boot-starter-actuator` (sondas), `spring-kafka` y, si usan base de datos, `postgresql`.
- Para IAM: `aws-advanced-jdbc-wrapper` y SDK `rds`; para EKS además `aws-msk-iam-auth` y `sts`.
- No fijar URLs ni credenciales en el código: dejar que Spring Boot configure datasource y Kafka.
- No añadir otro exportador OTel o Micrometer OTLP (duplicaría métricas).
- Logs con SLF4J/Logback (lo que trae Spring Boot): el agente los captura.
- Dejar que las excepciones del listener se propaguen y decidir los reintentos: **cada intento cuenta como un
  evento** en el SLO.
- Usar una etiqueta de imagen nueva en cada versión (`latest` está prohibido).

---

## 11. Observabilidad

### 11.1 Flujo de cada señal

```mermaid
flowchart LR
  subgraph apps["pods de aplicaciones"]
    a["agente OTel"]
  end
  a -- "OTLP http :4318" --> c["otel-collector<br/>memory_limiter → k8s_attributes → batch"]
  c -- "OTLP gRPC :4317" --> t["Tempo"]
  c -- "OTLP http /api/v1/otlp" --> p["Prometheus"]
  c -- "OTLP http /otlp" --> l["Loki"]
  t -- "remote_write<br/>span metrics + service graph" --> p
  b[("broker Kafka")] -- "kafka_metrics cada 30 s" --> k["kafka-lag-collector"]
  k -- "OTLP http /api/v1/otlp" --> p
  p -- alertas --> am["Alertmanager"]
```

| Señal | Camino | Nombre en el destino |
|---|---|---|
| Trazas | agente → colector → Tempo | spans con `service.name` |
| Métricas HTTP | agente → colector → Prometheus (receptor OTLP) | `http_server_request_duration_seconds_*` |
| Logs | agente → colector → Loki (con `trace_id`) | etiqueta `service_name` |
| Métricas de consumidores | Tempo las deriva de los spans → Prometheus | `traces_spanmetrics_*` |
| Lag | broker → `kafka-lag-collector` → Prometheus | `kafka_consumer_group_lag_sum` |

### 11.2 Componentes y versiones (`platform/observability/install.sh`)

| Release | Chart | Versión chart | Versión app | Fichero de valores |
|---|---|---|---|---|
| `prometheus` | `prometheus-community/prometheus` | 31.0.2 | Prometheus v3.16.0 | `prometheus-values.yaml`, `prometheus-slo-values.yaml` (generado) |
| `loki` | `grafana/loki` | 7.7.0 | Loki 3.6.20 | `loki-values.yaml` |
| `tempo` | `grafana-community/tempo` | 3.2.1 | Tempo 3.1.1 | `tempo-values.yaml` |
| `grafana` | `grafana-community/grafana` | 14.7.1 | Grafana 13.3.2 | `grafana-values.yaml` |
| `otel-collector` | `open-telemetry/opentelemetry-collector` | 0.184.3 | Collector 0.166.0 | `otel-collector-values.yaml` |
| `kafka-lag-collector` | ídem | 0.184.3 | ídem | `kafka-lag-collector-values.yaml` |

Las versiones de chart están fijadas porque cada chart fija la imagen a su `appVersion`: fijar el chart fija
también la imagen. Los charts de Grafana y Tempo están en `grafana-community` desde el 30 de enero de 2026.
`install.sh` usa `helm upgrade --install`, así que se puede repetir para aplicar cambios.

### 11.3 El colector OTel principal (`otel-collector-values.yaml`)

| Parte | Valor | Por qué |
|---|---|---|
| receptores | `otlp` en 4317 (gRPC) y 4318 (HTTP) | único punto de entrada para todas las apps |
| `memory_limiter` | 80 % del límite, picos 20 % | rechaza datos antes de que lo mate el kernel |
| `k8s_attributes` (preset `kubernetesAttributes`) | enriquece con metadatos de Kubernetes | el preset crea también los permisos RBAC para leer la API |
| `batch` | agrupa envíos | menos peticiones a los backends |
| exportador `otlp_grpc/tempo` | `tempo:4317` | trazas |
| exportador `otlp_http/prometheus` | `prometheus-server/api/v1/otlp` | métricas |
| exportador `otlp_http/loki` | `loki:3100/otlp` | logs |

**Cómo se llama un servicio en Prometheus.** Al recibir métricas OTLP, Prometheus crea la etiqueta
`job = <service.namespace>/<service.name>`. Como el chart pone `service.namespace = owner.team`, las series de
`orders-service` llevan `job="orders/orders-service"`. Por eso:

- el dashboard filtra con `job=~".+/$service"`;
- las reglas de SLO extraen el servicio con `label_replace(..., "service", "$1", "job", "[^/]+/(.+)")`;
- la variable `service` del dashboard sale de `label_values(target_info, job)`.

### 11.4 Prometheus (`prometheus-values.yaml`)

| Ajuste | Para qué |
|---|---|
| `web.enable-otlp-receiver` | recibir métricas OTLP en `/api/v1/otlp` |
| `web.enable-remote-write-receiver` | recibir las métricas que genera Tempo |
| `enable-feature=exemplar-storage` | guardar `trace_id` junto a las muestras (saltar a la traza) |
| `enable-feature=created-timestamp-zero-ingestion` | escribe un 0 al inicio de cada contador OTLP: `rate()` cuenta el primer pico de una serie nueva (el primer 5xx, un pod reiniciado) |
| `otlp.promote_resource_attributes` | convierte en etiquetas `service.namespace`, `service.version`, `deployment.environment.name`, `k8s.namespace.name`, `k8s.deployment.name` (las demás quedan en `target_info`) |
| `retention: 7d`, volumen de 8 Gi | local |
| `kube-state-metrics` activado; `node-exporter` y `pushgateway` desactivados | mínimo necesario |

Alertmanager:

```yaml
route:
  receiver: ticket                     # por defecto
  group_by: [alertname, service, slo]
  group_wait: 10s
  group_interval: 1m
  repeat_interval: 4h
  routes:
    - receiver: page
      matchers: ['severity="page"']
receivers:
  - name: page                         # vacío a propósito: conectar PagerDuty/Opsgenie
  - name: ticket                       # vacío a propósito: conectar Jira/Slack/Teams
```

- `group_by`: una notificación por alerta, servicio y SLO.
- `group_wait: 10s`: espera 10 s para agrupar alertas que llegan juntas antes de enviar la primera.
- `repeat_interval: 4h`: recuerda una alerta que sigue activa cada 4 horas.
- Sin persistencia: los silencios se pierden al reiniciar (solo local).

### 11.5 Tempo (`tempo-values.yaml`)

- Monolítico, retención 72 h, volumen de 8 Gi, receptor OTLP.
- `metricsGenerator` con dos procesadores:
  - `span-metrics`: por cada span, incrementa `traces_spanmetrics_calls_total` (con `status_code`) y un
    histograma `traces_spanmetrics_latency_*`, con etiquetas `service`, `span_name`, `span_kind`. Sus buckets
    son potencias de dos: por eso el SLO de latencia de eventos usa **0,512 s** y no 0,5 s.
  - `service-graphs`: el mapa de servicios de Grafana.
- `remote_write` a Prometheus con `send_exemplars: true`.

### 11.6 Loki (`loki-values.yaml`)

- Modo `SingleBinary` (un solo proceso), almacenamiento en disco, una réplica, sin autenticación, sin caché ni
  gateway.
- `allow_structured_metadata: true`: obligatorio para la ingesta OTLP. `trace_id` y `span_id` llegan como
  metadatos estructurados, no como etiquetas (no aumentan la cardinalidad).
- Algunos atributos de recurso se convierten en etiquetas, como `service.name` → `service_name`: por eso se
  consulta `{service_name="..."}`.

### 11.7 Grafana (`grafana-values.yaml`)

Cuatro fuentes de datos con UID fijo, **enlazadas entre sí**:

| Desde | Hacia | Cómo |
|---|---|---|
| Prometheus | Tempo | `exemplarTraceIdDestinations`: `trace_id` (agente) y `traceID` (Tempo) |
| Loki | Tempo | `derivedFields`: el metadato `trace_id` se convierte en enlace |
| Tempo | Loki | `tracesToLogsV2`: `{service_name="<servicio del span>"} \| trace_id="<traza>"`, ±5 min |
| Tempo | Prometheus | `tracesToMetrics`, `serviceMap` |

Más Alertmanager como fuente (solo lectura). La contraseña `admin` es solo para local.

**Dashboards como código.** `install.sh` convierte la carpeta `dashboards/` en el ConfigMap
`grafana-dashboards-golden-path`; Grafana lo carga en la carpeta *Golden Path* con `allowUiUpdates: false` y
`disableDeletion: true`. Para cambiarlo: editar el JSON y `make observability`.

### 11.8 El dashboard RED (`dashboards/java-service-red.json`)

Variable `service`: los valores de `job` en `target_info`. Paneles:

| Fila | Panel | Consulta (resumida) |
|---|---|---|
| HTTP server | Rate | `sum by (http_route) (rate(http_server_request_duration_seconds_count{job=~".+/$service", http_route!~"/actuator.*"}[$__rate_interval]))` |
| HTTP server | Errors (%) | 5xx / total × 100, con `or vector(0)` para mostrar 0 y no «sin datos» |
| HTTP server | Duration | `histogram_quantile` p50, p95 y p99 sobre los buckets |
| Kafka consumer | Rate | `traces_spanmetrics_calls_total{service="$service", span_kind="SPAN_KIND_CONSUMER"}` por `span_name` |
| Kafka consumer | Errors (%) | spans consumidores con `STATUS_CODE_ERROR` / total × 100 |
| Kafka consumer | Duration | p50, p95, p99 de `traces_spanmetrics_latency_bucket` |
| Kafka consumer | Consumer lag | `sum by (topic) (kafka_consumer_group_lag_sum{group="$service"})` |

Las sondas `/actuator/*` se excluyen siempre: no son tráfico de usuarios.

### 11.9 El colector de lag (`kafka-lag-collector-values.yaml`)

- Receptor `kafka_metrics` con los *scrapers* `brokers`, `topics` y `consumers`, cada 30 s.
- La dirección del broker sale del Secret `kafka-lag-collector-msk` (variable `KAFKA_BOOTSTRAP_SERVERS`).
- Procesador `transform/units`: el receptor declara la unidad `1` y Prometheus añadiría el sufijo `_ratio`
  (`kafka_consumer_group_lag_sum_ratio`). Se cambia a `{message}` para que el nombre quede limpio.
- Una sola réplica (dos duplicarían cada serie), sin Service (nadie se conecta a él), todos los receptores por
  defecto desactivados.
- ServiceAccount `kafka-lag-collector`: el rol IAM de EKS confía en ese nombre.

Métricas útiles: `kafka_consumer_group_lag_sum` (lag por grupo y topic), `kafka_consumer_group_offset_sum`
(offset confirmado), `kafka_brokers` (número de brokers; si falta, el colector no funciona).

---

## 12. SLOs, alertas y lag

### 12.1 Los cuatro SLOs (30 días)

| SLO | Objetivo | Evento total | Evento malo |
|---|---|---|---|
| `http-availability` | 99,5 % | petición HTTP (sin `/actuator`) | respuesta 5xx |
| `http-latency` | 99 % | petición HTTP | más de 500 ms |
| `events-availability` | 99,5 % | span `CONSUMER` | span con estado de error |
| `events-latency` | 99 % | span `CONSUMER` | procesado en más de 512 ms |

Los umbrales de latencia deben ser **límites de bucket** del histograma: 0,5 s existe en los buckets HTTP del
agente; 0,512 s en los de Tempo (potencias de dos). Con un umbral que no sea un límite, la proporción sería una
estimación.

### 12.2 Presupuesto de error en números

Con 99,5 % se permite fallar el 0,5 % de los eventos en 30 días.

| Tráfico | Eventos en 30 días | Presupuesto (0,5 %) |
|---|---|---|
| 1 petición/s | 2 592 000 | 12 960 fallos |
| 10 peticiones/s | 25 920 000 | 129 600 fallos |

Si el tráfico fuera constante y todo fallara a la vez, el presupuesto del 99,5 % equivale a unas 3,6 horas de
caída total al mes (0,5 % de 720 h).

### 12.3 Entender el burn rate

```text
burn rate = proporción de errores observada / (1 − objetivo)
presupuesto gastado = burn rate × duración de la ventana / 30 días
```

Un **burn rate 1** gasta justo el presupuesto en 30 días. Un burn rate 14,4 significa fallar
14,4 × 0,5 % = 7,2 % de las peticiones: en una hora se va 14,4 × 1 h / 720 h = **2 %** del presupuesto del mes.

Cada alerta exige **dos ventanas** a la vez: la larga evita falsas alarmas por un pico breve y la corta hace que
la alerta se apague pronto cuando el problema termina.

| Alerta | Ventanas | Burn rate | Umbral con 99,5 % | Umbral con 99 % | Presupuesto gastado | Acción |
|---|---|---|---|---|---|---|
| `SLOErrorBudgetBurnFast` | 1 h y 5 min | 14,4 | 7,2 % | 14,4 % | 2 % en 1 h | página |
| | 6 h y 30 min | 6 | 3 % | 6 % | 5 % en 6 h | página |
| `SLOErrorBudgetBurnSlow` | 1 d y 2 h | 3 | 1,5 % | 3 % | 10 % en 1 día | ticket |
| | 3 d y 6 h | 1 | 0,5 % | 1 % | 10 % en 3 días | ticket |

Son los valores de la tabla 5-8 del capítulo «Alerting on SLOs» del
[SRE Workbook de Google](https://sre.google/workbook/alerting-on-slos/).

La página exige además **al menos 100 eventos** en la ventana larga, para no despertar a nadie por un único
fallo en un servicio con poco tráfico (con 3 peticiones, 1 error es un 33 %). El ticket no tiene ese mínimo.

### 12.4 Ejemplos resueltos

1. *`orders-service` empieza a devolver 5xx al 23 % de las peticiones tras 5 horas sanas.*
   La ventana de 5 min supera el 7,2 % casi enseguida, pero la de 1 h está diluida por la hora sana anterior:
   a los 5 minutos va por ~2,4 % y hacia el minuto 20 pasa del 7,2 %. Ventana 6 h: diluida (~1,6 %), no llega
   al 3 %. **Página por la pareja 1 h/5 min, unos 20 minutos después del inicio.**
2. *Un 4 % de errores durante 6 horas.* 4 % < 7,2 %: la pareja 1 h no salta. 4 % > 3 %: la pareja 6 h sí, cuando
   la media de 6 h supera el 3 %. **Página por la pareja 6 h/30 min.**
3. *Un 1 % de errores durante 7 horas* (burn rate 2). Ninguna pareja de página (1 % < 3 %). Pareja 1 d/2 h:
   necesita 1,5 %, no salta. Pareja 3 d/6 h: necesita 0,5 % en ambas ventanas y las dos están en ~1 %.
   **Ticket por la pareja 3 d/6 h, nunca página.**
4. *60 peticiones por hora, la mitad fallan.* Proporción enorme, pero 60 < 100 eventos: **no hay página**, sí
   ticket. Con 120 peticiones por hora, sí hay página.

Estos cuatro casos (y más) están en `rules.test.yaml` y se verifican en cada `make test`.

### 12.5 Cómo están escritas las reglas

Las reglas tienen dos niveles.

**Reglas de grabación** (cada 30 s), para cada SLO y cada ventana `5m, 30m, 1h, 2h, 6h, 1d, 3d`:

- `slo:objective:ratio{slo="..."}`: el objetivo como serie constante (`vector(0.995)`).
- `slo:sli_error:ratio_rate<ventana>{service, slo}`: proporción de eventos malos.
- `slo:sli_events:rate<ventana>{service, slo}`: eventos por segundo (para el mínimo de 100).

Para SLOs con evento «malo» (disponibilidad):

```promql
(sum by (service) (rate(malos[5m])) or (sum by (service) (rate(total[5m])) * 0))
/ sum by (service) (rate(total[5m]))
```

El `or (total * 0)` es clave: si un servicio nunca ha dado un 5xx, la serie de errores **no existe**, y sin ese
truco la proporción sería «sin datos» en lugar de 0.

Para SLOs con evento «bueno» (latencia): `1 − (bucket{le="0.5"} / total)`.

**Reglas de alerta**, por ejemplo la pareja 1 h/5 min:

```promql
(slo:sli_error:ratio_rate1h > on (slo) group_left () (14.4 * (1 - slo:objective:ratio)))
and
(slo:sli_error:ratio_rate5m > on (slo) group_left () (14.4 * (1 - slo:objective:ratio)))
and
(slo:sli_events:rate1h * 3600 >= 100)
```

`on (slo) group_left ()` empareja cada serie `{service, slo}` con el objetivo de su `slo` (que no tiene
`service`). Así **una sola regla vale para todos los servicios y todos los SLOs**. Cada alerta lleva en sus
anotaciones `summary`, `description`, `runbook_url` y `dashboard` (enlace al dashboard con el servicio ya
elegido).

### 12.6 El generador (`slo/generate.py`)

| Constante | Valor | Para qué |
|---|---|---|
| `SLOS` | 4 entradas con `objective`, `total` y `bad` o `good` | define los SLOs |
| `PAGE` | `[("1h","5m",14.4), ("6h","30m",6)]` | parejas que despiertan |
| `TICKET` | `[("1d","2h",3), ("3d","6h",1)]` | parejas de ticket |
| `WINDOWS` | las 7 ventanas | reglas de grabación |
| `MIN_EVENTS_TO_PAGE` | 100 | mínimo de tráfico para la página |
| `LAG_HIGH` | 1000 | umbral de `KafkaConsumerLagHigh` |
| `RUNBOOK` | URL del runbook en GitHub | anotación `runbook_url` |

Escribe **dos** ficheros con el mismo contenido: `slo/rules.yaml` (formato de reglas de Prometheus, para
`promtool`) y `prometheus-slo-values.yaml` (las mismas reglas como valores del chart de Prometheus). Incluye un
escritor YAML mínimo para no depender de PyYAML en CI. Con `--check` no escribe nada y falla si los ficheros no
coinciden: así la CI detecta que alguien cambió `generate.py` sin regenerar, o editó a mano un fichero generado.

### 12.7 Lag del consumidor

Un consumidor parado no procesa nada, así que **no gasta presupuesto de error**: los SLOs no lo ven. Por eso
hay alertas aparte, basadas en lo que mide el broker:

| Alerta | Expresión (resumida) | `for` | Acción |
|---|---|---|---|
| `KafkaConsumerStalled` | `min_over_time(lag[5m]) > 0` **y** `changes(offset[5m]) == 0` | 2 min | página |
| `KafkaConsumerLagHigh` | `min_over_time(lag[15m]) > 1000` | 5 min | ticket |
| `KafkaLagMetricsMissing` | `absent(kafka_brokers)` | 10 min | ticket |

- *Stalled*: durante 5 minutos ha habido siempre mensajes esperando y el offset no se ha movido ni una vez.
  Con el `for` de 2 minutos, salta a los ~7 minutos de pararse.
- *LagHigh*: `min_over_time` exige que el lag haya estado **siempre** por encima de 1000 en 15 minutos: un pico
  puntual no cuenta.
- *MetricsMissing*: vigila al vigilante. Sin métricas del broker, un consumidor parado pasaría desapercibido.

El grupo de consumidores se llama como el servicio (`label_replace` copia `group` en `service`). Runbooks:
[slo-burn](runbooks/slo-burn.md) y [consumer-lag](runbooks/consumer-lag.md).

### 12.8 Notificaciones

Alertmanager separa `page` y `ticket`, pero los dos receptores están **vacíos a propósito**: hay que conectar la
herramienta de guardias y la de tickets en `prometheus-values.yaml` (sección `alertmanager.config.receivers`).

### 12.9 Cambiar un SLO

1. Editar `platform/observability/slo/generate.py`.
2. `python3 platform/observability/slo/generate.py` (regenera `rules.yaml` y `prometheus-slo-values.yaml`).
3. Ajustar o añadir casos en `rules.test.yaml` si cambian umbrales.
4. `make test`.
5. `make observability` para cargarlo en Prometheus.

**No editar los ficheros generados.**

---

## 13. Parametrización completa

### 13.1 Makefile

| Variable | Defecto | Ejemplo |
|---|---|---|
| `PROFILE` | `golden-path-eks` | `make up PROFILE=otro` |
| `CPUS` | `6` | `make cluster CPUS=4` |
| `MEMORY` | `8g` | `make cluster MEMORY=6g` |
| `MODE` | `http` | `make slo-drill MODE=lag` |
| `SERVICES` | los dos ejemplos | `release:namespace:componentes` |

Cambiar `PROFILE` no cambia los scripts que usan el contexto actual de `kubectl`. Bajar CPU o memoria puede
dejar pods del stack de observabilidad en `Pending`.

### 13.2 Terraform

| Variable | Defecto | Uso |
|---|---|---|
| `target` | `floci` | `floci` o `aws` (validado) |
| `region` | `eu-west-1` | región |
| `floci_endpoint` | `http://localhost:4566` | API local |
| `data_plane_host` | `host.minikube.internal` | debe coincidir con `compose.yaml` |
| `name` | `golden-path` | prefijo de recursos, 3-31 caracteres (`test-iam.sh` asume este valor) |
| `team` | `platform` | etiqueta |
| `database_name` | `orders` | base de datos (`test-iam.sh` asume este valor) |
| `topic` / `topic_partitions` | `orders` / `4` | topic |
| `identity_mode` | `pod-identity` | o `irsa` (validado) |
| `oidc_issuer_url` | valor ficticio `https://...` | obligatorio de verdad con IRSA |
| `vpc_id`, `private_subnet_ids`, `eks_cluster_name`, `eks_node_security_group_id` | vacío | obligatorios en `aws` (precondición del security group) |
| `workloads` | los dos servicios | `namespace`, `rds` (bool), `msk` (`produce`, `consume`, `none`) |

Todos los recursos llevan las etiquetas `team`, `environment`, `managed_by=terraform` y
`golden_path=java-spring-boot` (`default_tags` del proveedor).

### 13.3 Chart

| Valor | Defecto | Notas |
|---|---|---|
| `owner.team`, `image.repository`, `image.tag` | **obligatorios** | |
| `image.pullPolicy` | `IfNotPresent` | `Always`, `IfNotPresent` o `Never` |
| `nameOverride`, `fullnameOverride` | vacíos | cuidado: cambian el nombre de la ServiceAccount |
| `serviceName` | nombre del release | `service.name` en OTel |
| `replicaCount`, `containerPort` | 1, 8080 | |
| `service.type`, `service.port` | `ClusterIP`, 80 | |
| `environment` | `local` | `deployment.environment.name` |
| `resources` | 250m CPU, 512Mi / límite 1Gi | sin límite de CPU: la JVM no sufre *throttling* al arrancar |
| `jvm.maxRamPercentage`, `jvm.extraOptions` | 75, vacío | 25-85 |
| `probes.*` | rutas de Actuator | `probes.enabled=false` las desactiva |
| `env` | vacío | variables propias del equipo |
| `aws.region` | `eu-west-1` | |
| `aws.identity.mode` / `roleArn` / `existingSecret` | `secrets` / vacío / `<release>-aws` | |
| `aws.rds.enabled` / `existingSecret` / `url` / `username` | `true` / `<release>-rds` / vacío / vacío | `url` y `username` solo en EKS |
| `aws.msk.enabled` / `existingSecret` / `bootstrapServers` / `topic` / `consumerGroup` | `true` / `<release>-msk` / vacío / `orders` / release | |
| `observability.enabled` | `true` | botón de emergencia |
| `observability.agent.image` / `tag` / `jarPathInImage` | imagen del operador OTel / `2.11.0` / `/javaagent.jar` | |
| `observability.exporter.endpoint` / `protocol` | colector:4318 / `http/protobuf` | `grpc` usaría el 4317 |
| `observability.traces.sampler` / `samplerArg` | `parentbased_traceidratio` / `"1.0"` (100 %) | |
| `observability.metrics.exportIntervalMillis` | 30000 | mínimo 5000 |
| `observability.logs.enabled` | `true` | |
| `observability.resourceAttributes`, `extraAgentOptions` | vacíos | |
| `podAnnotations`, `podLabels`, `nodeSelector`, `tolerations`, `affinity` | vacíos | |

Si `consumerGroup` no es el nombre del release, el panel de lag no lo asociará al servicio y, en EKS, la
política IAM no permitirá usar ese grupo.

### 13.4 SLOs (`generate.py`)

Ver la tabla de §12.6.

---

## 14. Pruebas

La estrategia tiene tres niveles: **estáticas** (rápidas, sin clúster, en CI), **de extremo a extremo** (con el
entorno levantado) y **simulacros** (incidentes reales).

### 14.1 Estáticas (`make test`, sin clúster)

| Prueba | Qué comprueba |
|---|---|
| `scripts/test-chart.sh` | `helm lint --strict`, manifiestos válidos con `kubeconform` en cada modo, inyección del agente, guardrails |
| `terraform test` (5 casos) | modo AWS simulado: Pod Identity, IRSA, mínimo privilegio, sin credenciales fijas, colector de lag |
| `generate.py --check` | reglas generadas al día |
| `promtool test rules` | incidentes sintéticos contra las reglas reales |

**`test-chart.sh` en detalle:**

| Grupo | Casos |
|---|---|
| Lint | los dos ficheros de ejemplo con `--strict` |
| Manifiestos válidos (`kubeconform -strict`) | agente activado y desactivado, consumidor, Pod Identity e IRSA para productor y consumidor |
| Agente | inyectado por defecto; el botón de emergencia lo quita |
| Cableado | el productor tiene RDS y MSK; el consumidor solo MSK y su propio grupo |
| Modos | `pod-identity`: ServiceAccount, SASL IAM, ningún Secret; `irsa`: anotación de rol; `local-iam`: driver IAM y claves, sin contraseña; `secrets`: sin ServiceAccount ni SASL |
| Guardrails (19 rechazos) | equipo vacío, `latest`, `JAVA_TOOL_OPTIONS`, `OTEL_*`, URL de datasource, brokers, SASL, clave AWS, agente flotante, sin límite de memoria, errata en raíz y en `aws`, `local-iam` fuera de local, modo desconocido, IRSA sin ARN, URL sin IAM, contraseña en la URL, brokers en claro, sin usuario de BD |
| Aceptación | variables propias del equipo siguen funcionando |

La función `reject` exige que el error sea **del esquema**: si el render falla por otra causa, la prueba falla.

**`terraform test` en detalle** (`tests/eks_identity.tftest.hcl`): un `mock_provider "aws"` devuelve valores
ficticios (cuenta `123456789012`, ARN de MSK, dirección de RDS...) y cada `run` hace solo un `plan`.

| Caso | Comprueba |
|---|---|
| `pod_identity_by_default` | la asociación apunta a `orders-service-java-service`; confianza en `pods.eks.amazonaws.com`; sin proveedor OIDC |
| `irsa_trusts_one_service_account` | la condición `sub` es exactamente `system:serviceaccount:shipping:shipping-service-java-service`; sin asociaciones |
| `least_privilege_and_no_static_credentials` | el consumidor no tiene `rds-db:connect` ni `WriteData`; el productor no tiene `ReadData` ni recursos `*`; RDS con secreto gestionado, IAM, cifrado y privado; sin contraseña; MSK solo IAM |
| `aws_requires_the_cluster_inputs` | sin `vpc_id`, la precondición falla (`expect_failures`) |
| `lag_monitor_reads_offsets_only_and_no_local_users` | el colector solo tiene `Connect`, `DescribeTopic`, `DescribeGroup`; no hay usuarios IAM en AWS |

**`rules.test.yaml` en detalle:** cada escenario alimenta series sintéticas minuto a minuto
(`'0+1000x90'` = +1000 eventos por minuto durante 90 minutos) y comprueba qué alertas existen en un instante.

| Escenario | Resultado esperado |
|---|---|
| servicio sano, sin series 5xx; sondas fallando | proporción 0 (no «sin datos»), ninguna alerta |
| caída brusca del 23 % tras 5 h sanas | página por 1 h/5 min a los ~20 min, no antes |
| 4 % durante 6 h | página por 6 h/30 min |
| fuga lenta del 1 % durante 7 h | nunca página; ticket por 3 d/6 h |
| 2 días sanos y un día con 2 % | solo la pareja 1 d/2 h |
| poco tráfico (60/h, mitad errores) | sin página, con ticket; a 120/h sí página |
| latencia: 60 % por encima de 500 ms 15 min | página de `http-latency` |
| consumidor: un tercio de eventos fallan | página solo del consumidor, no del productor sano |
| consumidor parado | `KafkaConsumerStalled` |
| consumidor con lag pero avanzando | nada |
| consumidor lento muy atrasado | ticket `KafkaConsumerLagHigh`, sin página |
| sin métricas del broker | ticket `KafkaLagMetricsMissing` |

### 14.2 De extremo a extremo

`make smoke` (`scripts/smoke-test.sh`) espera a que los dos Deployments estén listos y lanza un pod temporal
`curlimages/curl` **dentro** del clúster (así usa los nombres DNS internos). Cada comprobación se reintenta 24
veces cada 5 s.

| # | Comprobación | Cómo |
|---|---|---|
| 1 | app: consulta RDS + envío MSK | `GET /order` devuelve `ok ...` |
| 2 | Tempo: traza de esta ejecución | búsqueda TraceQL `GET /order` sin error desde el inicio de la prueba |
| 3 | Prometheus: métricas HTTP | `http_server_request_duration_seconds_count{http_route="/order"}` |
| 4 | Loki: log de la app | `{service_name="orders-service"} \|= "order processed"` |
| 5 | Loki: el consumidor consumió | `{service_name="shipping-service"} \|= "order shipped"` |
| 6 | Tempo: **una** traza productor → MSK → consumidor | TraceQL `{...GET /order} >> {... kind=consumer && status!=error}` |
| 7 | Prometheus: lag medido | `kafka_consumer_group_lag_sum{group="shipping-service"}` |
| 8 | Prometheus: alertas de SLO cargadas | `/api/v1/rules` contiene `SLOErrorBudgetBurnFast` |
| 9 | SLO `http-availability` calculado | `slo:sli_error:ratio_rate5m{service="orders-service"}` |
| 10 | SLO `events-availability` calculado | ídem para `shipping-service` |
| 11 | Alertmanager conectado | `/api/v1/alertmanagers` tiene uno activo |
| 12 | Grafana: dashboard aprovisionado | `"provisioned":true` |
| 13 | Grafana: el dashboard lista el servicio | `label_values(target_info, job)` contiene `/orders-service` |

El operador `>>` de TraceQL significa «descendiente de»: la comprobación 6 es la prueba de que la traza cruza
Kafka.

`make iam-test` (`scripts/test-iam.sh`) usa contenedores `amazon/aws-cli` y `postgres:16-alpine`:

| # | Comprobación |
|---|---|
| 1 | `orders-service` genera un token (`rds generate-db-auth-token`) y entra como `orders_service` |
| 2 | con la clave de `shipping-service`, el mismo login da `authentication failed` |
| 3 | la clave de `orders-service` recibe `AccessDenied` en `iam list-users` |
| 4-8 | `simulate-principal-policy` sobre el topic: productor puede escribir y no leer; consumidor puede leer y no escribir; colector de lag no puede leer |

### 14.3 Simulacros (provocan incidentes reales)

| Comando | Qué hace | Alerta esperada | Tiempo observado |
|---|---|---|---|
| `make slo-drill` | 200 peticiones, una de cada dos con `?fail=http` | `SLOErrorBudgetBurnFast` de `orders-service` / `http-availability` | 55-60 s |
| `make slo-drill MODE=event` | 200 peticiones, una de cada dos con `?fail=event` | la de `shipping-service` / `events-availability` | 60-110 s |
| `make slo-drill MODE=lag` | escala `shipping-service` a 0, envía 20 pedidos, espera, y lo restaura | `KafkaConsumerStalled` | 420-445 s |

Cómo funciona: un pod `curl` temporal genera el tráfico y consulta la API de Alertmanager cada 5 s hasta ver la
alerta **enrutada al receptor `page`** (prueba también el enrutado). En modo `lag`, un `trap ... EXIT` devuelve
el consumidor a su número de réplicas pase lo que pase.

Las alertas de SLO siguen activas un rato después (la página entre 5 y 30 minutos; el ticket, horas). Si la
página ya está activa, el simulacro HTTP o de eventos se niega a ejecutarse (`SKIP`): no probaría nada.

### 14.4 Integración continua (`.github/workflows/ci.yml`)

Se ejecuta en cada *pull request* y en cada *push* a `main`. Tres trabajos en paralelo:

| Trabajo | Pasos |
|---|---|
| `chart` | Helm 3.17.3, `test-chart.sh`, dashboards con JSON válido y `uid` |
| `slo` | `generate.py --check`, `promtool check rules`, `promtool test rules` |
| `terraform` | Terraform 1.17.3, `fmt -check`, `init -lockfile=readonly`, `validate`, `test` |

Buenas prácticas aplicadas: acciones fijadas por **hash de commit** (no por etiqueta, que puede moverse),
`permissions: contents: read`, `persist-credentials: false`, `timeout-minutes` y `concurrency` que cancela
ejecuciones antiguas de la misma rama.

**Aún no se ha ejecutado en GitHub** porque el repositorio no tiene commits.

---

## 15. Ejercicios prácticos

Cada ejercicio indica qué necesita y qué debes observar. Hazlos en orden; al terminar, deja el entorno como
estaba.

### Ejercicio 1. Lo que sabe Terraform (necesita `make aws`)

```bash
terraform -chdir=infra/terraform state list
terraform -chdir=infra/terraform state show 'aws_iam_user_policy.local["orders-service"]'
terraform -chdir=infra/terraform output -json rds_iam_usernames
```

**Observa:** la política del usuario IAM local contiene exactamente los mismos `Statement` que la del rol
`aws_iam_role_policy.workload["orders-service"]`. **Pregunta:** ¿por qué `shipping-service` no aparece en
`rds_iam_usernames`?

### Ejercicio 2. Un plan del modo AWS sin AWS (sin entorno)

```bash
terraform -chdir=infra/terraform init -backend=false
terraform -chdir=infra/terraform test -verbose
```

**Observa:** los planes de cada caso. Cambia temporalmente en el test `"kafka-cluster:WriteData"` por
`"kafka-cluster:Connect"` en el caso de mínimo privilegio y vuelve a ejecutar: debe fallar. Deshaz el cambio.

### Ejercicio 3. Entrar en RDS a mano con un token (necesita `make aws`)

Repite a mano lo que hace `test-iam.sh`:

```bash
TF="terraform -chdir=infra/terraform"
keys=$($TF output -json local_access_keys)
id=$(jq -r '."orders-service".id' <<<"$keys"); secret=$(jq -r '."orders-service".secret' <<<"$keys")
port=$($TF output -raw rds_iam_jdbc_url | sed -E 's#.*://[^:]+:([0-9]+)/.*#\1#')
token=$(docker run --rm --network host -e AWS_ACCESS_KEY_ID=$id -e AWS_SECRET_ACCESS_KEY=$secret \
  -e AWS_REGION=eu-west-1 amazon/aws-cli:2.43.4 --endpoint-url http://localhost:4566 \
  rds generate-db-auth-token --hostname host.minikube.internal --port $port --username orders_service)
echo "$token" | tr '&' '\n' | head      # mira la firma: X-Amz-Algorithm, X-Amz-Expires=900...
PGPASSWORD=$token docker run --rm --add-host host.minikube.internal:host-gateway -e PGPASSWORD \
  postgres:16-alpine psql "host=host.minikube.internal port=$port dbname=orders user=orders_service sslmode=require" \
  -c 'select current_user, now()'
```

**Observa:** el token es una URL firmada con caducidad de 900 s (15 min) y contiene el host, el puerto y el
usuario. Repite con las claves de `shipping-service` (`."shipping-service".id` y `.secret`): el login debe
fallar con `authentication failed`, porque su política no incluye `rds-db:connect`.

### Ejercicio 4. Renderizar el chart (sin entorno)

```bash
helm template orders-service charts/java-service \
  -f charts/java-service/examples/orders-service-local.yaml > /tmp/orders.yaml
grep -n -A1 -E 'JAVA_TOOL_OPTIONS|OTEL_RESOURCE_ATTRIBUTES|SPRING_DATASOURCE_DRIVERCLASSNAME' /tmp/orders.yaml
```

Repite con `--set aws.identity.mode=pod-identity` más los valores EKS que usa `test-chart.sh` (variable `POD`)
y compara: aparece la `ServiceAccount`, desaparecen los `secretKeyRef` y aparece `SASL_SSL`.

### Ejercicio 5. Romper los guardrails (sin entorno)

```bash
helm template x charts/java-service -f charts/java-service/examples/orders-service-local.yaml --set image.tag=latest
helm template x charts/java-service -f charts/java-service/examples/orders-service-local.yaml --set env.OTEL_SERVICE_NAME=otro
helm template x charts/java-service -f charts/java-service/examples/orders-service-local.yaml --set observabilty.enabled=false
helm template x charts/java-service -f charts/java-service/examples/orders-service-local.yaml --set environment=prod
```

**Observa:** cada mensaje indica la ruta del valor y la regla incumplida. Busca esa regla en
`values.schema.json`.

### Ejercicio 6. El botón de emergencia (necesita `make app`)

```bash
helm -n orders upgrade orders-service charts/java-service \
  -f charts/java-service/examples/orders-service-local.yaml --set observability.enabled=false
kubectl -n orders get deploy orders-service-java-service -o yaml | grep -E 'otel-agent|javaagent'
```

**Observa:** la anotación pasa a `disabled`, no hay initContainer y las nuevas peticiones no generan trazas.
**Restaura:** `make app`.

### Ejercicio 7. Seguir una petición (necesita `make up`)

1. Port-forward de Grafana y de `orders-service` (§5.7), y envía 5 peticiones.
2. Explore → Tempo → `{resource.service.name="orders-service"}`: abre una traza. Identifica los spans
   `GET /order`, la consulta SQL, `orders publish` y `orders process` (este último de `shipping-service`).
3. Desde el span de `shipping-service`, usa *Logs for this span*: debe aparecer `order shipped`.
4. Mira los atributos de recurso del span: `k8s.pod.name`, `service.namespace`, `service.version`.

### Ejercicio 8. PromQL paso a paso (necesita `make up`)

En Explore → Prometheus, ejecuta y entiende cada una:

```promql
http_server_request_duration_seconds_count                       # contadores en bruto: mira la etiqueta job
rate(http_server_request_duration_seconds_count[5m])             # peticiones por segundo
sum by (job) (rate(http_server_request_duration_seconds_count[5m]))
target_info                                                      # atributos de recurso no promovidos
slo:sli_error:ratio_rate5m                                       # proporción de error por servicio y SLO
slo:sli_error:ratio_rate1h / on (slo) group_left () (1 - slo:objective:ratio)   # ¡burn rate en 1 h!
kafka_consumer_group_lag_sum
```

### Ejercicio 9. Ver el lag crecer (necesita `make up`)

```bash
kubectl -n shipping scale deploy/shipping-service-java-service --replicas=0
for i in $(seq 50); do curl -s http://localhost:8080/order >/dev/null; done   # con el port-forward de orders
```

**Observa** en el dashboard el panel de lag subir a 50 en 30-60 s. Luego
`kubectl -n shipping scale deploy/shipping-service-java-service --replicas=1` y míralo bajar a 0: el consumidor
retoma desde el offset confirmado, no se pierde nada.

### Ejercicio 10. Provocar una página (necesita `make up`)

```bash
make slo-drill
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093   # en otra terminal
```

**Observa** en <http://localhost:9093> la alerta con `severity=page`, `service=orders-service`,
`slo=http-availability`. En Prometheus → Alerts, compara `SLOErrorBudgetBurnFast` (activa) y
`SLOErrorBudgetBurnSlow`. Calcula a mano el burn rate: 50 % de errores / 0,5 % = 100.
Crea un silencio para `service="orders-service"` de 30 minutos y observa cómo la alerta pasa a silenciada.

### Ejercicio 11. Añadir un caso de prueba de reglas (sin entorno)

En `rules.test.yaml`, copia el escenario del servicio sano y cambia la serie 5xx para que falle el 10 % durante
10 minutos. Antes de ejecutar, **predice**: ¿página? ¿por qué pareja? Luego:

```bash
docker run --rm -v "$PWD/platform/observability/slo:/slo:Z" --entrypoint promtool \
  prom/prometheus:v3.16.0 test rules /slo/rules.test.yaml
```

Ajusta `exp_alerts` hasta que pase y entiende cada diferencia. Deshaz el cambio si no quieres conservarlo.

### Ejercicio 12. Cambiar un SLO correctamente (sin entorno)

Cambia en `generate.py` el objetivo de `http-latency` a `0.995`. Ejecuta `make test` **sin** regenerar:
`generate.py --check` debe fallar. Regenera, vuelve a ejecutar y mira qué pruebas de `rules.test.yaml` fallan
ahora y por qué (el umbral de la página pasa de 14,4 % a 7,2 %). Deshaz con `git checkout -- platform/` (cuando
el repositorio tenga commits) o revirtiendo el cambio a mano y regenerando.

---

## 16. Preguntas de autoevaluación

Intenta responder sin mirar; luego abre la respuesta.

<details><summary>1. ¿Por qué el agente se copia desde un initContainer en lugar de incluirlo en la imagen?</summary>

Para que la plataforma pueda actualizar o desactivar el agente cambiando un valor del chart, sin que ningún equipo
reconstruya su imagen. La versión queda fijada en un solo sitio (`observability.agent.tag`).
</details>

<details><summary>2. ¿Cómo carga la JVM el agente si el ENTRYPOINT es solo <code>java -jar /app.jar</code>?</summary>

Por la variable `JAVA_TOOL_OPTIONS`, que la JVM lee sola al arrancar e incluye `-javaagent:...`.
</details>

<details><summary>3. ¿Qué permite que una sola traza cruce Kafka?</summary>

El agente del productor escribe la cabecera `traceparent` en el mensaje y el agente del consumidor la lee para
crear el span `process` como hijo, con el mismo `trace_id`.
</details>

<details><summary>4. ¿Por qué un consumidor parado no dispara las alertas de SLO?</summary>

Porque no procesa mensajes: no hay spans `CONSUMER`, ni buenos ni malos. Sin eventos no hay proporción de error.
Por eso existen las alertas de lag, medidas en el broker.
</details>

<details><summary>5. Con un objetivo del 99 %, ¿qué proporción de errores en la última hora (y en 5 minutos) dispara la página rápida?</summary>

14,4 × 1 % = 14,4 %, en ambas ventanas, y además al menos 100 eventos en la última hora.
</details>

<details><summary>6. ¿Para qué sirve <code>or (total * 0)</code> en las reglas de disponibilidad?</summary>

Si un servicio nunca ha devuelto un 5xx, la serie de errores no existe y la división daría «sin datos». Con el
`or`, se usa una serie con valor 0 y la proporción es 0.
</details>

<details><summary>7. ¿Por qué el SLO de latencia de eventos usa 512 ms y no 500 ms?</summary>

Porque los buckets del histograma de span metrics de Tempo son potencias de dos; 0,512 s es un límite de bucket y
0,5 s no. El umbral tiene que coincidir con un bucket para que la proporción sea exacta.
</details>

<details><summary>8. ¿Qué pasaría si un equipo pusiera <code>consumerGroup: shipping</code> en lugar de <code>shipping-service</code>?</summary>

El panel de lag (filtra `group="$service"`) y las alertas de lag asociarían el lag a un «servicio» `shipping`
que no existe en el resto del dashboard. En EKS, además, la política IAM solo permite el grupo
`shipping-service` y el consumidor no podría unirse a su grupo.
</details>

<details><summary>9. En local, ¿qué controles IAM se aplican de verdad y cuál no?</summary>

Se aplican la API de AWS (Floci con `IAM_ENFORCEMENT`) y el login a RDS con `rds-db:connect`. No se aplican los
permisos de Kafka: Redpanda no tiene autenticación; las políticas solo se simulan.
</details>

<details><summary>10. ¿Por qué el nombre de la ServiceAccount importa tanto en EKS?</summary>

Porque el rol IAM confía en una ServiceAccount concreta (asociación de Pod Identity o condición `sub` en IRSA).
Si el chart creara otro nombre, el pod no recibiría credenciales.
</details>

<details><summary>11. ¿Qué haría la CI si alguien edita a mano <code>rules.yaml</code>?</summary>

`generate.py --check` fallaría porque el fichero ya no coincide con lo que genera el script.
</details>

<details><summary>12. ¿Por qué <code>job</code> vale <code>orders/orders-service</code>?</summary>

Prometheus construye `job` como `<service.namespace>/<service.name>` al recibir OTLP, y el chart pone
`service.namespace` = equipo (`orders`) y `service.name` = release.
</details>

<details><summary>13. ¿Por qué <code>.join()</code> en <code>kafka.sendDefault(...)</code>?</summary>

Para esperar la confirmación del broker: si el envío falla, la petición falla con 500 y el SLO lo ve. Sin él, la
app respondería «ok» aunque el mensaje se perdiera.
</details>

<details><summary>14. ¿Por qué el colector de lag es un despliegue aparte y con una sola réplica?</summary>

Aparte, para que un problema con el broker no afecte a la telemetría de las aplicaciones. Una sola réplica,
porque dos medirían lo mismo y duplicarían cada serie.
</details>

<details><summary>15. Tras reiniciar el portátil, Terraform falla. ¿Por qué y qué haces?</summary>

Floci no conserva RDS, MSK ni IAM al reiniciarse, pero el estado de Terraform sigue describiéndolos.
`make down && make up`.
</details>

---

## 17. Problemas encontrados y soluciones

| Síntoma | Causa | Solución | Lección |
|---|---|---|---|
| El broker anunciaba un nombre de contenedor inalcanzable desde los pods | red de Docker distinta de la de minikube | `FLOCI_SERVICES_MSK_BOOTSTRAP_HOSTNAME` | en Kafka importa la dirección *anunciada* |
| `pattern must be a valid regex` | las expresiones de Helm (Go RE2) no admiten *lookahead* | `pattern` + `not` | probar el esquema con `helm lint` |
| `terraform test` fallaba en el caso negativo | un argumento obligatorio nulo daba error antes de la precondición | el caso anula `vpc_id` | |
| `ranges only allowed for vector selectors` | `label_replace` dentro de una función de rango | aplicarlo por fuera | |
| `spec.ports: Required value` al instalar el colector de lag | todos los puertos desactivados | `service.enabled: false` | |
| El lag no aparecía, aunque las pruebas de reglas pasaban | Prometheus añadía el sufijo `_ratio` por la unidad `1` | cambiar la unidad en el colector | las pruebas con series sintéticas no validan los nombres reales; hace falta el smoke test |
| `make test` fallaba en un clon limpio | faltaba `terraform init` | añadido al objetivo `test` | probar desde cero |
| `make down` dejaba volúmenes Docker | no se borraban | borra los que figuran en el estado de Terraform | |
| Fedora instala Helm 4, el proyecto se probó con Helm 3 | versión del repositorio | reconstrucción completa probada con Helm 4.2.2 | |
| Reiniciar Floci deja la infraestructura vacía | Floci no conserva estos recursos | `make down && make up` | |

Al arrancar, los colectores pueden registrar `connection refused` (o descartar un primer lote) mientras
Prometheus o Tempo todavía inician. Después se estabiliza.

---

## 18. Limitaciones

**Frente a AWS real**

- `target=aws` nunca se ha ejecutado. El intercambio de tokens, IAM en MSK y RDS y la creación del usuario de BD
  están sin probar.
- No se crea el clúster EKS ni la VPC.
- El colector de lag **no está configurado para MSK con IAM**: Terraform crea su rol, pero faltan la
  configuración SASL (`AWS_MSK_IAM_OAUTHBEARER`), los brokers y la anotación de IRSA.
- `sslmode=require` cifra la conexión a RDS pero no verifica el certificado del servidor; en producción conviene
  `verify-full` con la CA de RDS.
- `GRANT CREATE ON SCHEMA public` permite crear tablas; en producción conviene separar migraciones y ejecución.
- No hay backend remoto para el estado de Terraform.

**Del entorno local**

- MSK es Redpanda sin autenticación ni TLS: los permisos de Kafka no se aplican.
- `local-iam` usa claves de larga duración en un Secret.
- Los puertos de RDS y MSK escuchan en todas las interfaces: no usar en redes no confiables.
- Grafana `admin/admin`, una réplica de todo, muestreo al 100 %, retención corta.

**De la observabilidad**

- Las métricas de consumidores salen de las trazas: con muestreo inferior al 100 % quedan por debajo de la realidad.
- Un consumidor que nunca ha confirmado un offset no genera lag.
- Un servicio sin tráfico no genera SLI.
- No hay alertas de saturación (CPU, memoria, conexiones).
- Los receptores de Alertmanager están vacíos.

**De la plataforma**

- Una sola base de datos compartida y un solo topic por defecto.
- Sin autoescalado, `PodDisruptionBudget` ni `NetworkPolicy`.
- `make app` reutiliza la etiqueta de la imagen: tras cambiar el código hay que subir `image.tag`.

---

## 19. Cómo evolucionar la plataforma

### 19.1 Añadir un servicio

1. Crear la aplicación respetando el [contrato](#104-contrato-con-los-equipos) y su `Dockerfile`, en
   `examples/<release>/`.
2. Añadirlo a `workloads` en Terraform (`namespace`, `rds`, `msk`).
3. Crear `charts/java-service/examples/<release>-local.yaml` (si consume, `consumerGroup: <release>`).
4. Añadir `<release>:<namespace>:<componentes>` a `SERVICES` en el `Makefile`.
5. `make aws app smoke`.

El dashboard y los SLOs aparecen solos. Un servicio con base de datos usa hoy la base `orders`; para separar
datos hay que ampliar Terraform.

### 19.2 Actualizar el agente o un componente

El agente instrumenta el código en ejecución: tratar un cambio de versión como un cambio en producción. Cambiar
una versión, `make test`, `make up`, `make smoke` y los tres simulacros.

### 19.3 Pasar a AWS real

Usar un estado separado y una máquina con acceso a la VPC (con `aws`, `psql` y `jq`):

```bash
terraform -chdir=infra/terraform workspace new aws
terraform -chdir=infra/terraform apply -var target=aws -var vpc_id=<vpc> \
  -var 'private_subnet_ids=["<a>","<b>","<c>"]' -var eks_cluster_name=<cluster> \
  -var eks_node_security_group_id=<sg>
terraform -chdir=infra/terraform output -json helm_values | jq '."orders-service"' > orders-aws.json
helm upgrade --install orders-service charts/java-service -n orders --create-namespace \
  -f charts/java-service/examples/orders-service-local.yaml -f orders-aws.json \
  --set environment=aws --set image.repository=<registro>/orders-service
```

- El segundo `-f` sobrescribe el bloque `aws` del primero (modo, URL, usuario, brokers); `--set environment=aws`
  es obligatorio porque `local-iam` ya no aplica y el esquema lo exige.
- Pod Identity requiere el complemento `eks-pod-identity-agent`. Para IRSA, añadir
  `-var identity_mode=irsa -var oidc_issuer_url=<emisor>`.
- Volver a local con `terraform -chdir=infra/terraform workspace select default`.

### 19.4 Trabajo pendiente, por prioridad

1. Primer despliegue en una cuenta AWS de pruebas.
2. Colector de lag con IAM en EKS.
3. Conectar los receptores de Alertmanager.
4. Primer commit en GitHub y CI en verde.
5. TLS verificado a RDS y separación de permisos de migración.
6. Autoescalado, `PodDisruptionBudget`, `NetworkPolicy`, alertas de saturación.
7. Almacenamiento persistente y alta disponibilidad de la observabilidad.

---

## 20. Resolución de problemas

### 20.1 Método

Cuando algo falla, sigue la cadena de dependencias de abajo arriba:

```mermaid
flowchart LR
  a["Docker / Floci"] --> b["Terraform (estado)"] --> c["Secrets"] --> d["Pod arranca"] --> e["App responde"] --> f["Telemetría llega"] --> g["Reglas / alertas"]
```

Comandos que responden casi siempre:

```bash
kubectl -n <ns> get pods                                  # ¿estado?
kubectl -n <ns> describe pod <pod>                        # eventos: Secrets, imagen, sondas
kubectl -n <ns> logs deploy/<release>-java-service -c app # la aplicación
kubectl -n <ns> logs deploy/<release>-java-service -c otel-agent   # la copia del agente (vacío si fue bien)
kubectl -n observability logs deploy/otel-collector       # ¿llega la telemetría?
docker ps                                                 # ¿siguen vivos Floci, PostgreSQL y Redpanda?
```

### 20.2 Síntomas conocidos

| Síntoma | Qué hacer |
|---|---|
| `missing: ...` al ejecutar `make up` | instalar la herramienta (§5.0) |
| `port is already allocated` (4566, 7001, 9300) | parar el otro proceso o emulador (`ss -ltnp`) |
| Terraform falla con recursos «no encontrados» | Floci se reinició: `make down && make up` |
| `terraform output ... is empty` | no hay estado: `make aws` |
| Pod en `CreateContainerConfigError` | faltan los Secrets: `make app` |
| `ImagePullBackOff` | la imagen no está en minikube: `make app` |
| Pod en `Pending` | falta CPU o memoria: `kubectl describe pod`; revisa `CPUS` y `MEMORY` |
| Reinicios por la sonda *startup* | la app no arranca en 150 s: mira sus logs (conexión a RDS o Kafka) |
| `OOMKilled` | subir `resources.limits.memory` |
| `password authentication failed` | `make iam-test`; comprobar usuario IAM, política y rol de BD |
| Pods que no llegan a RDS o MSK | comprobar `docker ps` y el firewall del anfitrión |
| El consumidor no procesa | `kubectl -n shipping logs deploy/shipping-service-java-service -c app` |
| No hay trazas en Tempo | `-c app` debe mostrar `Picked up JAVA_TOOL_OPTIONS`; mira los logs del colector |
| Sin lag en Grafana | `kubectl -n observability logs deploy/kafka-lag-collector` |
| `make slo-drill` dice `SKIP` | la página anterior sigue activa: espera hasta 30 minutos |
| `DEPRECATED: The legacy builder` | aviso al construir imágenes; no es un error |
| Los colectores registran `connection refused` al instalar | los backends aún arrancan; se estabiliza solo |

---

## 21. Versiones

| Componente | Versión |
|---|---|
| Fedora (kernel) | 44 (7.3.6) |
| Docker | 29.10.1 |
| minikube / Kubernetes | 1.32.0 / 1.28.3 |
| Terraform / proveedor AWS / random | 1.17.3 / 6.75.0 / 3.9.1 |
| Helm | 3.17.3 y 4.2.2 (CI: 3.17.3) |
| Floci | 2.6.0 |
| Redpanda | v26.3.1 |
| PostgreSQL (RDS emulado) | 16 |
| Java / Spring Boot | 21 / 3.4.1 |
| Agente OpenTelemetry | 2.11.0 |
| AWS JDBC Wrapper / MSK IAM auth / SDK | 2.5.4 / 2.3.2 / 2.29.52 |
| Prometheus / Loki / Tempo / Grafana / Collector | 3.16.0 / 3.6.20 / 3.1.1 / 13.3.2 / 0.166.0 |
| Imágenes de prueba | `curlimages/curl:8.11.1`, `amazon/aws-cli:2.43.4`, `postgres:16-alpine`, `kubeconform:v0.6.7` |

Consumo observado en reposo: nodo de minikube ~2,3 GiB (límite 8 GiB), Floci ~80 MiB, Redpanda ~110 MiB,
PostgreSQL ~45 MiB.
