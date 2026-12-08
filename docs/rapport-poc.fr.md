# Golden Path Java sur EKS · Document de référence et guide de formation

> État au 8 décembre 2026. Version espagnole : [informe-poc.es.md](informe-poc.es.md).
> Résumé rapide en anglais : [README](../README.md). Runbooks : [slo-burn](runbooks/slo-burn.md) ·
> [consumer-lag](runbooks/consumer-lag.md).

Ce document explique **tout** le dépôt : ce que fait chaque fichier, pourquoi il a été conçu ainsi, comment
le vérifier de ses propres yeux et quels exercices faire pour l'apprendre. Il est pensé pour être lu avec le
code ouvert à côté.

## Sommaire

0. [Comment étudier avec ce document](#0-comment-étudier-avec-ce-document)
1. [De quoi s'agit-il et à quoi cela sert](#1-de-quoi-sagit-il-et-à-quoi-cela-sert)
2. [Notions pour débutants](#2-notions-pour-débutants)
3. [Architecture](#3-architecture)
4. [Structure du dépôt, fichier par fichier](#4-structure-du-dépôt-fichier-par-fichier)
5. [Mise en route pas à pas](#5-mise-en-route-pas-à-pas)
6. [Le Makefile de l'intérieur](#6-le-makefile-de-lintérieur)
7. [Infrastructure : Floci et Terraform](#7-infrastructure--floci-et-terraform)
8. [Identité et permissions (IAM)](#8-identité-et-permissions-iam)
9. [Le chart Helm `java-service`](#9-le-chart-helm-java-service)
10. [Les applications d'exemple](#10-les-applications-dexemple)
11. [Observabilité](#11-observabilité)
12. [SLO, alertes et lag](#12-slo-alertes-et-lag)
13. [Paramétrage complet](#13-paramétrage-complet)
14. [Tests](#14-tests)
15. [Exercices pratiques](#15-exercices-pratiques)
16. [Questions d'auto-évaluation](#16-questions-dauto-évaluation)
17. [Problèmes rencontrés et solutions](#17-problèmes-rencontrés-et-solutions)
18. [Limites](#18-limites)
19. [Faire évoluer la plateforme](#19-faire-évoluer-la-plateforme)
20. [Dépannage](#20-dépannage)
21. [Versions](#21-versions)

---

## 0. Comment étudier avec ce document

### 0.1 Parcours d'apprentissage recommandé

Chaque étape s'appuie sur la précédente. Il n'est pas nécessaire d'en terminer une pour regarder la suivante,
mais l'ordre évite de rencontrer des termes non expliqués.

| Étape | Lire | Faire | Vous saurez |
|---|---|---|---|
| 1. Vue d'ensemble | §1, §2, §3 | redessiner de mémoire le schéma du §3.1 | quelles pièces existent et comment elles communiquent |
| 2. Démarrer | §5, §6 | `make up` en suivant chaque étape avec ses vérifications | monter et détruire l'environnement |
| 3. Infrastructure | §7 | exercices 1 et 2 (§15) | ce que crée Terraform et comment les données arrivent dans Kubernetes |
| 4. Sécurité | §8 | exercice 3 | comment se connecter à RDS sans mot de passe |
| 5. Déploiement | §9, §10 | exercices 4, 5 et 6 | ce que génère le chart et comment l'agent est injecté |
| 6. Télémétrie | §11 | exercices 7, 8 et 9 | suivre une requête dans les traces, métriques et logs |
| 7. Fiabilité | §12 | exercices 10 et 11 | lire un SLO, calculer un burn rate et déclencher une alerte |
| 8. Qualité | §14 | exercice 12 | ce que vérifie chaque test et comment en ajouter un |
| 9. Révision | §16 | répondre sans regarder | repérer ce que vous ne maîtrisez pas encore |

### 0.2 Conventions

- `make <cible>` s'exécute depuis la racine du dépôt.
- `<release>` est le nom de l'installation Helm (`orders-service` ou `shipping-service`) ; `<namespace>`
  vaut `orders` ou `shipping`.
- Le nom des objets Kubernetes d'un service est `<release>-java-service` (voir §9.2) : par exemple
  `deploy/orders-service-java-service`.
- Un bloc « **Vérifiez-le** » contient une commande à lancer, environnement démarré, pour constater de vos
  propres yeux ce qui vient d'être expliqué.

---

## 1. De quoi s'agit-il et à quoi cela sert

Un **Golden Path** (« chemin pavé ») est une façon recommandée et déjà préparée de mettre un service en
production. L'équipe plateforme résout une fois ce dont toutes les équipes ont besoin (déploiement, sécurité,
observabilité, alertes) et chaque équipe de développement n'écrit que son code et un fichier de quelques lignes.

L'idée n'est pas d'interdire d'autres chemins, mais de faire du chemin recommandé **le plus confortable** : une
équipe qui le suit obtient sans effort sécurité, traces, tableau de bord et alertes. Si elle en sort, elle
devra construire tout cela elle-même.

Cette PoC (preuve de concept) le fait pour des microservices **Java / Spring Boot** qui utilisent :

- une base de données **Amazon RDS PostgreSQL** ;
- un bus de messages **Amazon MSK** (Apache Kafka géré par AWS) ;
- l'orchestrateur **Amazon EKS** (Kubernetes géré par AWS).

Tout s'exécute sur un portable Linux (Fedora, 32 Go) : **Floci** imite AWS et **minikube** imite EKS. Aucun
compte AWS n'est nécessaire et aucun coût n'est généré.

Le projet `java-aks-golden-path` (la même idée sur Azure) a servi de référence : structure des dossiers,
`Makefile`, stack d'observabilité, tableau de bord RED et les quatre SLO.

### 1.1 Ce qu'une équipe obtient sans rien faire

| Capacité | Comment | Où le voir |
|---|---|---|
| Traces, métriques et logs | un agent est injecté au démarrage du pod ; le code ne change pas | Grafana → Explore |
| Une trace qui traverse les services et Kafka | l'agent propage le contexte dans les en-têtes Kafka (`traceparent`) | Tempo |
| Tableau de bord des requêtes, erreurs et durées | un tableau de bord générique qui liste tous les services | Grafana → Golden Path |
| 4 SLO avec alertes | règles Prometheus génériques : toute série au format attendu est prise en compte | Prometheus → Alerts |
| Alerte de consommateur arrêté | le lag est mesuré sur le broker, pas dans le consommateur | Alertmanager |
| Configuration sûre | un schéma JSON rejette les erreurs avant le déploiement | `helm install` échoue |
| Identifiants hors du code | Secrets en local ; rôles IAM sur EKS | `kubectl get secret` |
| Conteneur durci | non root, système de fichiers en lecture seule, sans capacités Linux | `kubectl get pod -o yaml` |

### 1.2 Ce que fait l'équipe de développement et ce que fait la plateforme

```mermaid
flowchart LR
  subgraph dev["Équipe de développement"]
    code["Code Spring Boot<br/>(sans télémétrie)"]
    df["Dockerfile"]
    vals["values.yaml<br/>(~10 lignes)"]
  end
  subgraph plat["Équipe plateforme"]
    chart["chart java-service<br/>+ schéma"]
    tf["Terraform<br/>(RDS, MSK, IAM)"]
    obs["Observabilité<br/>+ SLO + tableau de bord"]
  end
  code --> df
  df --> img["image"]
  img --> chart
  vals --> chart
  tf --> chart
  chart --> pod["pod avec agent,<br/>identifiants et sondes"]
  pod --> obs
```

### 1.3 Ce qui a été testé et ce qui ne l'a pas été

- **Réellement testé :** tout l'environnement local, de bout en bout (13 vérifications de `make smoke`,
  8 de `make iam-test` et les trois exercices d'incident).
- **Seulement simulé :** le mode AWS réel (`target = "aws"`). Il est validé avec un fournisseur Terraform
  factice (`terraform test`) et en générant le chart dans les modes EKS. **Il n'a jamais été exécuté sur un
  compte AWS.**

---

## 2. Notions pour débutants

Si un terme de ce document ne vous dit rien, il est ici. Ils sont regroupés par thème.

### 2.1 Conteneurs et Kubernetes

| Terme | Explication simple |
|---|---|
| Image | modèle en lecture seule contenant un programme et tout ce dont il a besoin (système de base, JVM, `.jar`) |
| Conteneur | une image en cours d'exécution, isolée du reste du système (Docker l'exécute) |
| Docker Compose | outil pour démarrer plusieurs conteneurs décrits dans un YAML (`compose.yaml`) |
| Kubernetes | système qui démarre, surveille et redémarre des conteneurs sur un groupe de machines |
| minikube | un Kubernetes mono-machine pour le développement ; ici il joue le rôle d'EKS |
| Profil minikube | un cluster minikube nommé ; il peut y en avoir plusieurs sur la même machine |
| Nœud | machine (réelle ou virtuelle) où tournent les pods |
| Pod | l'unité de Kubernetes : un ou plusieurs conteneurs qui partagent réseau et volumes |
| initContainer | conteneur qui s'exécute et se termine **avant** le démarrage de l'application |
| Deployment | objet qui maintient N copies identiques d'un pod et gère les mises à jour |
| ReplicaSet | ce que crée un Deployment pour chaque version ; `revisionHistoryLimit` indique combien en conserver |
| Service | nom DNS stable et répartiteur interne devant les pods (`<svc>.<ns>.svc.cluster.local`) |
| Namespace | dossier logique à l'intérieur du cluster pour séparer les choses |
| Secret | objet Kubernetes pour stocker des données sensibles (encodées en base64, non chiffrées par défaut) |
| ConfigMap | comme un Secret mais pour des données non sensibles ; ici il contient le tableau de bord Grafana |
| ServiceAccount | l'identité d'un pod dans Kubernetes |
| Downward API | moyen pour un pod de lire ses propres données (nom, namespace, nœud) en variables d'environnement |
| Sonde (probe) | requête périodique de Kubernetes au conteneur : *startup* (a-t-il démarré ?), *liveness* (est-il vivant ?), *readiness* (peut-il recevoir du trafic ?) |
| `emptyDir` | volume vide qui vit aussi longtemps que le pod |
| `securityContext` | restrictions de sécurité du pod ou du conteneur (utilisateur, capacités, etc.) |
| `port-forward` | tunnel temporaire d'un port de votre machine vers un Service ou un pod du cluster |
| Contexte `kubectl` | le cluster auquel parle `kubectl` ; minikube en crée un portant le nom du profil |

### 2.2 Helm

| Terme | Explication simple |
|---|---|
| Helm | gestionnaire de paquets de Kubernetes |
| Chart | modèle paramétrable de manifestes Kubernetes |
| Release | une installation donnée d'un chart, avec un nom (`orders-service`) |
| Values | les paramètres du chart ; `values.yaml` contient les valeurs par défaut et `-f fichier` les surcharge |
| `values.schema.json` | schéma JSON que Helm vérifie **avant** le rendu ; en cas d'échec, rien n'est installé |
| Template / `_helpers.tpl` | fichiers en syntaxe Go template (`{{ ... }}`) ; les helpers sont des fonctions réutilisables |
| `helm template` | génère le YAML du chart sans toucher au cluster (utile pour apprendre et pour les tests) |
| `helm upgrade --install` | installe si absent, met à jour si présent : idempotent |
| `NOTES.txt` | texte que Helm affiche à la fin de l'installation |

### 2.3 Infrastructure et AWS

| Terme | Explication simple |
|---|---|
| Terraform | décrit l'infrastructure dans des fichiers `.tf` et la crée, modifie ou supprime |
| Fournisseur (provider) | plugin Terraform pour parler à une API (ici `aws` et `random`) |
| État Terraform | fichier (`terraform.tfstate`) où Terraform note ce qu'il a créé |
| Workspace | état indépendant dans le même répertoire (`default` en local, `aws` réel) |
| `terraform_data` + `local-exec` | ressource qui exécute une commande shell ; ici `rpk` et `psql` |
| Émulateur | programme qui se comporte comme un service cloud, mais en local |
| Floci | émulateur AWS qui, pour RDS et MSK, démarre de vrais conteneurs (PostgreSQL, Redpanda) |
| VPC / sous-réseau | réseau privé dans AWS / portion de ce réseau dans une zone de disponibilité |
| Security group | pare-feu AWS associé à des ressources |
| RDS | base de données gérée par AWS |
| MSK | Kafka géré par AWS |
| Redpanda | broker compatible avec le protocole Kafka ; ici il joue le rôle de MSK |
| ARN | identifiant unique d'une ressource AWS : `arn:aws:<service>:<région>:<compte>:<ressource>` |
| IAM | le système de permissions d'AWS : utilisateurs, rôles et politiques |
| Utilisateur IAM | identité avec des clés d'accès de longue durée |
| Rôle IAM | identité sans clés propres ; qui l'« assume » reçoit des identifiants temporaires |
| Politique de confiance | dit **qui** peut assumer un rôle |
| Politique de permissions | dit **ce que** peut faire celui qui détient le rôle |
| STS | service AWS qui délivre des identifiants temporaires |
| IRSA | *IAM Roles for Service Accounts* : le pod échange un jeton OIDC de sa ServiceAccount contre les identifiants du rôle |
| Pod Identity | système plus récent d'EKS : une « association » relie ServiceAccount et rôle ; un agent du nœud délivre les identifiants |
| OIDC | standard d'identité ; le cluster EKS signe des jetons qu'AWS peut vérifier |
| Authentification IAM sur RDS | au lieu d'un mot de passe, le client envoie un jeton signé SigV4 valable 15 minutes |
| SigV4 | algorithme avec lequel AWS signe les requêtes à partir des clés |
| Secrets Manager | service AWS qui stocke des secrets ; RDS peut y conserver le mot de passe administrateur |

### 2.4 Kafka

| Terme | Explication simple |
|---|---|
| Kafka | journal de messages distribué ; les messages sont conservés et lus dans l'ordre |
| Broker | serveur Kafka |
| Bootstrap servers | liste de brokers que le client contacte en premier pour découvrir les autres |
| Adresse annoncée | l'adresse que le broker **indique** aux clients ; elle doit être joignable par eux |
| Topic | canal nommé où l'on publie des messages |
| Partition | morceau d'un topic ; le parallélisme maximal d'un groupe de consommateurs est le nombre de partitions |
| Producteur / consommateur | celui qui envoie / celui qui lit des messages |
| Groupe de consommateurs | ensemble de consommateurs qui se répartissent les partitions ; Kafka conserve sa position |
| Offset | position d'un message dans une partition ; l'*offset validé* indique jusqu'où le groupe a lu |
| Lag | messages en attente de lecture : dernier offset du topic − offset validé du groupe |
| En-têtes (headers) | métadonnées d'un message ; l'agent OTel y écrit le contexte de trace |
| `auto-offset-reset=earliest` | un nouveau groupe commence à lire depuis le début du topic |
| DLT | *Dead Letter Topic* : topic où l'on dépose les messages qui n'ont pas pu être traités |
| `rpk` | la CLI de Redpanda |

### 2.5 Observabilité

| Terme | Explication simple |
|---|---|
| Télémétrie | données qu'un programme émet sur lui-même : traces, métriques et logs |
| OpenTelemetry (OTel) | standard ouvert pour émettre de la télémétrie |
| Agent Java OTel | `.jar` qui, via `-javaagent`, modifie le bytecode au chargement pour mesurer HTTP, JDBC, Kafka, etc. |
| OTLP | le protocole d'OpenTelemetry (ports 4317 gRPC et 4318 HTTP) |
| Collecteur OTel | service qui reçoit, transforme et réexpédie la télémétrie (*receivers → processors → exporters*) |
| Trace / span | le parcours d'une requête ; chaque étape est un *span* avec début, durée et statut |
| Contexte de trace | `trace_id` + `span_id` qui circulent entre services (en-tête W3C `traceparent`) |
| Type de span (*kind*) | `SERVER`, `CLIENT`, `PRODUCER`, `CONSUMER` ou `INTERNAL` |
| Attributs de ressource | étiquettes décrivant l'émetteur (`service.name`, `k8s.pod.name`...) |
| Échantillonnage (*sampling*) | ne conserver qu'une fraction des traces ; ici on les garde toutes (100 %) |
| Métrique | nombre au fil du temps |
| Compteur / histogramme | métrique qui ne fait que croître / métrique qui répartit les valeurs en seaux (*buckets*) |
| Bucket `le="0.5"` | combien d'observations ont été **inférieures ou égales** à 0,5 s |
| Exemplar | un `trace_id` attaché à un point d'une métrique : permet de sauter du graphique à la trace |
| Log | ligne de texte écrite par l'application |
| Prometheus | base de données de métriques et moteur de règles et d'alertes |
| PromQL | langage de requêtes de Prometheus |
| `rate(x[5m])` | vitesse moyenne de croissance d'un compteur sur les 5 dernières minutes, par seconde |
| Règle d'enregistrement | requête que Prometheus calcule périodiquement et enregistre comme nouvelle série |
| Règle d'alerte | requête qui, si elle renvoie des résultats (pendant `for`), déclenche une alerte |
| Alertmanager | reçoit les alertes de Prometheus, les regroupe et les envoie à qui de droit |
| Tempo | base de données de traces ; requêtes en TraceQL |
| Span metrics | métriques que Tempo calcule à partir des spans (appels, erreurs, durée) |
| Loki | base de données de logs ; requêtes en LogQL |
| Métadonnées structurées | paires clé-valeur d'une ligne de log Loki qui ne sont pas des labels (ici `trace_id`) |
| Grafana | interface pour visualiser et croiser métriques, traces et logs |
| LGTM | **L**oki (logs), **G**rafana (écrans), **T**empo (traces), et métriques (ici Prometheus au lieu de Mimir) |
| RED | **R**ate (trafic), **E**rrors (erreurs), **D**uration (durée) : les trois graphiques de base d'un service |

### 2.6 Fiabilité (SRE)

| Terme | Explication simple |
|---|---|
| SLI | indicateur : proportion d'événements bons (p. ex. requêtes sans 5xx / toutes les requêtes) |
| SLO | objectif pour cet indicateur sur une période (p. ex. 99,5 % sur 30 jours) |
| Budget d'erreur | ce que le SLO autorise à échouer : `1 − objectif` (0,5 % des événements) |
| Burn rate | vitesse à laquelle ce budget est consommé ; 1 = épuisé exactement en 30 jours |
| Fenêtre longue / courte | périodes sur lesquelles le burn rate est calculé ; l'alerte exige les deux |
| Page | alerte qui réveille la personne d'astreinte : agir maintenant |
| Ticket | alerte qui ne réveille personne : corriger dans la semaine |
| Runbook | procédure écrite pour répondre à une alerte |
| Silence | règle temporaire d'Alertmanager qui fait taire des alertes pendant une maintenance |
| Exercice (*drill*) | incident provoqué volontairement pour vérifier que les alertes fonctionnent |

---

## 3. Architecture

### 3.1 Vue d'ensemble (local)

```mermaid
flowchart TB
  subgraph host["Votre machine"]
    tf["Terraform"]
    subgraph docker["Docker, réseau golden-path-eks"]
      floci["Floci<br/>API AWS :4566"]
      pg[("PostgreSQL<br/>proxy RDS :7001")]
      kafka[["Redpanda = MSK<br/>:9300"]]
    end
    subgraph mk["minikube, profil golden-path-eks"]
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
  orders -- "SQL avec jeton IAM" --> pg
  orders -- produit --> kafka
  kafka -- consomme --> ship
  lag -- "lit les offsets" --> kafka
  orders -- OTLP --> col
  ship -- OTLP --> col
  col --> tempo
  col --> prom
  col --> loki
  tempo -- "métriques de spans" --> prom
  lag -- OTLP --> prom
  prom --> am
  graf --> prom
  graf --> tempo
  graf --> loki
```

### 3.2 Réseaux : qui atteint qui et pourquoi

Il existe **deux mondes réseau** distincts, et l'astuce de la PoC consiste à les relier :

| Réseau | Qui y vit | Comment on les nomme |
|---|---|---|
| Réseau Docker `golden-path-eks` | Floci, PostgreSQL, Redpanda | par nom de conteneur |
| Réseau interne de minikube | tous les pods | DNS de Kubernetes (`svc.cluster.local`) |
| Votre machine (hôte) | Terraform, `kubectl`, ports publiés | `localhost` |

- Les **pods** ne voient pas le réseau Docker. Ils atteignent la machine hôte via le nom spécial
  `host.minikube.internal`, que minikube résout vers l'IP de l'hôte. C'est pourquoi RDS (ports `7001-7010`) et
  Redpanda (`9300`) sont publiés sur l'hôte et **annoncés** sous ce nom.
- **Terraform** tourne sur votre machine et parle à Floci via `localhost:4566`. Ce port n'est publié que sur
  `127.0.0.1` : aucune autre machine du réseau ne peut appeler l'API AWS émulée.
- Terraform utilise aussi `docker exec` pour entrer dans les conteneurs PostgreSQL et Redpanda (créer
  l'utilisateur de base de données et le topic) ; il n'a donc pas besoin d'accès réseau vers eux.

**Vérifiez-le :**

```bash
docker network inspect golden-path-eks --format '{{range .Containers}}{{.Name}} {{end}}'
minikube -p golden-path-eks ssh -- grep host.minikube.internal /etc/hosts
```

### 3.3 Parcours d'une requête

```mermaid
sequenceDiagram
  participant U as Utilisateur
  participant O as orders-service
  participant DB as RDS PostgreSQL
  participant K as MSK
  participant S as shipping-service
  U->>O: GET /order
  O->>DB: SELECT now()::text
  O->>K: envoie "order <heure>" au topic orders
  K-->>O: acquittement (ack)
  O-->>U: ok <heure>
  K->>S: livre le message
  S->>S: log "order shipped"
```

Tout ce parcours apparaît comme **une seule trace** dans Tempo, sans code de traçage dans aucune application.

### 3.4 Comment cela devient une seule trace

C'est la pièce la plus « magique » de la PoC ; il vaut donc la peine de la comprendre pas à pas. L'agent Java
OpenTelemetry instrumente Spring MVC, JDBC et le client Kafka :

```mermaid
sequenceDiagram
  participant U as curl
  participant O as orders-service (agent)
  participant K as Kafka
  participant S as shipping-service (agent)
  U->>O: GET /order (sans traceparent)
  Note over O: span SERVER "GET /order"<br/>nouveau trace_id = T
  O->>O: span CLIENT "SELECT orders" (JDBC), parent = GET /order
  O->>K: span PRODUCER "orders publish"<br/>en-tête Kafka traceparent = 00-T-<span>-01
  K->>S: message avec son en-tête traceparent
  Note over S: l'agent lit l'en-tête :<br/>span CONSUMER "orders process"<br/>même trace_id = T
  S->>S: log "order shipped" avec trace_id = T
```

1. La requête HTTP arrive sans contexte : l'agent crée un nouveau `trace_id` et le span `GET /order`.
2. Chaque appel JDBC crée un span enfant (la requête SQL).
3. À l'envoi vers Kafka, l'agent crée un span *producer* et **écrit l'en-tête `traceparent`** dans le message.
4. Dans `shipping-service`, l'agent intercepte le listener, **lit cet en-tête** et crée le span *consumer*
   `process` comme enfant du span *producer* : même `trace_id`.
5. Les logs écrits à l'intérieur d'un span portent `trace_id` et `span_id` : Grafana peut donc sauter de la
   trace à ses logs.

Si le listener lève une exception, l'agent marque le span `process` avec le statut `ERROR`. C'est ce que compte
le SLO `events-availability` (§12).

**Vérifiez-le** (voir un message avec ses en-têtes) :

```bash
broker=$(docker ps --format '{{.Names}}' --filter name=floci-aws-msk | head -1)
docker exec "$broker" rpk topic consume orders --num 1 --offset end   # puis faites une requête à /order
```

Dans la sortie JSON, cherchez `headers` et, à l'intérieur, la clé `traceparent`.

### 3.5 Choix de conception

| Choix | Alternative | Raison |
|---|---|---|
| MSK (Kafka) | Kinesis | l'agent OTel propage la trace dans les en-têtes Kafka ; avec Kinesis il n'y a pas d'équivalent automatique (critère de conception, pas de test comparatif) |
| Agent via initContainer | agent dans l'image | la plateforme met à jour l'agent sans reconstruire les applications |
| `JAVA_TOOL_OPTIONS` | modifier l'`ENTRYPOINT` de l'image | la JVM lit la variable d'elle-même : fonctionne pour toute image Java |
| Un seul collecteur OTLP | chaque app envoie à chaque backend | changer un backend n'affecte pas les équipes |
| Prometheus avec récepteur OTLP | exportateur Prometheus dans chaque pod + *scrape* | aucune configuration par service, et les métriques arrivent avec les attributs de ressource |
| Métriques des consommateurs issues des spans (Tempo) | métriques du client Kafka | le span `process` porte le vrai statut d'erreur du listener |
| Collecteur de lag séparé | l'ajouter au collecteur principal | un problème de broker ne peut pas couper la télémétrie |
| Lag mesuré sur le broker | métriques du consommateur lui-même | un consommateur arrêté n'émet pas de métriques |
| Schéma qui rejette les clés inconnues | les ignorer | une faute de frappe doit faire échouer le déploiement |
| SLO générés par un script | règles écrites à la main | 4 SLO × 7 fenêtres × 2 règles = 56 règles : les écrire à la main invite aux erreurs |
| IAM local avec utilisateurs IAM | mot de passe de la base | on teste la **même politique** que sur EKS |

---

## 4. Structure du dépôt, fichier par fichier

```text
.
├── Makefile                          # une cible par étape (§6)
├── README.md                         # résumé en anglais
├── LICENSE                           # MIT
├── .gitignore                        # exclut l'état Terraform, .tfvars, target/, .idea/
├── .gitattributes                    # marque des dossiers comme "vendored" pour les statistiques GitHub
├── .github/workflows/ci.yml          # intégration continue (§14.4)
├── infra/
│   ├── floci/compose.yaml            # l'émulateur AWS (§7.1)
│   └── terraform/
│       ├── infra-floci-aws.tf        # MSK, RDS, IAM, réseau ; local et AWS (§7.2)
│       ├── create-k8s-secrets.sh     # sorties Terraform → Secrets (§7.4)
│       ├── .terraform.lock.hcl       # versions exactes des fournisseurs
│       └── tests/eks_identity.tftest.hcl   # tests du mode AWS (§14.1)
├── charts/java-service/
│   ├── Chart.yaml                    # nom et version du chart
│   ├── values.yaml                   # valeurs par défaut, commentées (§13.3)
│   ├── values.schema.json            # garde-fous (§9.7)
│   ├── templates/
│   │   ├── _helpers.tpl              # noms, labels, JAVA_TOOL_OPTIONS, attributs OTel
│   │   ├── deployment.yaml           # le pod : agent, variables, sondes, sécurité
│   │   ├── service.yaml              # Service ClusterIP
│   │   ├── serviceaccount.yaml       # seulement dans les modes EKS
│   │   └── NOTES.txt                 # message après installation
│   └── examples/                     # LA SEULE chose qu'écrit une équipe
│       ├── orders-service-local.yaml
│       └── shipping-service-local.yaml
├── examples/                         # deux applications d'exemple (§10)
│   ├── orders-service/               # pom.xml, Dockerfile, App.java
│   └── shipping-service/             # idem + application.properties
├── platform/observability/
│   ├── install.sh                    # installe toute la stack (§11.2)
│   ├── *-values.yaml                 # configuration de chaque composant
│   ├── prometheus-slo-values.yaml    # GÉNÉRÉ par slo/generate.py
│   ├── dashboards/java-service-red.json   # tableau de bord RED en tant que code
│   └── slo/
│       ├── generate.py               # définit les SLO et génère les règles (§12.6)
│       ├── rules.yaml                # GÉNÉRÉ : règles au format Prometheus
│       └── rules.test.yaml           # tests unitaires des règles
├── scripts/
│   ├── smoke-test.sh                 # 13 vérifications de bout en bout
│   ├── test-iam.sh                   # 8 vérifications de permissions
│   ├── test-chart.sh                 # tests statiques du chart
│   └── slo-drill.sh                  # exercices d'incident
└── docs/
    ├── informe-poc.es.md             # version espagnole
    ├── rapport-poc.fr.md             # ce document
    └── runbooks/                     # que faire quand une alerte se déclenche
```

| Chemin | Responsable | Quand on y touche |
|---|---|---|
| `charts/java-service/examples/*.yaml` | **équipe du service** | à la création ou modification d'un service |
| `examples/` | équipe du service (ici, exemple) | au changement de code |
| tout le reste | plateforme | au changement de la plateforme pour tous |

`.gitignore` exclut l'état Terraform parce qu'il **contient des secrets** (mot de passe administrateur et clés
IAM de l'émulateur). `.terraform.lock.hcl` est versionné : il fixe le hash exact des fournisseurs pour que tout
le monde utilise le même binaire.

---

## 5. Mise en route pas à pas

### 5.0 Prérequis

Il faut `docker` (avec `docker compose`), `minikube`, `kubectl`, `helm` (3 ou 4), `terraform` (1.7 ou plus),
`curl`, `jq`, `make` et `python3`.

Sur Fedora :

```bash
sudo dnf install helm jq make
sudo dnf install dnf-plugins-core
sudo dnf config-manager addrepo --from-repofile=https://rpm.releases.hashicorp.com/fedora/hashicorp.repo
sudo dnf install terraform
```

| Ressource | Nécessaire | Pourquoi |
|---|---|---|
| Port `4566` | libre | API de Floci |
| Ports `7001-7010` | libres | plage du proxy RDS de Floci (ici l'instance utilise le 7001) |
| Port `9300` | libre | Kafka (Redpanda) pour les pods |
| CPU / RAM | 6 CPU et 8 Go pour minikube | la stack d'observabilité est ce qui consomme le plus |
| Internet | la première fois | téléchargement des images, charts et dépendances Maven |

**Vérifiez-le :** `make tools` ne doit afficher aucun `missing`. Pour voir si un port est occupé :
`ss -ltnp | grep -E ':(4566|700[1-9]|7010|9300) '`.

### 5.1 Tout d'un coup

```bash
make up     # crée tout et lance les vérifications (la première fois est plus longue : téléchargements)
make down   # supprime tout
```

`make up` exécute dans l'ordre `tools cluster aws observability app smoke iam-test`. On peut le relancer après
un échec : chaque étape est idempotente (ce qui existe déjà n'est pas recréé).

```mermaid
flowchart LR
  tools --> cluster --> aws --> observability --> app --> smoke --> iam["iam-test"]
```

### 5.2 Étape 1 : le cluster

```bash
make cluster
```

**Ce qui se passe à l'intérieur :** si le profil `golden-path-eks` tourne déjà, seul le contexte `kubectl` est
changé (relancer `minikube start` redémarrerait tous les pods). Sinon, la cible exécute
`minikube start -p golden-path-eks --cpus 6 --memory 8g`.

**Vérifiez-le :** `kubectl config current-context` renvoie `golden-path-eks` et `kubectl get nodes` montre un
nœud `Ready`.

### 5.3 Étapes 2 et 3 : « AWS » en local

```bash
make aws
```

**Ce qui se passe à l'intérieur :**

1. `docker compose -f infra/floci/compose.yaml up -d --wait` démarre Floci et attend qu'il soit prêt.
2. `terraform init` télécharge les fournisseurs `aws` et `random`.
3. `terraform apply` crée, à peu près dans cet ordre : security group, cluster MSK (Floci démarre un conteneur
   Redpanda), instance RDS (Floci démarre un PostgreSQL ; environ une minute), le topic `orders` avec
   4 partitions (`rpk` dans le conteneur), rôles IAM, utilisateurs IAM locaux avec leurs clés et politiques, et
   l'utilisateur PostgreSQL `orders_service` avec la permission `rds_iam`.

**Vérifiez-le :**

```bash
docker ps --format '{{.Names}}'            # golden-path-floci, floci-aws-rds-..., floci-aws-msk-...
terraform -chdir=infra/terraform output    # adresses et rôles (les valeurs sensibles sont masquées)
terraform -chdir=infra/terraform state list   # tout ce que Terraform a créé
```

### 5.4 Étape 4 : l'observabilité

```bash
make observability
```

**Ce qui se passe à l'intérieur :**

1. Création du Secret `kafka-lag-collector-msk` dans le namespace `observability` avec l'adresse du broker.
2. `install.sh` ajoute quatre dépôts Helm et installe, avec des versions figées : Prometheus (+ Alertmanager et
   kube-state-metrics), Loki, Tempo, le ConfigMap du tableau de bord, Grafana, le collecteur OTel et le
   collecteur de lag.
3. Attente que tous les Deployments et StatefulSets soient déployés et que tous les pods soient `Ready`
   (jusqu'à 10 minutes par attente).

**Vérifiez-le :** `kubectl -n observability get pods` : tous `Running` et `READY` complet.
`helm -n observability list` montre les six releases.

### 5.5 Étapes 5 et 6 : les applications

```bash
make app
```

**Ce qui se passe à l'intérieur**, pour chaque service de la liste `SERVICES` du `Makefile` :

1. Lecture de `image.repository` et `image.tag` dans le fichier de valeurs du service (une seule source de
   vérité).
2. `minikube image build` construit l'image **dans** minikube : aucun registre n'est nécessaire.
3. `create-k8s-secrets.sh` crée le namespace et les Secrets dont ce service a besoin (et rien de plus).
4. `helm upgrade --install` déploie le chart avec son fichier de valeurs.

**Vérifiez-le :**

```bash
kubectl get pods -A -l app.kubernetes.io/part-of=golden-path-java   # les pods des deux services
kubectl -n orders get pod -l app.kubernetes.io/instance=orders-service \
  -o jsonpath='{.items[0].spec.initContainers[0].name}{"\n"}'   # otel-agent
helm -n orders get notes orders-service           # le message de NOTES.txt
```

### 5.6 Étape 7 : vérifier

```bash
make smoke      # 13 vérifications de bout en bout
make iam-test   # 8 vérifications de permissions
```

Chaque ligne doit commencer par `PASS`. Les vérifications de `smoke` sont retentées pendant environ 2 minutes :
les données mettent du temps à arriver (l'agent exporte les métriques toutes les 30 s, Tempo regroupe les
traces, etc.). Le détail de chaque vérification est au §14.2.

### 5.7 Observer les données

```bash
kubectl -n observability port-forward svc/grafana 3000:80        # http://localhost:3000  admin/admin
kubectl -n orders port-forward svc/orders-service-java-service 8080:80
for i in $(seq 20); do curl -s http://localhost:8080/order; echo; done
```

(Les deux `port-forward` occupent leur terminal : utilisez des terminaux différents.)

| Où dans Grafana | Requête | Ce qu'on voit |
|---|---|---|
| Dashboards → Golden Path → Java service · RED | choisir le service | trafic, erreurs, durée et lag |
| Explore → Tempo | `{resource.service.name="orders-service"}` | la trace avec SQL et Kafka |
| Explore → Tempo | `{resource.service.name="orders-service"} >> {kind=consumer}` | traces arrivées jusqu'au consommateur |
| Explore → Prometheus | `kafka_consumer_group_lag_sum` | messages en attente |
| Explore → Prometheus | `slo:sli_error:ratio_rate5m` | proportion d'erreurs de chaque SLO |
| Explore → Loki | `{service_name="shipping-service"}` | logs du consommateur |
| Explore → Loki | `{service_name="orders-service"} \| trace_id="<id>"` | logs d'une trace donnée |

Autres ports utiles :

```bash
kubectl -n observability port-forward svc/prometheus-server 9090:80            # http://localhost:9090
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093    # http://localhost:9093
```

### 5.8 Détruire

```bash
make down
```

Supprime le cluster minikube, les conteneurs créés par Floci, Floci lui-même, **uniquement** les volumes Docker
dont les identifiants figurent dans l'état Terraform de ce projet, et l'état. Détail au §6.3.

---

## 6. Le Makefile de l'intérieur

Le `Makefile` est l'interface de tout le projet. Le lire est le meilleur moyen de comprendre l'ordre des choses.

### 6.1 En-tête

```make
SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help
```

- Chaque recette s'exécute avec `bash -euo pipefail` : arrêt à la première erreur (`-e`), échec si une variable
  non définie est utilisée (`-u`), et un pipeline échoue si l'une de ses commandes échoue (`pipefail`).
- `make` sans argument affiche l'aide.
- `make help` cherche les lignes contenant `## ` et les met en forme : c'est pourquoi chaque cible porte un
  commentaire `## ...`.

### 6.2 La liste des services

```make
SERVICES := orders-service:orders:rds-iam,msk \
            shipping-service:shipping:msk
```

Format `<release>:<namespace>:<composants>`. Le producteur vient en premier pour que le topic contienne des
messages quand le consommateur démarre. Les composants indiquent quels Secrets crée `create-k8s-secrets.sh`
(§7.4).

### 6.3 Cibles

| Cible | Commandes clés | Détails à remarquer |
|---|---|---|
| `tools` | `command -v` par outil et `docker compose version` | accumule les manquants et sort en erreur à la fin |
| `cluster` | `minikube status` → `minikube start` ou `kubectl config use-context` | évite de redémarrer un cluster en marche |
| `aws` | `compose up -d --wait`, `terraform init`, `terraform apply -auto-approve` | `-input=false` pour ne jamais poser de question |
| `observability` | Secret du collecteur de lag, `install.sh`, `rollout status`, `wait --for=condition=Ready` | le Secret doit exister avant d'installer le collecteur |
| `app` | `sed` pour lire dépôt et tag, `minikube image build`, Secrets, `helm upgrade --install` | `IFS=: read` sépare les trois champs de chaque service |
| `smoke` | `scripts/smoke-test.sh` | |
| `iam-test` | `scripts/test-iam.sh` | |
| `test` | `test-chart.sh`, `terraform init -backend=false` + `terraform test`, `generate.py --check`, `promtool test rules` | n'a pas besoin de cluster ; `:Z` sur le volume sert à SELinux |
| `slo-drill` | `scripts/slo-drill.sh $(MODE)` | `$(or $(MODE),http)` : `http` par défaut |
| `down` | voir ci-dessous | le `-` devant une commande ignore son erreur |

`make down` en détail :

1. `minikube delete -p golden-path-eks`.
2. `docker ps -aq --filter network=golden-path-eks | xargs -r docker rm -f -v` : supprime les conteneurs créés
   par Floci (PostgreSQL, Redpanda) et leurs volumes anonymes. `xargs -r` ne fait rien si la liste est vide.
3. `docker compose down` : arrête et supprime Floci.
4. Cherche dans `terraform.tfstate*` les identifiants `floci-aws-msk-<hex>` et `db-<24 caractères>` et supprime
   **uniquement** les volumes Docker portant ces noms : si vous avez d'autres projets Floci sur la machine, ils
   ne sont pas touchés.
5. Supprime l'état Terraform, puisque les ressources qu'il décrivait n'existent plus.

---

## 7. Infrastructure : Floci et Terraform

### 7.1 Floci (`infra/floci/compose.yaml`)

```yaml
services:
  floci:
    image: floci/floci:2.6.0
    ports:
      - "127.0.0.1:4566:4566"
      - "7001-7010:7001-7010"
```

| Réglage | À quoi il sert |
|---|---|
| `name: golden-path-eks` | nom du projet Compose |
| `127.0.0.1:4566` | l'API n'est accessible que depuis votre machine |
| `7001-7010` | proxy RDS, accessible depuis les pods (toutes les interfaces) |
| `FLOCI_SERVICES_DOCKER_NETWORK` | les conteneurs qu'il crée vont sur le réseau `golden-path-eks` |
| `FLOCI_SERVICES_IAM_ENFORCEMENT_ENABLED` | applique les politiques IAM, y compris `rds-db:connect` |
| `FLOCI_SERVICES_RDS_ENDPOINT_HOST` | adresse annoncée par RDS ; les jetons IAM y sont liés |
| `FLOCI_SERVICES_MSK_DEFAULT_IMAGE` | version figée de Redpanda (`v26.3.1`) |
| `FLOCI_SERVICES_MSK_BOOTSTRAP_HOSTNAME` | adresse du broker que les pods peuvent atteindre |
| `/var/run/docker.sock` | Floci crée des conteneurs en parlant au Docker de votre machine |
| `security_opt: label=disable` | nécessaire avec SELinux (Fedora) pour utiliser `docker.sock` |
| `networks.default.name` | crée le réseau avec un nom fixe, celui qu'utilise Floci pour ses conteneurs |

La clé d'accès `test` (celle de Terraform) est toujours autorisée : c'est l'« administrateur » de l'émulateur.

**Pourquoi `FLOCI_SERVICES_RDS_ENDPOINT_HOST` compte-t-il ?** Un jeton IAM RDS est une URL signée qui inclut le
nom d'hôte et le port. Le serveur ne l'accepte que s'ils correspondent à sa propre adresse. Comme les pods se
connectent à `host.minikube.internal`, le jeton est généré pour ce nom et RDS doit s'annoncer sous ce nom.

**Important :** Floci perd RDS, MSK et IAM à son redémarrage (constaté). Après un redémarrage de Floci ou de la
machine : `make down && make up`.

### 7.2 Terraform (`infra/terraform/infra-floci-aws.tf`)

Un seul fichier pour deux cibles, choisies avec la variable `target`. Il est organisé en blocs :

| Bloc | Contenu |
|---|---|
| `terraform {}` | version minimale 1.7, fournisseurs `aws ~> 6.0` et `random ~> 3.6` |
| Variables | chacune avec description et, quand c'est utile, `validation` (échouer tôt) |
| `locals` | `is_emulator`, `is_aws`, `account_id`, tags communs |
| `provider "aws"` | en local : clés `test`, pas de validation des identifiants, tous les endpoints vers Floci |
| Données réseau | en local, utilise le VPC par défaut de Floci et ses deux premiers sous-réseaux |
| Réseau | security group ; sur AWS, règles d'entrée 5432 et 9098 uniquement depuis le SG des pods |
| MSK | cluster, topic (local avec `rpk`, AWS avec `aws_msk_topic`) |
| RDS | mot de passe aléatoire (local), instance, utilisateur par service |
| IAM | rôle par service, politiques, associations Pod Identity ou fournisseur OIDC |
| IAM local | utilisateur IAM + clé + politique identique à celle du rôle |
| Collecteur de lag | rôle et politique de lecture seule des offsets |
| Sorties | exactement ce que consomme le chart |

Différences selon la cible :

| Ressource | Local (`floci`) | AWS (`aws`) |
|---|---|---|
| Réseau | VPC par défaut de Floci | votre VPC et vos sous-réseaux privés |
| Security group | créé | seuls les pods accèdent à 5432 et 9098 |
| MSK | 1 broker, sans authentification | 1 broker par sous-réseau, TLS et IAM uniquement |
| Topic `orders` | créé avec `rpk` dans le conteneur | ressource `aws_msk_topic`, réplication `min(3, sous-réseaux)` |
| RDS | PostgreSQL 16, mot de passe administrateur aléatoire | mot de passe dans Secrets Manager, chiffré, sauvegardes 7 jours, protégé contre la suppression, snapshot final |
| Utilisateur de BD par service | `docker exec psql` | `psql` depuis l'intérieur du VPC |
| Rôle IAM par service | créé | créé |
| Utilisateur IAM + clé par service | créé | **n'existe pas** |
| Association Pod Identity ou fournisseur OIDC | non | oui |
| Rôle du collecteur de lag | créé | créé |

#### Détails qui méritent d'être lus dans le code

**Le topic en local.** Le Redpanda de Floci ne crée pas les topics automatiquement. La ressource
`terraform_data.floci_topic` attend jusqu'à 60 s (`30 × 2 s`) que `rpk cluster health` affiche `Healthy: true`,
et ne crée le topic que s'il n'existe pas. Le nom du conteneur provient de la première adresse de
`bootstrap_brokers` (`<conteneur>:9092,...`). Si le conteneur est recréé :
`terraform apply -replace='terraform_data.floci_topic[0]'`.

**L'utilisateur de base de données.** Il porte le nom du service avec `_` au lieu de `-` (`orders_service`).
Le SQL :

```sql
DO $$ BEGIN CREATE ROLE orders_service LOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
GRANT rds_iam TO orders_service;          -- ne peut se connecter qu'avec un jeton IAM, jamais avec un mot de passe
GRANT USAGE, CREATE ON SCHEMA public TO orders_service;
```

Le bloc `DO ... EXCEPTION` rend l'opération idempotente. Le rôle `rds_iam` est ce qui impose le jeton IAM.

**Les ARN Kafka.** Les permissions MSK portent sur des ARN dérivés de l'ARN du cluster :

```text
cluster : arn:aws:kafka:<région>:<compte>:cluster/golden-path/<uuid>
topic :   arn:aws:kafka:<région>:<compte>:topic/golden-path/<uuid>/orders
groupe :  arn:aws:kafka:<région>:<compte>:group/golden-path/<uuid>/shipping-service
```

C'est pourquoi le groupe de consommateurs **doit** porter le nom du service : la politique n'autorise que ce
groupe.

**L'adresse du broker pour les pods.** Redpanda annonce plusieurs adresses ; la sortie `msk_bootstrap_servers`
choisit celle qui commence par `host.minikube.internal:` (variable `data_plane_host`).

Sorties principales :

| Sortie | Contenu | Qui l'utilise |
|---|---|---|
| `msk_bootstrap_servers` | `host.minikube.internal:9300` (local) ou brokers IAM (AWS) | `create-k8s-secrets.sh` |
| `rds_jdbc_url`, `rds_username`, `rds_password` | connexion avec le mot de passe administrateur (mode `secrets`) | `create-k8s-secrets.sh` |
| `rds_iam_jdbc_url` | URL JDBC avec plugin IAM (local) | `create-k8s-secrets.sh`, `test-iam.sh` |
| `rds_iam_usernames` | `{"orders-service": "orders_service"}` | `create-k8s-secrets.sh` |
| `local_access_keys` (sensible) | clé de chaque utilisateur IAM local | `create-k8s-secrets.sh`, `test-iam.sh` |
| `workload_role_arns`, `lag_monitor_role_arn` | ARN des rôles | information |
| `helm_values` (AWS seulement) | valeurs du chart par service, sans secret | `helm -f` |

L'état local (`terraform.tfstate`) contient des mots de passe et des clés de l'émulateur. Il est dans
`.gitignore`.

### 7.3 L'URL JDBC avec IAM, paramètre par paramètre

```text
jdbc:aws-wrapper:postgresql://host.minikube.internal:7001/orders
  ?wrapperPlugins=iam
  &iamHost=host.minikube.internal
  &iamDefaultPort=7001
  &iamRegion=eu-west-1
  &sslmode=require
```

| Partie | Signification |
|---|---|
| `jdbc:aws-wrapper:postgresql` | utilise l'*AWS Advanced JDBC Wrapper*, qui enveloppe le pilote PostgreSQL |
| `wrapperPlugins=iam` | avant chaque connexion, génère un jeton IAM et l'utilise comme mot de passe |
| `iamHost`, `iamDefaultPort` | pour quel hôte et port le jeton est signé (doivent correspondre à ce qu'annonce RDS) |
| `iamRegion` | région utilisée pour la signature |
| `sslmode=require` | l'authentification IAM exige TLS ; chiffre mais ne vérifie pas le certificat (voir §18) |

Sur AWS l'URL est plus courte : l'hôte RDS réel est déjà le bon et la région est déduite.

### 7.4 Secrets (`create-k8s-secrets.sh`)

```bash
./infra/terraform/create-k8s-secrets.sh <release> <namespace> <composants>
```

| Composant | Secret | Clés |
|---|---|---|
| `rds-iam` | `<release>-rds` et `<release>-aws` | `url`, `username` / `access-key-id`, `secret-access-key` |
| `rds` | `<release>-rds` | `url`, `username`, `password` (administrateur ; mode `secrets`) |
| `msk` | `<release>-msk` | `bootstrap-servers` |

Détails d'implémentation :

- Crée le namespace s'il n'existe pas.
- Utilise `kubectl create secret ... --dry-run=client -o yaml | kubectl apply -f -` : l'astuce classique pour
  rendre la création d'un Secret idempotente (`create` échoue si le Secret existe ; `apply` le met à jour).
- La fonction `out` **refuse les valeurs vides** : sans état, `terraform output` n'échoue pas, il n'affiche
  simplement rien, et l'on créerait un Secret vide qui ferait échouer le pod bien plus tard et de manière
  déroutante.
- Chaque service ne reçoit que ce qu'il utilise : `shipping-service` n'a rien de la base de données.

**Vérifiez-le :**

```bash
kubectl -n orders get secrets
kubectl -n orders get secret orders-service-rds -o jsonpath='{.data.url}' | base64 -d; echo
```

---

## 8. Identité et permissions (IAM)

### 8.1 Les quatre modes (`aws.identity.mode`)

| Mode | Où | Authentification | Secrets utilisés |
|---|---|---|---|
| `local-iam` | Floci | utilisateur IAM dédié ; connexion à RDS avec un jeton IAM, sans mot de passe | `<release>-rds` (url, utilisateur), `<release>-aws` (clés), `<release>-msk` |
| `secrets` (défaut du chart) | partout | mot de passe depuis un Secret | `<release>-rds` (avec mot de passe), `<release>-msk` |
| `pod-identity` | EKS | rôle IAM via une association | aucun |
| `irsa` | EKS | rôle IAM via le fournisseur OIDC | aucun |

```mermaid
flowchart LR
  subgraph local["Local : local-iam"]
    s["Secret avec la clé de l'utilisateur IAM"] --> p1["pod"]
    p1 -- "jeton signé" --> r1[("RDS : Floci vérifie rds-db:connect")]
  end
  subgraph eks["EKS : pod-identity ou irsa"]
    sa["ServiceAccount"] --> p2["pod"]
    role["rôle IAM"] -. "identifiants temporaires" .-> p2
    p2 -- "jeton signé" --> r2[("RDS")]
  end
```

Pourquoi pas IRSA en local ? Floci ne peut pas valider les jetons des ServiceAccounts de minikube. On utilise un
utilisateur IAM avec **exactement la même politique** que le rôle EKS. On teste ainsi la politique, mais pas le
mécanisme d'obtention des identifiants.

### 8.2 Comment le pod obtient ses identifiants AWS

Le SDK AWS (utilisé par le JDBC Wrapper et par `aws-msk-iam-auth`) cherche des identifiants dans une **chaîne
par défaut**, dans l'ordre. Chaque mode remplit un maillon différent, c'est pourquoi le code de l'application
est le même dans tous les cas :

| Mode | Ce qui apparaît dans le pod | Qui le met |
|---|---|---|
| `local-iam` | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | le chart, depuis le Secret `<release>-aws` |
| `pod-identity` | `AWS_CONTAINER_CREDENTIALS_FULL_URI` et un jeton projeté | EKS, en voyant l'association de la ServiceAccount |
| `irsa` | `AWS_ROLE_ARN`, `AWS_WEB_IDENTITY_TOKEN_FILE` et un jeton projeté | le webhook d'EKS, en voyant l'annotation `eks.amazonaws.com/role-arn` |

Avec IRSA, le SDK appelle STS (`AssumeRoleWithWebIdentity`) : c'est pourquoi les applications incluent la
dépendance `sts`.

### 8.3 Se connecter à RDS avec un jeton IAM

```mermaid
sequenceDiagram
  participant App as App (JDBC Wrapper)
  participant SDK as SDK AWS
  participant RDS as RDS (PostgreSQL)
  participant IAM as IAM (Floci ou AWS)
  App->>SDK: identifiants (chaîne par défaut)
  SDK-->>App: clé d'accès
  App->>App: signature SigV4 "connect à hôte:port en tant que orders_service" (valable 15 min)
  App->>RDS: login utilisateur=orders_service, mot de passe=<jeton>, TLS
  RDS->>IAM: signature valide et politique avec rds-db:connect pour cet utilisateur ?
  IAM-->>RDS: oui / non
  RDS-->>App: connexion acceptée ou "authentication failed"
```

La permission vérifiée est exactement celle-ci (politique de `orders-service`) :

```json
{
  "Sid": "RdsIamConnect",
  "Effect": "Allow",
  "Action": ["rds-db:connect"],
  "Resource": ["arn:aws:rds-db:eu-west-1:<compte>:dbuser:<resource_id>/orders_service"]
}
```

### 8.4 Politiques de confiance (qui peut assumer le rôle)

Pod Identity (par défaut) : fait confiance au service EKS ; l'association décide quelle ServiceAccount le reçoit.

```json
{ "Effect": "Allow", "Principal": { "Service": "pods.eks.amazonaws.com" },
  "Action": ["sts:AssumeRole", "sts:TagSession"] }
```

IRSA : fait confiance au fournisseur OIDC du cluster, **uniquement** pour une ServiceAccount précise :

```json
{ "Effect": "Allow",
  "Principal": { "Federated": "arn:aws:iam::<compte>:oidc-provider/<émetteur>" },
  "Action": "sts:AssumeRoleWithWebIdentity",
  "Condition": { "StringEquals": {
    "<émetteur>:sub": "system:serviceaccount:orders:orders-service-java-service",
    "<émetteur>:aud": "sts.amazonaws.com" } } }
```

C'est pourquoi le nom de la ServiceAccount créée par le chart (`<release>-java-service`) doit correspondre à
celui que calcule Terraform (`local.service_accounts`).

### 8.5 Permissions par service

| Identité | Kafka | RDS |
|---|---|---|
| `orders-service` | `Connect`, `WriteDataIdempotently` (cluster) ; `DescribeTopic`, `WriteData` (topic) | `rds-db:connect` en tant que `orders_service` |
| `shipping-service` | `Connect` (cluster) ; `DescribeTopic`, `ReadData` (topic) ; `DescribeGroup`, `AlterGroup` (son groupe) | rien |
| `kafka-lag-collector` | `Connect`, `DescribeTopic`, `DescribeGroup` sur le cluster, tous les topics et tous les groupes | rien |

Ce qui détermine chaque ligne est la variable Terraform `workloads` : `rds = true/false` et
`msk = produce | consume | none`. Les politiques sont construites par `concat` de blocs conditionnels dans
`local.statements`.

### 8.6 Ce qui est réellement appliqué en local

| Contrôle | Appliqué ? | Comment c'est vérifié (`make iam-test`) |
|---|---|---|
| API AWS | oui | la clé de `orders-service` ne peut pas faire `iam list-users` (`AccessDenied`) |
| Connexion à RDS | oui | `orders-service` se connecte ; avec la clé de `shipping-service`, la connexion échoue |
| Permissions Kafka | **non** | seulement évaluées avec `iam simulate-principal-policy` |

---

## 9. Le chart Helm `java-service`

### 9.1 La seule chose qu'écrit une équipe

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
    mode: local-iam       # connexion IAM à RDS, vérifiée par Floci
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
    enabled: false        # moindre privilège : aucun identifiant de base de données
  msk:
    topic: orders
    consumerGroup: shipping-service   # un groupe par service consommateur
```

Remarquez que `shipping-service` ne déclare pas `identity.mode` : il utilise le défaut `secrets`, mais comme il
n'a pas de RDS, il ne reçoit que le Secret MSK.

### 9.2 Ce qu'il génère

| Objet | Nom | Quand |
|---|---|---|
| `Deployment` | `<release>-java-service` | toujours |
| `Service` (ClusterIP, port 80 → `http`) | `<release>-java-service` | toujours |
| `ServiceAccount` | `<release>-java-service` | seulement `pod-identity` et `irsa` |

**Comment le nom est calculé** (`java-service.fullname` dans `_helpers.tpl`) : si `fullnameOverride` est
défini, il est utilisé ; si le nom de la release contient déjà `java-service`, on utilise la release ; sinon
`<release>-java-service`. Toujours tronqué à 63 caractères (limite de Kubernetes).

**Labels** présents sur tous les objets : `app.kubernetes.io/name`, `instance`, `version` (= tag de l'image),
`managed-by`, `part-of: golden-path-java`, `helm.sh/chart` et `team`. Le sélecteur n'utilise que `name` et
`instance`, qui ne changent pas d'une version à l'autre (le sélecteur d'un Deployment n'est pas modifiable).

**Annotation** `golden-path/otel-agent` : version de l'agent ou `disabled`. En plus d'informer, changer la
version de l'agent modifie le modèle du pod et déclenche un nouveau déploiement.

### 9.3 Injection de l'agent OpenTelemetry

```mermaid
sequenceDiagram
  participant K as Kubernetes
  participant I as initContainer otel-agent
  participant V as volume emptyDir /otel-agent
  participant J as conteneur app (JVM)
  K->>I: démarre (image autoinstrumentation-java:2.11.0)
  I->>V: cp /javaagent.jar /otel-agent/opentelemetry-javaagent.jar
  I-->>K: se termine avec le code 0
  K->>J: démarre avec JAVA_TOOL_OPTIONS et OTEL_*
  J->>V: la JVM charge -javaagent (volume en lecture seule)
```

La JVM lit d'elle-même la variable `JAVA_TOOL_OPTIONS` (vous verrez dans les logs
`Picked up JAVA_TOOL_OPTIONS: ...`) : cela fonctionne même si l'image se contente de `java -jar app.jar`.

Le helper `java-service.javaToolOptions` construit la variable dans cet ordre :

1. `-XX:MaxRAMPercentage=75` (toujours) ;
2. `-javaagent:/otel-agent/opentelemetry-javaagent.jar` (si `observability.enabled`) ;
3. chaque élément de `observability.extraAgentOptions` (si `observability.enabled`) ;
4. `jvm.extraOptions` de l'équipe (à la fin).

### 9.4 Variables d'environnement posées par le chart

| Variable | Valeur | Provenance |
|---|---|---|
| `K8S_NAMESPACE_NAME`, `K8S_POD_NAME`, `K8S_NODE_NAME` | données du pod lui-même | Downward API |
| `JAVA_TOOL_OPTIONS` | voir §9.3 | helper |
| `OTEL_SERVICE_NAME` | `serviceName` ou le nom de la release | helper `java-service.serviceName` |
| `OTEL_RESOURCE_ATTRIBUTES` | voir ci-dessous | helper |
| `OTEL_EXPORTER_OTLP_ENDPOINT` / `_PROTOCOL` | `http://otel-collector.observability.svc.cluster.local:4318`, `http/protobuf` | `observability.exporter` |
| `OTEL_TRACES_EXPORTER`, `OTEL_METRICS_EXPORTER`, `OTEL_LOGS_EXPORTER` | `otlp` ou `none` | `observability.*.enabled` |
| `OTEL_TRACES_SAMPLER` / `_ARG` | `parentbased_traceidratio` / `1.0` | `observability.traces` |
| `OTEL_METRIC_EXPORT_INTERVAL` | `30000` (ms) | `observability.metrics` |
| `OTEL_INSTRUMENTATION_LOGBACK_APPENDER_EXPERIMENTAL_*` | copier les attributs du logger et tout le MDC dans les logs | fixe |
| `AWS_REGION` | `eu-west-1` | `aws.region` |
| `SPRING_DATASOURCE_URL`, `_USERNAME` | Secret `<release>-rds` (local) ou valeurs (EKS) | `aws.rds` |
| `SPRING_DATASOURCE_DRIVERCLASSNAME` | `software.amazon.jdbc.Driver` | modes IAM |
| `SPRING_DATASOURCE_PASSWORD` | Secret `<release>-rds` | mode `secrets` seulement |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | Secret `<release>-aws` | `local-iam` seulement |
| `SPRING_KAFKA_BOOTSTRAPSERVERS` | Secret `<release>-msk` (local) ou valeur (EKS) | `aws.msk` |
| `SPRING_KAFKA_PROPERTIES_SECURITY_PROTOCOL` / `SASL_*` | `SASL_SSL`, `AWS_MSK_IAM`, module et *callback* IAM | modes EKS seulement |
| `SPRING_KAFKA_TEMPLATE_DEFAULTTOPIC` | `orders` | `aws.msk.topic` |
| `SPRING_KAFKA_CONSUMER_GROUPID` | `consumerGroup` ou le nom de la release | `aws.msk` |
| le contenu de `env` | valeurs de l'équipe | `env` (à la fin) |

Spring Boot convertit les variables en propriétés grâce au *relaxed binding* : `SPRING_KAFKA_BOOTSTRAPSERVERS`
équivaut à `spring.kafka.bootstrap-servers`. L'application n'a donc besoin d'aucune configuration propre.

`OTEL_RESOURCE_ATTRIBUTES` donne ceci pour `orders-service` :

```text
k8s.namespace.name=$(K8S_NAMESPACE_NAME),k8s.pod.name=$(K8S_POD_NAME),k8s.node.name=$(K8S_NODE_NAME),
k8s.deployment.name=orders-service-java-service,service.namespace=orders,service.version=0.1.0,
deployment.environment.name=local
```

La syntaxe `$(VAR)` est développée par **Kubernetes** (pas par le shell) avec des variables définies plus haut
dans la même liste : c'est pourquoi les trois `K8S_*` viennent en premier. `service.namespace` est l'équipe, ce
qui a une conséquence importante dans Prometheus (§11.3).

**Vérifiez-le :**

```bash
kubectl -n orders exec deploy/orders-service-java-service -c app -- env | grep -E '^(OTEL|SPRING|JAVA|AWS_REGION)' | sort
```

### 9.5 Sondes

Spring Boot Actuator active de lui-même `/actuator/health/liveness` et `/actuator/health/readiness` quand il
détecte Kubernetes.

| Sonde | Chemin | Période | Effet en cas d'échec |
|---|---|---|---|
| startup | `/actuator/health/liveness` | 5 s, jusqu'à 30 échecs (150 s) | au bout de 150 s, Kubernetes redémarre le conteneur |
| liveness | `/actuator/health/liveness` | 10 s | redémarrage du conteneur |
| readiness | `/actuator/health/readiness` | 5 s | le pod sort du Service (ne reçoit plus de trafic) |

Tant que la sonde *startup* n'a pas réussi, les deux autres ne s'exécutent pas : une JVM lente à démarrer n'est
pas redémarrée par erreur.

### 9.6 Sécurité par défaut

| Réglage | Où | Ce qu'il évite |
|---|---|---|
| `runAsNonRoot: true`, utilisateur et groupe 10001 | pod | exécuter en root même si l'image le demande |
| `fsGroup: 10001` | pod | problèmes de permissions sur les volumes |
| `seccompProfile: RuntimeDefault` | pod | les appels système dangereux |
| `automountServiceAccountToken: false` | pod et ServiceAccount | qu'un attaquant utilise l'API Kubernetes |
| `allowPrivilegeEscalation: false` | conteneurs | `setuid` et assimilés |
| `readOnlyRootFilesystem: true` | conteneurs | modifier des binaires ou déposer des fichiers |
| `capabilities.drop: [ALL]` | conteneurs | tout privilège Linux |
| `/tmp` en `emptyDir` de 256 Mi | app | la JVM et Tomcat ont besoin d'écrire dans `/tmp` |
| volume de l'agent de 64 Mi, monté en lecture seule dans l'app | app | que l'app modifie l'agent |
| `limits.memory` obligatoire + `MaxRAMPercentage=75` | app | que la JVM dépasse la limite et soit tuée par le noyau |

Avec IRSA et Pod Identity, EKS monte son **propre** jeton projeté (valable uniquement pour AWS), indépendamment
de `automountServiceAccountToken`.

Pourquoi 75 % ? Les 25 % restants servent à ce qui n'est pas du *heap* : metaspace, threads, buffers directs et
l'agent OTel lui-même (environ 50-100 Mio).

### 9.7 Garde-fous (`values.schema.json`)

Helm valide ce schéma (JSON Schema draft-07) **avant** le rendu. En cas d'échec, rien n'est créé et l'erreur
indique `values don't meet the specifications of the schema`.

| Règle | Comment elle est écrite | Exemple rejeté |
|---|---|---|
| `owner.team` obligatoire, minuscules et tirets | `required` + `pattern: ^[a-z][a-z0-9-]{1,40}$` | `--set owner.team=` |
| image obligatoire, sans `latest` | `required` + `not: {enum: [latest]}` | `--set image.tag=latest` |
| `resources.limits.memory` obligatoire | `required: [memory]` | `--set resources.limits.memory=null` |
| agent en version exacte | `pattern: ^[0-9]+\.[0-9]+\.[0-9]+$` | `--set observability.agent.tag=latest` |
| clés inconnues | `additionalProperties: false` à la racine, dans `observability`, `aws` et ses enfants | `--set observabilty.enabled=false` |
| `env` ne touche pas à ce que gère la plateforme | `propertyNames.not.pattern` avec la liste interdite | `--set env.OTEL_TRACES_SAMPLER=always_on` |
| mode d'identité valide | `enum` | `--set aws.identity.mode=keys` |
| modes EKS : URL IAM sans mot de passe | `if/then` + `pattern` + `not.pattern` | URL `jdbc:postgresql://...` |
| modes EKS : brokers sur 9098 | `pattern: ^[^,]+:9098(,[^,]+:9098)*$` | `x:9092` |
| IRSA exige un ARN de rôle valide | `if mode=irsa then required roleArn` | `--set aws.identity.roleArn=` |
| `local-iam` uniquement en local | `if mode=local-iam then environment=local` | `--set environment=prod` |
| `jvm.maxRamPercentage` entre 25 et 85 | `minimum` / `maximum` | `90` |
| échantillonnage entre 0 et 1, en texte | `pattern` | `"1.5"` |
| intervalle des métriques ≥ 5 s | `minimum: 5000` | `1000` |
| `extraAgentOptions` uniquement `-Dclé=valeur` | `pattern: ^-D...=.*$` | `-Xmx2g` |

**Un détail technique instructif.** Helm valide avec des expressions régulières RE2 (Go), qui ne gèrent pas le
*lookahead* (`(?!...)`). Pour dire « n'importe quel nom **sauf** ceux-ci », le schéma combine deux règles :

```json
"propertyNames": {
  "pattern": "^[A-Za-z_][A-Za-z0-9_.-]*$",
  "not": { "pattern": "^(JAVA_TOOL_OPTIONS|OTEL_.*|AWS_.*|SPRING_DATASOURCE_(URL|...)|...)$" }
}
```

La liste couvre aussi les variantes avec tiret bas (`SPRING_KAFKA_BOOTSTRAP_SERVERS`), car Spring accepte les
deux formes. En revanche, `SPRING_DATASOURCE_HIKARI_MAXIMUMPOOLSIZE` est autorisée : c'est un réglage d'équipe.

**Interrupteur d'urgence :** `observability.enabled=false` démarre l'application sans initContainer, sans
`-javaagent` et sans variables `OTEL_*`. `NOTES.txt` le signale par un `WARNING`. Utile si une version de
l'agent casse quelque chose en production.

### 9.8 `NOTES.txt`

Après l'installation, Helm affiche : l'équipe, la version de l'agent et sa destination, comment trouver les
traces, métriques et logs de ce service dans Grafana, et quels Secrets il requiert (ou qu'il n'en utilise aucun
dans les modes EKS). C'est une documentation vivante : elle correspond toujours à ce qui est déployé.

---

## 10. Les applications d'exemple

Java 21, Spring Boot 3.4.1. Elles ne contiennent **aucune ligne de télémétrie** ni d'identifiants.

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

- `JdbcTemplate` et `KafkaTemplate` sont configurés par Spring Boot à partir des variables du chart.
- `sendDefault` utilise le topic de `spring.kafka.template.default-topic`.
- `.join()` **attend l'acquittement du broker** : si l'envoi échoue, la requête échoue en 500. Sans `join()`,
  l'application répondrait `ok` même si le message était perdu.
- Injection de pannes pour les exercices : `?fail=http` répond 500 (après avoir interrogé la base) ;
  `?fail=event` envoie un message terminé par ` FAIL` que le consommateur ne pourra pas traiter.

Dépendances (`pom.xml`) : `web`, `actuator`, `spring-kafka`, `jdbc`, `postgresql`, `aws-advanced-jdbc-wrapper`
et `rds` du SDK (jeton IAM), `aws-msk-iam-auth` et `sts` (EKS seulement, non utilisés en local).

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

- Le topic provient de la même propriété que celle posée par le chart : une seule valeur dans le fichier de
  l'équipe.
- Le groupe de consommateurs provient de `SPRING_KAFKA_CONSUMER_GROUPID` (= `shipping-service`).
- `application.properties` ne contient que `spring.kafka.consumer.auto-offset-reset=earliest` : au premier
  démarrage du groupe, la lecture commence au début.
- `FixedBackOff(0, 0)` : 0 ms d'attente et **0 nouvelle tentative**. Par défaut, Spring Kafka réessaie 9 fois ;
  chaque tentative est un span `process` en échec, si bien qu'un seul mauvais message compterait 10 fois dans le
  SLO. Un vrai service enverrait le message vers un DLT.
- Inclut `spring-boot-starter-web` bien qu'il n'ait pas d'endpoint propre : Actuator a besoin d'un serveur HTTP
  pour les sondes.

### 10.3 Le `Dockerfile`

```dockerfile
FROM maven:3.9-eclipse-temurin-21 AS b        # étape de compilation
WORKDIR /s
COPY . .
RUN mvn -q -B package -DskipTests
FROM eclipse-temurin:21-jre                   # étape finale : seulement le JRE
COPY --from=b /s/target/app.jar /app.jar
ENTRYPOINT ["java","-jar","/app.jar"]
```

*Multi-stage build* : Maven et le code source n'arrivent pas dans l'image finale. L'`ENTRYPOINT` ne mentionne
pas l'agent : c'est `JAVA_TOOL_OPTIONS` qui l'ajoute. L'image ne définit pas d'utilisateur, mais le chart
l'exécute en 10001 ; cela fonctionne parce que `/app.jar` est lisible par tous.

### 10.4 Contrat avec les équipes

- `spring-boot-starter-actuator` (sondes), `spring-kafka` et, si elles utilisent une base, `postgresql`.
- Pour IAM : `aws-advanced-jdbc-wrapper` et le SDK `rds` ; pour EKS en plus `aws-msk-iam-auth` et `sts`.
- Ne pas mettre d'URL ni d'identifiants dans le code : laisser Spring Boot configurer datasource et Kafka.
- Ne pas ajouter d'autre exportateur OTel ou Micrometer OTLP (cela dupliquerait les métriques).
- Logs avec SLF4J/Logback (ce que fournit Spring Boot) : l'agent les capture.
- Laisser les exceptions du listener se propager et choisir les nouvelles tentatives : **chaque tentative
  compte comme un événement** dans le SLO.
- Utiliser un nouveau tag d'image à chaque version (`latest` est interdit).

---

## 11. Observabilité

### 11.1 Flux de chaque signal

```mermaid
flowchart LR
  subgraph apps["pods des applications"]
    a["agent OTel"]
  end
  a -- "OTLP http :4318" --> c["otel-collector<br/>memory_limiter → k8s_attributes → batch"]
  c -- "OTLP gRPC :4317" --> t["Tempo"]
  c -- "OTLP http /api/v1/otlp" --> p["Prometheus"]
  c -- "OTLP http /otlp" --> l["Loki"]
  t -- "remote_write<br/>span metrics + service graph" --> p
  b[("broker Kafka")] -- "kafka_metrics toutes les 30 s" --> k["kafka-lag-collector"]
  k -- "OTLP http /api/v1/otlp" --> p
  p -- alertes --> am["Alertmanager"]
```

| Signal | Chemin | Nom à destination |
|---|---|---|
| Traces | agent → collecteur → Tempo | spans avec `service.name` |
| Métriques HTTP | agent → collecteur → Prometheus (récepteur OTLP) | `http_server_request_duration_seconds_*` |
| Logs | agent → collecteur → Loki (avec `trace_id`) | label `service_name` |
| Métriques des consommateurs | Tempo les dérive des spans → Prometheus | `traces_spanmetrics_*` |
| Lag | broker → `kafka-lag-collector` → Prometheus | `kafka_consumer_group_lag_sum` |

### 11.2 Composants et versions (`platform/observability/install.sh`)

| Release | Chart | Version du chart | Version de l'app | Fichier de valeurs |
|---|---|---|---|---|
| `prometheus` | `prometheus-community/prometheus` | 31.0.2 | Prometheus v3.16.0 | `prometheus-values.yaml`, `prometheus-slo-values.yaml` (généré) |
| `loki` | `grafana/loki` | 7.7.0 | Loki 3.6.20 | `loki-values.yaml` |
| `tempo` | `grafana-community/tempo` | 3.2.1 | Tempo 3.1.1 | `tempo-values.yaml` |
| `grafana` | `grafana-community/grafana` | 14.7.1 | Grafana 13.3.2 | `grafana-values.yaml` |
| `otel-collector` | `open-telemetry/opentelemetry-collector` | 0.184.3 | Collector 0.166.0 | `otel-collector-values.yaml` |
| `kafka-lag-collector` | idem | 0.184.3 | idem | `kafka-lag-collector-values.yaml` |

Les versions de chart sont figées parce que chaque chart fixe l'image à son `appVersion` : figer le chart fige
aussi l'image. Les charts Grafana et Tempo sont dans `grafana-community` depuis le 30 janvier 2026.
`install.sh` utilise `helm upgrade --install` : on peut le relancer pour appliquer des changements.

### 11.3 Le collecteur OTel principal (`otel-collector-values.yaml`)

| Partie | Valeur | Pourquoi |
|---|---|---|
| récepteurs | `otlp` sur 4317 (gRPC) et 4318 (HTTP) | point d'entrée unique pour toutes les apps |
| `memory_limiter` | 80 % de la limite, pics 20 % | rejette des données avant d'être tué par le noyau |
| `k8s_attributes` (preset `kubernetesAttributes`) | enrichit avec les métadonnées Kubernetes | le preset crée aussi les permissions RBAC pour lire l'API |
| `batch` | regroupe les envois | moins de requêtes vers les backends |
| exportateur `otlp_grpc/tempo` | `tempo:4317` | traces |
| exportateur `otlp_http/prometheus` | `prometheus-server/api/v1/otlp` | métriques |
| exportateur `otlp_http/loki` | `loki:3100/otlp` | logs |

**Comment un service est nommé dans Prometheus.** En recevant des métriques OTLP, Prometheus crée le label
`job = <service.namespace>/<service.name>`. Comme le chart pose `service.namespace = owner.team`, les séries de
`orders-service` portent `job="orders/orders-service"`. C'est pourquoi :

- le tableau de bord filtre avec `job=~".+/$service"` ;
- les règles de SLO extraient le service avec `label_replace(..., "service", "$1", "job", "[^/]+/(.+)")` ;
- la variable `service` du tableau de bord provient de `label_values(target_info, job)`.

### 11.4 Prometheus (`prometheus-values.yaml`)

| Réglage | À quoi il sert |
|---|---|
| `web.enable-otlp-receiver` | recevoir des métriques OTLP sur `/api/v1/otlp` |
| `web.enable-remote-write-receiver` | recevoir les métriques générées par Tempo |
| `enable-feature=exemplar-storage` | conserver le `trace_id` avec les échantillons (sauter à la trace) |
| `enable-feature=created-timestamp-zero-ingestion` | écrit un 0 au début de chaque compteur OTLP : `rate()` compte le premier pic d'une nouvelle série (premier 5xx, pod redémarré) |
| `otlp.promote_resource_attributes` | transforme en labels `service.namespace`, `service.version`, `deployment.environment.name`, `k8s.namespace.name`, `k8s.deployment.name` (les autres restent dans `target_info`) |
| `retention: 7d`, volume de 8 Gi | local |
| `kube-state-metrics` activé ; `node-exporter` et `pushgateway` désactivés | le strict nécessaire |

Alertmanager :

```yaml
route:
  receiver: ticket                     # par défaut
  group_by: [alertname, service, slo]
  group_wait: 10s
  group_interval: 1m
  repeat_interval: 4h
  routes:
    - receiver: page
      matchers: ['severity="page"']
receivers:
  - name: page                         # vide exprès : brancher PagerDuty/Opsgenie
  - name: ticket                       # vide exprès : brancher Jira/Slack/Teams
```

- `group_by` : une notification par alerte, service et SLO.
- `group_wait: 10s` : attend 10 s pour regrouper les alertes arrivant ensemble avant d'envoyer la première.
- `repeat_interval: 4h` : rappelle une alerte toujours active toutes les 4 heures.
- Sans persistance : les silences sont perdus au redémarrage (local uniquement).

### 11.5 Tempo (`tempo-values.yaml`)

- Monolithique, rétention 72 h, volume de 8 Gi, récepteur OTLP.
- `metricsGenerator` avec deux processeurs :
  - `span-metrics` : pour chaque span, incrémente `traces_spanmetrics_calls_total` (avec `status_code`) et un
    histogramme `traces_spanmetrics_latency_*`, avec les labels `service`, `span_name`, `span_kind`. Ses
    buckets sont des puissances de deux : c'est pourquoi le SLO de latence des événements utilise **0,512 s**
    et non 0,5 s.
  - `service-graphs` : la carte des services dans Grafana.
- `remote_write` vers Prometheus avec `send_exemplars: true`.

### 11.6 Loki (`loki-values.yaml`)

- Mode `SingleBinary` (un seul processus), stockage sur disque, une réplique, sans authentification, sans cache
  ni gateway.
- `allow_structured_metadata: true` : obligatoire pour l'ingestion OTLP. `trace_id` et `span_id` arrivent en
  métadonnées structurées, pas en labels (ils n'augmentent pas la cardinalité).
- Certains attributs de ressource deviennent des labels, comme `service.name` → `service_name` : c'est pourquoi
  on interroge `{service_name="..."}`.

### 11.7 Grafana (`grafana-values.yaml`)

Quatre sources de données à UID fixe, **reliées entre elles** :

| Depuis | Vers | Comment |
|---|---|---|
| Prometheus | Tempo | `exemplarTraceIdDestinations` : `trace_id` (agent) et `traceID` (Tempo) |
| Loki | Tempo | `derivedFields` : la métadonnée `trace_id` devient un lien |
| Tempo | Loki | `tracesToLogsV2` : `{service_name="<service du span>"} \| trace_id="<trace>"`, ±5 min |
| Tempo | Prometheus | `tracesToMetrics`, `serviceMap` |

Plus Alertmanager comme source (lecture seule). Le mot de passe `admin` est pour le local uniquement.

**Tableaux de bord en tant que code.** `install.sh` transforme le dossier `dashboards/` en ConfigMap
`grafana-dashboards-golden-path` ; Grafana le charge dans le dossier *Golden Path* avec
`allowUiUpdates: false` et `disableDeletion: true`. Pour le modifier : éditer le JSON puis `make observability`.

### 11.8 Le tableau de bord RED (`dashboards/java-service-red.json`)

Variable `service` : les valeurs de `job` dans `target_info`. Panneaux :

| Ligne | Panneau | Requête (résumée) |
|---|---|---|
| HTTP server | Rate | `sum by (http_route) (rate(http_server_request_duration_seconds_count{job=~".+/$service", http_route!~"/actuator.*"}[$__rate_interval]))` |
| HTTP server | Errors (%) | 5xx / total × 100, avec `or vector(0)` pour afficher 0 et non « pas de données » |
| HTTP server | Duration | `histogram_quantile` p50, p95 et p99 sur les buckets |
| Kafka consumer | Rate | `traces_spanmetrics_calls_total{service="$service", span_kind="SPAN_KIND_CONSUMER"}` par `span_name` |
| Kafka consumer | Errors (%) | spans consommateurs en `STATUS_CODE_ERROR` / total × 100 |
| Kafka consumer | Duration | p50, p95, p99 de `traces_spanmetrics_latency_bucket` |
| Kafka consumer | Consumer lag | `sum by (topic) (kafka_consumer_group_lag_sum{group="$service"})` |

Les sondes `/actuator/*` sont toujours exclues : ce n'est pas du trafic utilisateur.

### 11.9 Le collecteur de lag (`kafka-lag-collector-values.yaml`)

- Récepteur `kafka_metrics` avec les *scrapers* `brokers`, `topics` et `consumers`, toutes les 30 s.
- L'adresse du broker provient du Secret `kafka-lag-collector-msk` (variable `KAFKA_BOOTSTRAP_SERVERS`).
- Processeur `transform/units` : le récepteur déclare l'unité `1` et Prometheus ajouterait le suffixe `_ratio`
  (`kafka_consumer_group_lag_sum_ratio`). On la remplace par `{message}` pour garder un nom propre.
- Une seule réplique (deux dupliqueraient chaque série), pas de Service (personne ne s'y connecte), tous les
  récepteurs par défaut désactivés.
- ServiceAccount `kafka-lag-collector` : le rôle IAM d'EKS fait confiance à ce nom.

Métriques utiles : `kafka_consumer_group_lag_sum` (lag par groupe et topic), `kafka_consumer_group_offset_sum`
(offset validé), `kafka_brokers` (nombre de brokers ; si elle manque, le collecteur ne fonctionne pas).

---

## 12. SLO, alertes et lag

### 12.1 Les quatre SLO (30 jours)

| SLO | Objectif | Événement total | Mauvais événement |
|---|---|---|---|
| `http-availability` | 99,5 % | requête HTTP (hors `/actuator`) | réponse 5xx |
| `http-latency` | 99 % | requête HTTP | plus de 500 ms |
| `events-availability` | 99,5 % | span `CONSUMER` | span en erreur |
| `events-latency` | 99 % | span `CONSUMER` | traité en plus de 512 ms |

Les seuils de latence doivent être des **bornes de bucket** de l'histogramme : 0,5 s existe dans les buckets HTTP
de l'agent ; 0,512 s dans ceux de Tempo (puissances de deux). Avec un seuil qui n'est pas une borne, la
proportion serait une estimation.

### 12.2 Le budget d'erreur en chiffres

Avec 99,5 %, on peut échouer sur 0,5 % des événements en 30 jours.

| Trafic | Événements en 30 jours | Budget (0,5 %) |
|---|---|---|
| 1 requête/s | 2 592 000 | 12 960 échecs |
| 10 requêtes/s | 25 920 000 | 129 600 échecs |

Si le trafic était constant et que tout échouait en même temps, le budget de 99,5 % équivaudrait à environ
3,6 heures de panne totale par mois (0,5 % de 720 h).

### 12.3 Comprendre le burn rate

```text
burn rate = proportion d'erreurs observée / (1 − objectif)
budget consommé = burn rate × durée de la fenêtre / 30 jours
```

Un **burn rate de 1** consomme exactement le budget en 30 jours. Un burn rate de 14,4 signifie échouer sur
14,4 × 0,5 % = 7,2 % des requêtes : en une heure, on consomme 14,4 × 1 h / 720 h = **2 %** du budget du mois.

Chaque alerte exige **deux fenêtres** à la fois : la longue évite les fausses alertes dues à un pic bref et la
courte fait retomber l'alerte rapidement quand le problème cesse.

| Alerte | Fenêtres | Burn rate | Seuil à 99,5 % | Seuil à 99 % | Budget consommé | Action |
|---|---|---|---|---|---|---|
| `SLOErrorBudgetBurnFast` | 1 h et 5 min | 14,4 | 7,2 % | 14,4 % | 2 % en 1 h | page |
| | 6 h et 30 min | 6 | 3 % | 6 % | 5 % en 6 h | page |
| `SLOErrorBudgetBurnSlow` | 1 j et 2 h | 3 | 1,5 % | 3 % | 10 % en 1 jour | ticket |
| | 3 j et 6 h | 1 | 0,5 % | 1 % | 10 % en 3 jours | ticket |

Ce sont les valeurs du tableau 5-8 du chapitre « Alerting on SLOs » du
[SRE Workbook de Google](https://sre.google/workbook/alerting-on-slos/).

La page exige en plus **au moins 100 événements** dans la fenêtre longue, pour ne réveiller personne à cause
d'un unique échec sur un service à faible trafic (avec 3 requêtes, 1 erreur représente 33 %). Le ticket n'a pas
ce minimum.

### 12.4 Exemples résolus

1. *`orders-service` se met à répondre en 5xx à 23 % des requêtes après 5 heures saines.*
   La fenêtre de 5 min dépasse 7,2 % presque immédiatement, mais celle de 1 h est diluée par l'heure saine
   précédente : au bout de 5 minutes elle est à ~2,4 % et vers la 20e minute elle dépasse 7,2 %. Fenêtre 6 h :
   diluée (~1,6 %), n'atteint pas 3 %. **Page via la paire 1 h/5 min, environ 20 minutes après le début.**
2. *4 % d'erreurs pendant 6 heures.* 4 % < 7,2 % : la paire 1 h ne se déclenche pas. 4 % > 3 % : la paire 6 h
   oui, quand la moyenne sur 6 h dépasse 3 %. **Page via la paire 6 h/30 min.**
3. *1 % d'erreurs pendant 7 heures* (burn rate 2). Aucune paire de page (1 % < 3 %). Paire 1 j/2 h : il faut
   1,5 %, elle ne se déclenche pas. Paire 3 j/6 h : il faut 0,5 % sur les deux fenêtres et les deux sont à ~1 %.
   **Ticket via la paire 3 j/6 h, jamais de page.**
4. *60 requêtes par heure, la moitié en échec.* Proportion énorme, mais 60 < 100 événements : **pas de page**,
   mais un ticket. À 120 requêtes par heure, la page se déclenche.

Ces quatre cas (et d'autres) sont dans `rules.test.yaml` et vérifiés à chaque `make test`.

### 12.5 Comment les règles sont écrites

Les règles ont deux niveaux.

**Règles d'enregistrement** (toutes les 30 s), pour chaque SLO et chaque fenêtre `5m, 30m, 1h, 2h, 6h, 1d, 3d` :

- `slo:objective:ratio{slo="..."}` : l'objectif sous forme de série constante (`vector(0.995)`).
- `slo:sli_error:ratio_rate<fenêtre>{service, slo}` : proportion de mauvais événements.
- `slo:sli_events:rate<fenêtre>{service, slo}` : événements par seconde (pour le minimum de 100).

Pour les SLO à événement « mauvais » (disponibilité) :

```promql
(sum by (service) (rate(mauvais[5m])) or (sum by (service) (rate(total[5m])) * 0))
/ sum by (service) (rate(total[5m]))
```

Le `or (total * 0)` est essentiel : si un service n'a jamais renvoyé de 5xx, la série d'erreurs **n'existe pas**,
et sans cette astuce la proportion serait « pas de données » au lieu de 0.

Pour les SLO à événement « bon » (latence) : `1 − (bucket{le="0.5"} / total)`.

**Règles d'alerte**, par exemple la paire 1 h/5 min :

```promql
(slo:sli_error:ratio_rate1h > on (slo) group_left () (14.4 * (1 - slo:objective:ratio)))
and
(slo:sli_error:ratio_rate5m > on (slo) group_left () (14.4 * (1 - slo:objective:ratio)))
and
(slo:sli_events:rate1h * 3600 >= 100)
```

`on (slo) group_left ()` associe chaque série `{service, slo}` à l'objectif de son `slo` (qui n'a pas de
`service`). Ainsi **une seule règle vaut pour tous les services et tous les SLO**. Chaque alerte porte dans ses
annotations `summary`, `description`, `runbook_url` et `dashboard` (lien vers le tableau de bord avec le service
déjà sélectionné).

### 12.6 Le générateur (`slo/generate.py`)

| Constante | Valeur | Rôle |
|---|---|---|
| `SLOS` | 4 entrées avec `objective`, `total` et `bad` ou `good` | définit les SLO |
| `PAGE` | `[("1h","5m",14.4), ("6h","30m",6)]` | paires qui réveillent |
| `TICKET` | `[("1d","2h",3), ("3d","6h",1)]` | paires de ticket |
| `WINDOWS` | les 7 fenêtres | règles d'enregistrement |
| `MIN_EVENTS_TO_PAGE` | 100 | trafic minimal pour la page |
| `LAG_HIGH` | 1000 | seuil de `KafkaConsumerLagHigh` |
| `RUNBOOK` | URL du runbook sur GitHub | annotation `runbook_url` |

Il écrit **deux** fichiers au contenu identique : `slo/rules.yaml` (format de règles Prometheus, pour `promtool`)
et `prometheus-slo-values.yaml` (les mêmes règles sous forme de valeurs du chart Prometheus). Il inclut un
écrivain YAML minimal pour ne pas dépendre de PyYAML en CI. Avec `--check`, il n'écrit rien et échoue si les
fichiers ne correspondent pas : la CI détecte ainsi qu'on a modifié `generate.py` sans régénérer, ou édité à la
main un fichier généré.

### 12.7 Lag du consommateur

Un consommateur arrêté ne traite rien, il ne **consomme donc pas de budget d'erreur** : les SLO ne le voient pas.
D'où des alertes séparées, fondées sur ce que mesure le broker :

| Alerte | Expression (résumée) | `for` | Action |
|---|---|---|---|
| `KafkaConsumerStalled` | `min_over_time(lag[5m]) > 0` **et** `changes(offset[5m]) == 0` | 2 min | page |
| `KafkaConsumerLagHigh` | `min_over_time(lag[15m]) > 1000` | 5 min | ticket |
| `KafkaLagMetricsMissing` | `absent(kafka_brokers)` | 10 min | ticket |

- *Stalled* : pendant 5 minutes, il y a toujours eu des messages en attente et l'offset n'a pas bougé une seule
  fois. Avec le `for` de 2 minutes, l'alerte se déclenche ~7 minutes après l'arrêt.
- *LagHigh* : `min_over_time` exige que le lag soit resté **en permanence** au-dessus de 1000 pendant 15 minutes :
  un pic ponctuel ne compte pas.
- *MetricsMissing* : surveille le surveillant. Sans métriques du broker, un consommateur arrêté passerait
  inaperçu.

Le groupe de consommateurs porte le nom du service (`label_replace` copie `group` dans `service`). Runbooks :
[slo-burn](runbooks/slo-burn.md) et [consumer-lag](runbooks/consumer-lag.md).

### 12.8 Notifications

Alertmanager sépare `page` et `ticket`, mais les deux récepteurs sont **vides exprès** : il faut brancher l'outil
d'astreinte et l'outil de tickets dans `prometheus-values.yaml` (section `alertmanager.config.receivers`).

### 12.9 Modifier un SLO

1. Modifier `platform/observability/slo/generate.py`.
2. `python3 platform/observability/slo/generate.py` (régénère `rules.yaml` et `prometheus-slo-values.yaml`).
3. Ajuster ou ajouter des cas dans `rules.test.yaml` si les seuils changent.
4. `make test`.
5. `make observability` pour le charger dans Prometheus.

**Ne pas modifier les fichiers générés.**

---

## 13. Paramétrage complet

### 13.1 Makefile

| Variable | Défaut | Exemple |
|---|---|---|
| `PROFILE` | `golden-path-eks` | `make up PROFILE=autre` |
| `CPUS` | `6` | `make cluster CPUS=4` |
| `MEMORY` | `8g` | `make cluster MEMORY=6g` |
| `MODE` | `http` | `make slo-drill MODE=lag` |
| `SERVICES` | les deux exemples | `release:namespace:composants` |

Changer `PROFILE` ne change pas les scripts qui utilisent le contexte `kubectl` courant. Réduire CPU ou mémoire
peut laisser des pods de la stack d'observabilité en `Pending`.

### 13.2 Terraform

| Variable | Défaut | Usage |
|---|---|---|
| `target` | `floci` | `floci` ou `aws` (validé) |
| `region` | `eu-west-1` | région |
| `floci_endpoint` | `http://localhost:4566` | API locale |
| `data_plane_host` | `host.minikube.internal` | doit correspondre à `compose.yaml` |
| `name` | `golden-path` | préfixe des ressources, 3-31 caractères (`test-iam.sh` suppose cette valeur) |
| `team` | `platform` | tag |
| `database_name` | `orders` | base de données (`test-iam.sh` suppose cette valeur) |
| `topic` / `topic_partitions` | `orders` / `4` | topic |
| `identity_mode` | `pod-identity` | ou `irsa` (validé) |
| `oidc_issuer_url` | valeur factice `https://...` | réellement obligatoire avec IRSA |
| `vpc_id`, `private_subnet_ids`, `eks_cluster_name`, `eks_node_security_group_id` | vide | obligatoires en `aws` (précondition du security group) |
| `workloads` | les deux services | `namespace`, `rds` (bool), `msk` (`produce`, `consume`, `none`) |

Toutes les ressources portent les tags `team`, `environment`, `managed_by=terraform` et
`golden_path=java-spring-boot` (`default_tags` du fournisseur).

### 13.3 Chart

| Valeur | Défaut | Remarques |
|---|---|---|
| `owner.team`, `image.repository`, `image.tag` | **obligatoires** | |
| `image.pullPolicy` | `IfNotPresent` | `Always`, `IfNotPresent` ou `Never` |
| `nameOverride`, `fullnameOverride` | vides | attention : changent le nom de la ServiceAccount |
| `serviceName` | nom de la release | `service.name` dans OTel |
| `replicaCount`, `containerPort` | 1, 8080 | |
| `service.type`, `service.port` | `ClusterIP`, 80 | |
| `environment` | `local` | `deployment.environment.name` |
| `resources` | 250m CPU, 512Mi / limite 1Gi | pas de limite CPU : la JVM ne subit pas de *throttling* au démarrage |
| `jvm.maxRamPercentage`, `jvm.extraOptions` | 75, vide | 25-85 |
| `probes.*` | chemins Actuator | `probes.enabled=false` les désactive |
| `env` | vide | variables propres à l'équipe |
| `aws.region` | `eu-west-1` | |
| `aws.identity.mode` / `roleArn` / `existingSecret` | `secrets` / vide / `<release>-aws` | |
| `aws.rds.enabled` / `existingSecret` / `url` / `username` | `true` / `<release>-rds` / vide / vide | `url` et `username` seulement sur EKS |
| `aws.msk.enabled` / `existingSecret` / `bootstrapServers` / `topic` / `consumerGroup` | `true` / `<release>-msk` / vide / `orders` / release | |
| `observability.enabled` | `true` | interrupteur d'urgence |
| `observability.agent.image` / `tag` / `jarPathInImage` | image de l'opérateur OTel / `2.11.0` / `/javaagent.jar` | |
| `observability.exporter.endpoint` / `protocol` | collecteur:4318 / `http/protobuf` | `grpc` utiliserait le 4317 |
| `observability.traces.sampler` / `samplerArg` | `parentbased_traceidratio` / `"1.0"` (100 %) | |
| `observability.metrics.exportIntervalMillis` | 30000 | minimum 5000 |
| `observability.logs.enabled` | `true` | |
| `observability.resourceAttributes`, `extraAgentOptions` | vides | |
| `podAnnotations`, `podLabels`, `nodeSelector`, `tolerations`, `affinity` | vides | |

Si `consumerGroup` n'est pas le nom de la release, le panneau de lag ne l'associera pas au service et, sur EKS,
la politique IAM n'autorisera pas ce groupe.

### 13.4 SLO (`generate.py`)

Voir le tableau du §12.6.

---

## 14. Tests

La stratégie comporte trois niveaux : **statiques** (rapides, sans cluster, en CI), **de bout en bout**
(environnement démarré) et **exercices** (vrais incidents).

### 14.1 Statiques (`make test`, sans cluster)

| Test | Ce qu'il vérifie |
|---|---|
| `scripts/test-chart.sh` | `helm lint --strict`, manifestes valides avec `kubeconform` dans chaque mode, injection de l'agent, garde-fous |
| `terraform test` (5 cas) | mode AWS simulé : Pod Identity, IRSA, moindre privilège, aucun identifiant statique, collecteur de lag |
| `generate.py --check` | règles générées à jour |
| `promtool test rules` | incidents synthétiques contre les vraies règles |

**`test-chart.sh` en détail :**

| Groupe | Cas |
|---|---|
| Lint | les deux fichiers d'exemple avec `--strict` |
| Manifestes valides (`kubeconform -strict`) | agent activé et désactivé, consommateur, Pod Identity et IRSA pour producteur et consommateur |
| Agent | injecté par défaut ; l'interrupteur d'urgence le retire |
| Câblage | le producteur a RDS et MSK ; le consommateur seulement MSK et son propre groupe |
| Modes | `pod-identity` : ServiceAccount, SASL IAM, aucun Secret ; `irsa` : annotation de rôle ; `local-iam` : pilote IAM et clés, sans mot de passe ; `secrets` : ni ServiceAccount ni SASL |
| Garde-fous (19 rejets) | équipe vide, `latest`, `JAVA_TOOL_OPTIONS`, `OTEL_*`, URL de datasource, brokers, SASL, clé AWS, agent flottant, pas de limite mémoire, faute de frappe à la racine et dans `aws`, `local-iam` hors local, mode inconnu, IRSA sans ARN, URL sans IAM, mot de passe dans l'URL, brokers en clair, pas d'utilisateur de BD |
| Acceptation | les variables propres à l'équipe fonctionnent toujours |

La fonction `reject` exige que l'erreur provienne **du schéma** : si le rendu échoue pour une autre raison, le
test échoue.

**`terraform test` en détail** (`tests/eks_identity.tftest.hcl`) : un `mock_provider "aws"` renvoie des valeurs
factices (compte `123456789012`, ARN MSK, adresse RDS...) et chaque `run` ne fait qu'un `plan`.

| Cas | Vérifie |
|---|---|
| `pod_identity_by_default` | l'association vise `orders-service-java-service` ; confiance en `pods.eks.amazonaws.com` ; pas de fournisseur OIDC |
| `irsa_trusts_one_service_account` | la condition `sub` vaut exactement `system:serviceaccount:shipping:shipping-service-java-service` ; aucune association |
| `least_privilege_and_no_static_credentials` | le consommateur n'a ni `rds-db:connect` ni `WriteData` ; le producteur n'a ni `ReadData` ni ressource `*` ; RDS avec secret géré, IAM, chiffré et privé ; pas de mot de passe ; MSK en IAM uniquement |
| `aws_requires_the_cluster_inputs` | sans `vpc_id`, la précondition échoue (`expect_failures`) |
| `lag_monitor_reads_offsets_only_and_no_local_users` | le collecteur n'a que `Connect`, `DescribeTopic`, `DescribeGroup` ; aucun utilisateur IAM sur AWS |

**`rules.test.yaml` en détail :** chaque scénario fournit des séries synthétiques minute par minute
(`'0+1000x90'` = +1000 événements par minute pendant 90 minutes) et vérifie quelles alertes existent à un instant
donné.

| Scénario | Résultat attendu |
|---|---|
| service sain, aucune série 5xx ; sondes en échec | proportion 0 (pas « pas de données »), aucune alerte |
| panne brutale de 23 % après 5 h saines | page via 1 h/5 min vers la 20e minute, pas avant |
| 4 % pendant 6 h | page via 6 h/30 min |
| fuite lente de 1 % pendant 7 h | jamais de page ; ticket via 3 j/6 h |
| 2 jours sains puis un jour à 2 % | seulement la paire 1 j/2 h |
| faible trafic (60/h, moitié en erreur) | pas de page, un ticket ; à 120/h la page se déclenche |
| latence : 60 % au-dessus de 500 ms pendant 15 min | page de `http-latency` |
| consommateur : un tiers des événements en échec | page seulement pour le consommateur, pas pour le producteur sain |
| consommateur arrêté | `KafkaConsumerStalled` |
| consommateur en retard mais qui avance | rien |
| consommateur lent très en retard | ticket `KafkaConsumerLagHigh`, pas de page |
| plus de métriques du broker | ticket `KafkaLagMetricsMissing` |

### 14.2 De bout en bout

`make smoke` (`scripts/smoke-test.sh`) attend que les deux Deployments soient prêts et lance un pod temporaire
`curlimages/curl` **dans** le cluster (il utilise ainsi les noms DNS internes). Chaque vérification est retentée
24 fois toutes les 5 s.

| # | Vérification | Comment |
|---|---|---|
| 1 | app : requête RDS + envoi MSK | `GET /order` renvoie `ok ...` |
| 2 | Tempo : trace de cette exécution | recherche TraceQL `GET /order` sans erreur depuis le début du test |
| 3 | Prometheus : métriques HTTP | `http_server_request_duration_seconds_count{http_route="/order"}` |
| 4 | Loki : log de l'app | `{service_name="orders-service"} \|= "order processed"` |
| 5 | Loki : le consommateur a consommé | `{service_name="shipping-service"} \|= "order shipped"` |
| 6 | Tempo : **une** trace producteur → MSK → consommateur | TraceQL `{...GET /order} >> {... kind=consumer && status!=error}` |
| 7 | Prometheus : lag mesuré | `kafka_consumer_group_lag_sum{group="shipping-service"}` |
| 8 | Prometheus : alertes de SLO chargées | `/api/v1/rules` contient `SLOErrorBudgetBurnFast` |
| 9 | SLO `http-availability` calculé | `slo:sli_error:ratio_rate5m{service="orders-service"}` |
| 10 | SLO `events-availability` calculé | idem pour `shipping-service` |
| 11 | Alertmanager connecté | `/api/v1/alertmanagers` en a un actif |
| 12 | Grafana : tableau de bord provisionné | `"provisioned":true` |
| 13 | Grafana : le tableau de bord liste le service | `label_values(target_info, job)` contient `/orders-service` |

L'opérateur `>>` de TraceQL signifie « descendant de » : la vérification 6 prouve que la trace traverse Kafka.

`make iam-test` (`scripts/test-iam.sh`) utilise les conteneurs `amazon/aws-cli` et `postgres:16-alpine` :

| # | Vérification |
|---|---|
| 1 | `orders-service` génère un jeton (`rds generate-db-auth-token`) et se connecte en tant que `orders_service` |
| 2 | avec la clé de `shipping-service`, la même connexion donne `authentication failed` |
| 3 | la clé de `orders-service` reçoit `AccessDenied` sur `iam list-users` |
| 4-8 | `simulate-principal-policy` sur le topic : le producteur peut écrire mais pas lire ; le consommateur peut lire mais pas écrire ; le collecteur de lag ne peut pas lire |

### 14.3 Exercices d'incident (provoquent de vrais incidents)

| Commande | Ce qu'elle fait | Alerte attendue | Temps observé |
|---|---|---|---|
| `make slo-drill` | 200 requêtes, une sur deux avec `?fail=http` | `SLOErrorBudgetBurnFast` de `orders-service` / `http-availability` | 55-60 s |
| `make slo-drill MODE=event` | 200 requêtes, une sur deux avec `?fail=event` | celle de `shipping-service` / `events-availability` | 60-110 s |
| `make slo-drill MODE=lag` | met `shipping-service` à 0, envoie 20 commandes, attend, puis le restaure | `KafkaConsumerStalled` | 420-445 s |

Fonctionnement : un pod `curl` temporaire génère le trafic et interroge l'API d'Alertmanager toutes les 5 s
jusqu'à voir l'alerte **routée vers le récepteur `page`** (ce qui teste aussi le routage). En mode `lag`, un
`trap ... EXIT` remet le consommateur à son nombre de réplicas quoi qu'il arrive.

Les alertes de SLO restent actives un moment après (la page entre 5 et 30 minutes ; le ticket, des heures). Si
la page est déjà active, l'exercice HTTP ou événements refuse de s'exécuter (`SKIP`) : il ne prouverait rien.

### 14.4 Intégration continue (`.github/workflows/ci.yml`)

Elle s'exécute à chaque *pull request* et à chaque *push* sur `main`. Trois jobs en parallèle :

| Job | Étapes |
|---|---|
| `chart` | Helm 3.17.3, `test-chart.sh`, tableaux de bord en JSON valide avec `uid` |
| `slo` | `generate.py --check`, `promtool check rules`, `promtool test rules` |
| `terraform` | Terraform 1.17.3, `fmt -check`, `init -lockfile=readonly`, `validate`, `test` |

Bonnes pratiques appliquées : actions épinglées par **hash de commit** (pas par tag, qui peut bouger),
`permissions: contents: read`, `persist-credentials: false`, `timeout-minutes` et une `concurrency` qui annule
les exécutions anciennes de la même branche.

**Elle n'a pas encore tourné sur GitHub** car le dépôt n'a aucun commit.

---

## 15. Exercices pratiques

Chaque exercice indique ce dont il a besoin et ce qu'il faut observer. Faites-les dans l'ordre ; à la fin,
remettez l'environnement dans son état initial.

### Exercice 1. Ce que sait Terraform (nécessite `make aws`)

```bash
terraform -chdir=infra/terraform state list
terraform -chdir=infra/terraform state show 'aws_iam_user_policy.local["orders-service"]'
terraform -chdir=infra/terraform output -json rds_iam_usernames
```

**Observez :** la politique de l'utilisateur IAM local contient exactement les mêmes `Statement` que celle du
rôle `aws_iam_role_policy.workload["orders-service"]`. **Question :** pourquoi `shipping-service` n'apparaît-il
pas dans `rds_iam_usernames` ?

### Exercice 2. Un plan du mode AWS sans AWS (sans environnement)

```bash
terraform -chdir=infra/terraform init -backend=false
terraform -chdir=infra/terraform test -verbose
```

**Observez :** les plans de chaque cas. Remplacez temporairement dans le test `"kafka-cluster:WriteData"` par
`"kafka-cluster:Connect"` dans le cas de moindre privilège et relancez : il doit échouer. Annulez le changement.

### Exercice 3. Se connecter à RDS à la main avec un jeton (nécessite `make aws`)

Refaites à la main ce que fait `test-iam.sh` :

```bash
TF="terraform -chdir=infra/terraform"
keys=$($TF output -json local_access_keys)
id=$(jq -r '."orders-service".id' <<<"$keys"); secret=$(jq -r '."orders-service".secret' <<<"$keys")
port=$($TF output -raw rds_iam_jdbc_url | sed -E 's#.*://[^:]+:([0-9]+)/.*#\1#')
token=$(docker run --rm --network host -e AWS_ACCESS_KEY_ID=$id -e AWS_SECRET_ACCESS_KEY=$secret \
  -e AWS_REGION=eu-west-1 amazon/aws-cli:2.43.4 --endpoint-url http://localhost:4566 \
  rds generate-db-auth-token --hostname host.minikube.internal --port $port --username orders_service)
echo "$token" | tr '&' '\n' | head      # regardez la signature : X-Amz-Algorithm, X-Amz-Expires=900...
PGPASSWORD=$token docker run --rm --add-host host.minikube.internal:host-gateway -e PGPASSWORD \
  postgres:16-alpine psql "host=host.minikube.internal port=$port dbname=orders user=orders_service sslmode=require" \
  -c 'select current_user, now()'
```

**Observez :** le jeton est une URL signée qui expire après 900 s (15 min) et contient l'hôte, le port et
l'utilisateur. Recommencez avec les clés de `shipping-service` (`."shipping-service".id` et `.secret`) : la
connexion doit échouer avec `authentication failed`, car sa politique ne contient pas `rds-db:connect`.

### Exercice 4. Générer le chart (sans environnement)

```bash
helm template orders-service charts/java-service \
  -f charts/java-service/examples/orders-service-local.yaml > /tmp/orders.yaml
grep -n -A1 -E 'JAVA_TOOL_OPTIONS|OTEL_RESOURCE_ATTRIBUTES|SPRING_DATASOURCE_DRIVERCLASSNAME' /tmp/orders.yaml
```

Recommencez avec `--set aws.identity.mode=pod-identity` plus les valeurs EKS utilisées par `test-chart.sh`
(variable `POD`) et comparez : la `ServiceAccount` apparaît, les `secretKeyRef` disparaissent et `SASL_SSL`
apparaît.

### Exercice 5. Casser les garde-fous (sans environnement)

```bash
helm template x charts/java-service -f charts/java-service/examples/orders-service-local.yaml --set image.tag=latest
helm template x charts/java-service -f charts/java-service/examples/orders-service-local.yaml --set env.OTEL_SERVICE_NAME=autre
helm template x charts/java-service -f charts/java-service/examples/orders-service-local.yaml --set observabilty.enabled=false
helm template x charts/java-service -f charts/java-service/examples/orders-service-local.yaml --set environment=prod
```

**Observez :** chaque message indique le chemin de la valeur et la règle non respectée. Retrouvez cette règle
dans `values.schema.json`.

### Exercice 6. L'interrupteur d'urgence (nécessite `make app`)

```bash
helm -n orders upgrade orders-service charts/java-service \
  -f charts/java-service/examples/orders-service-local.yaml --set observability.enabled=false
kubectl -n orders get deploy orders-service-java-service -o yaml | grep -E 'otel-agent|javaagent'
```

**Observez :** l'annotation passe à `disabled`, il n'y a plus d'initContainer et les nouvelles requêtes ne
génèrent plus de traces. **Restaurez :** `make app`.

### Exercice 7. Suivre une requête (nécessite `make up`)

1. Port-forward de Grafana et de `orders-service` (§5.7), puis envoyez 5 requêtes.
2. Explore → Tempo → `{resource.service.name="orders-service"}` : ouvrez une trace. Repérez les spans
   `GET /order`, la requête SQL, `orders publish` et `orders process` (ce dernier venant de `shipping-service`).
3. Depuis le span de `shipping-service`, utilisez *Logs for this span* : `order shipped` doit apparaître.
4. Regardez les attributs de ressource du span : `k8s.pod.name`, `service.namespace`, `service.version`.

### Exercice 8. PromQL pas à pas (nécessite `make up`)

Dans Explore → Prometheus, exécutez et comprenez chacune :

```promql
http_server_request_duration_seconds_count                       # compteurs bruts : regardez le label job
rate(http_server_request_duration_seconds_count[5m])             # requêtes par seconde
sum by (job) (rate(http_server_request_duration_seconds_count[5m]))
target_info                                                      # attributs de ressource non promus
slo:sli_error:ratio_rate5m                                       # proportion d'erreurs par service et SLO
slo:sli_error:ratio_rate1h / on (slo) group_left () (1 - slo:objective:ratio)   # burn rate sur 1 h !
kafka_consumer_group_lag_sum
```

### Exercice 9. Voir le lag grimper (nécessite `make up`)

```bash
kubectl -n shipping scale deploy/shipping-service-java-service --replicas=0
for i in $(seq 50); do curl -s http://localhost:8080/order >/dev/null; done   # avec le port-forward d'orders
```

**Observez** dans le tableau de bord le panneau de lag monter à 50 en 30-60 s. Puis
`kubectl -n shipping scale deploy/shipping-service-java-service --replicas=1` et regardez-le redescendre à 0 :
le consommateur reprend depuis l'offset validé, rien n'est perdu.

### Exercice 10. Déclencher une page (nécessite `make up`)

```bash
make slo-drill
kubectl -n observability port-forward svc/prometheus-alertmanager 9093:9093   # dans un autre terminal
```

**Observez** sur <http://localhost:9093> l'alerte avec `severity=page`, `service=orders-service`,
`slo=http-availability`. Dans Prometheus → Alerts, comparez `SLOErrorBudgetBurnFast` (active) et
`SLOErrorBudgetBurnSlow`. Calculez le burn rate à la main : 50 % d'erreurs / 0,5 % = 100.
Créez un silence de 30 minutes pour `service="orders-service"` et observez l'alerte passer en silencieuse.

### Exercice 11. Ajouter un cas de test de règles (sans environnement)

Dans `rules.test.yaml`, copiez le scénario du service sain et modifiez la série 5xx pour que 10 % des requêtes
échouent pendant 10 minutes. Avant d'exécuter, **prédisez** : page ? via quelle paire ? Puis :

```bash
docker run --rm -v "$PWD/platform/observability/slo:/slo:Z" --entrypoint promtool \
  prom/prometheus:v3.16.0 test rules /slo/rules.test.yaml
```

Ajustez `exp_alerts` jusqu'à ce que le test passe et comprenez chaque écart. Annulez le changement si vous ne
voulez pas le conserver.

### Exercice 12. Modifier un SLO correctement (sans environnement)

Dans `generate.py`, passez l'objectif de `http-latency` à `0.995`. Lancez `make test` **sans** régénérer :
`generate.py --check` doit échouer. Régénérez, relancez et regardez quels tests de `rules.test.yaml` échouent
maintenant et pourquoi (le seuil de la page passe de 14,4 % à 7,2 %). Annulez avec `git checkout -- platform/`
(quand le dépôt aura des commits) ou en revenant à la main sur la modification puis en régénérant.

---

## 16. Questions d'auto-évaluation

Essayez de répondre sans regarder, puis ouvrez la réponse.

<details><summary>1. Pourquoi l'agent est-il copié depuis un initContainer au lieu d'être inclus dans l'image ?</summary>

Pour que la plateforme puisse mettre à jour ou désactiver l'agent en changeant une valeur du chart, sans
qu'aucune équipe ne reconstruise son image. La version est fixée en un seul endroit
(`observability.agent.tag`).
</details>

<details><summary>2. Comment la JVM charge-t-elle l'agent si l'ENTRYPOINT est seulement <code>java -jar /app.jar</code> ?</summary>

Grâce à la variable `JAVA_TOOL_OPTIONS`, que la JVM lit d'elle-même au démarrage et qui contient
`-javaagent:...`.
</details>

<details><summary>3. Qu'est-ce qui permet à une seule trace de traverser Kafka ?</summary>

L'agent du producteur écrit l'en-tête `traceparent` dans le message et l'agent du consommateur le lit pour créer
le span `process` comme enfant, avec le même `trace_id`.
</details>

<details><summary>4. Pourquoi un consommateur arrêté ne déclenche-t-il pas les alertes de SLO ?</summary>

Parce qu'il ne traite aucun message : il n'y a pas de spans `CONSUMER`, ni bons ni mauvais. Sans événements, pas
de proportion d'erreurs. C'est pourquoi les alertes de lag, mesurées sur le broker, existent.
</details>

<details><summary>5. Avec un objectif de 99 %, quelle proportion d'erreurs sur la dernière heure (et sur 5 minutes) déclenche la page rapide ?</summary>

14,4 × 1 % = 14,4 %, sur les deux fenêtres, avec en plus au moins 100 événements dans la dernière heure.
</details>

<details><summary>6. À quoi sert <code>or (total * 0)</code> dans les règles de disponibilité ?</summary>

Si un service n'a jamais renvoyé de 5xx, la série d'erreurs n'existe pas et la division donnerait « pas de
données ». Avec le `or`, on utilise une série valant 0 et la proportion est 0.
</details>

<details><summary>7. Pourquoi le SLO de latence des événements utilise-t-il 512 ms et non 500 ms ?</summary>

Parce que les buckets de l'histogramme des span metrics de Tempo sont des puissances de deux ; 0,512 s est une
borne de bucket, 0,5 s non. Le seuil doit coïncider avec un bucket pour que la proportion soit exacte.
</details>

<details><summary>8. Que se passerait-il si une équipe mettait <code>consumerGroup: shipping</code> au lieu de <code>shipping-service</code> ?</summary>

Le panneau de lag (filtre `group="$service"`) et les alertes de lag associeraient le lag à un « service »
`shipping` qui n'existe pas dans le reste du tableau de bord. Sur EKS, en plus, la politique IAM n'autorise que
le groupe `shipping-service` et le consommateur ne pourrait pas rejoindre son groupe.
</details>

<details><summary>9. En local, quels contrôles IAM sont réellement appliqués, et lequel ne l'est pas ?</summary>

L'API AWS (Floci avec `IAM_ENFORCEMENT`) et la connexion à RDS avec `rds-db:connect` sont appliquées. Les
permissions Kafka ne le sont pas : Redpanda n'a pas d'authentification ; les politiques sont seulement simulées.
</details>

<details><summary>10. Pourquoi le nom de la ServiceAccount est-il si important sur EKS ?</summary>

Parce que le rôle IAM fait confiance à une ServiceAccount précise (association Pod Identity ou condition `sub`
avec IRSA). Si le chart créait un autre nom, le pod ne recevrait pas d'identifiants.
</details>

<details><summary>11. Que ferait la CI si quelqu'un modifiait <code>rules.yaml</code> à la main ?</summary>

`generate.py --check` échouerait, car le fichier ne correspondrait plus à ce que génère le script.
</details>

<details><summary>12. Pourquoi <code>job</code> vaut-il <code>orders/orders-service</code> ?</summary>

Prometheus construit `job` sous la forme `<service.namespace>/<service.name>` en recevant de l'OTLP, et le chart
pose `service.namespace` = équipe (`orders`) et `service.name` = release.
</details>

<details><summary>13. Pourquoi <code>.join()</code> dans <code>kafka.sendDefault(...)</code> ?</summary>

Pour attendre l'acquittement du broker : si l'envoi échoue, la requête échoue en 500 et le SLO le voit. Sans
lui, l'app répondrait « ok » même si le message était perdu.
</details>

<details><summary>14. Pourquoi le collecteur de lag est-il un déploiement séparé, avec une seule réplique ?</summary>

Séparé, pour qu'un problème de broker n'affecte pas la télémétrie des applications. Une seule réplique, car deux
mesureraient la même chose et dupliqueraient chaque série.
</details>

<details><summary>15. Après redémarrage du portable, Terraform échoue. Pourquoi, et que faire ?</summary>

Floci ne conserve ni RDS, ni MSK, ni IAM à son redémarrage, mais l'état Terraform continue de les décrire.
`make down && make up`.
</details>

---

## 17. Problèmes rencontrés et solutions

| Symptôme | Cause | Solution | Leçon |
|---|---|---|---|
| Le broker annonçait un nom de conteneur injoignable depuis les pods | réseau Docker différent de celui de minikube | `FLOCI_SERVICES_MSK_BOOTSTRAP_HOSTNAME` | avec Kafka, c'est l'adresse *annoncée* qui compte |
| `pattern must be a valid regex` | les expressions de Helm (Go RE2) ne gèrent pas le *lookahead* | `pattern` + `not` | tester le schéma avec `helm lint` |
| `terraform test` échouait sur le cas négatif | un argument obligatoire nul provoquait une erreur avant la précondition | le cas annule `vpc_id` | |
| `ranges only allowed for vector selectors` | `label_replace` à l'intérieur d'une fonction de plage | l'appliquer à l'extérieur | |
| `spec.ports: Required value` à l'installation du collecteur de lag | tous les ports désactivés | `service.enabled: false` | |
| Le lag n'apparaissait pas, alors que les tests de règles passaient | Prometheus ajoutait le suffixe `_ratio` à cause de l'unité `1` | changer l'unité dans le collecteur | les tests avec des séries synthétiques ne valident pas les vrais noms ; le smoke test est indispensable |
| `make test` échouait sur un clone propre | `terraform init` manquant | ajouté à la cible `test` | tester depuis zéro |
| `make down` laissait des volumes Docker | ils n'étaient pas supprimés | supprime ceux qui figurent dans l'état Terraform | |
| Fedora installe Helm 4, le projet avait été testé avec Helm 3 | version du dépôt | reconstruction complète testée avec Helm 4.2.2 | |
| Redémarrer Floci laisse l'infrastructure vide | Floci ne conserve pas ces ressources | `make down && make up` | |

Au démarrage, les collecteurs peuvent journaliser `connection refused` (ou abandonner un premier lot) pendant que
Prometheus ou Tempo démarrent encore. Cela se stabilise ensuite.

---

## 18. Limites

**Par rapport à AWS réel**

- `target=aws` n'a jamais été exécuté. L'échange de jetons, IAM sur MSK et RDS et la création de l'utilisateur
  de BD ne sont pas testés.
- Le cluster EKS et le VPC ne sont pas créés.
- Le collecteur de lag **n'est pas configuré pour MSK avec IAM** : Terraform crée son rôle, mais il manque la
  configuration SASL (`AWS_MSK_IAM_OAUTHBEARER`), les brokers et l'annotation IRSA.
- `sslmode=require` chiffre la connexion à RDS mais ne vérifie pas le certificat du serveur ; en production,
  préférer `verify-full` avec l'AC de RDS.
- `GRANT CREATE ON SCHEMA public` permet de créer des tables ; en production, mieux vaut séparer migrations et
  exécution.
- Pas de backend distant pour l'état Terraform.

**De l'environnement local**

- MSK est un Redpanda sans authentification ni TLS : les permissions Kafka ne sont pas appliquées.
- `local-iam` utilise des clés de longue durée dans un Secret.
- Les ports RDS et MSK écoutent sur toutes les interfaces : ne pas utiliser sur un réseau non fiable.
- Grafana `admin/admin`, une réplique de tout, échantillonnage à 100 %, rétention courte.

**De l'observabilité**

- Les métriques des consommateurs proviennent des traces : avec un échantillonnage inférieur à 100 %, elles sont
  sous-estimées.
- Un consommateur qui n'a jamais validé d'offset ne génère pas de lag.
- Un service sans trafic ne génère pas de SLI.
- Pas d'alertes de saturation (CPU, mémoire, connexions).
- Les récepteurs d'Alertmanager sont vides.

**De la plateforme**

- Une seule base de données partagée et un seul topic par défaut.
- Pas d'autoscaling, de `PodDisruptionBudget` ni de `NetworkPolicy`.
- `make app` réutilise le tag de l'image : après une modification du code, il faut incrémenter `image.tag`.

---

## 19. Faire évoluer la plateforme

### 19.1 Ajouter un service

1. Créer l'application en respectant le [contrat](#104-contrat-avec-les-équipes) et son `Dockerfile`, dans
   `examples/<release>/`.
2. L'ajouter à `workloads` dans Terraform (`namespace`, `rds`, `msk`).
3. Créer `charts/java-service/examples/<release>-local.yaml` (s'il consomme, `consumerGroup: <release>`).
4. Ajouter `<release>:<namespace>:<composants>` à `SERVICES` dans le `Makefile`.
5. `make aws app smoke`.

Le tableau de bord et les SLO apparaissent d'eux-mêmes. Un service avec base de données utilise aujourd'hui la
base `orders` ; pour séparer les données, il faut étendre Terraform.

### 19.2 Mettre à jour l'agent ou un composant

L'agent instrumente le code en cours d'exécution : traiter un changement de version comme un changement en
production. Changer une version, `make test`, `make up`, `make smoke` et les trois exercices d'incident.

### 19.3 Passer sur AWS réel

Utiliser un état séparé et une machine ayant accès au VPC (avec `aws`, `psql` et `jq`) :

```bash
terraform -chdir=infra/terraform workspace new aws
terraform -chdir=infra/terraform apply -var target=aws -var vpc_id=<vpc> \
  -var 'private_subnet_ids=["<a>","<b>","<c>"]' -var eks_cluster_name=<cluster> \
  -var eks_node_security_group_id=<sg>
terraform -chdir=infra/terraform output -json helm_values | jq '."orders-service"' > orders-aws.json
helm upgrade --install orders-service charts/java-service -n orders --create-namespace \
  -f charts/java-service/examples/orders-service-local.yaml -f orders-aws.json \
  --set environment=aws --set image.repository=<registre>/orders-service
```

- Le second `-f` surcharge le bloc `aws` du premier (mode, URL, utilisateur, brokers) ; `--set environment=aws`
  est obligatoire, car `local-iam` ne s'applique plus et le schéma l'exige.
- Pod Identity nécessite le module complémentaire `eks-pod-identity-agent`. Pour IRSA, ajouter
  `-var identity_mode=irsa -var oidc_issuer_url=<émetteur>`.
- Revenir en local avec `terraform -chdir=infra/terraform workspace select default`.

### 19.4 Reste à faire, par priorité

1. Premier déploiement sur un compte AWS de test.
2. Collecteur de lag avec IAM sur EKS.
3. Brancher les récepteurs d'Alertmanager.
4. Premier commit sur GitHub et CI au vert.
5. TLS vérifié vers RDS et séparation des permissions de migration.
6. Autoscaling, `PodDisruptionBudget`, `NetworkPolicy`, alertes de saturation.
7. Stockage persistant et haute disponibilité de l'observabilité.

---

## 20. Dépannage

### 20.1 Méthode

Quand quelque chose échoue, remontez la chaîne de dépendances de bas en haut :

```mermaid
flowchart LR
  a["Docker / Floci"] --> b["Terraform (état)"] --> c["Secrets"] --> d["Le pod démarre"] --> e["L'app répond"] --> f["La télémétrie arrive"] --> g["Règles / alertes"]
```

Commandes qui répondent presque toujours :

```bash
kubectl -n <ns> get pods                                  # état ?
kubectl -n <ns> describe pod <pod>                        # événements : Secrets, image, sondes
kubectl -n <ns> logs deploy/<release>-java-service -c app # l'application
kubectl -n <ns> logs deploy/<release>-java-service -c otel-agent   # la copie de l'agent (vide si tout va bien)
kubectl -n observability logs deploy/otel-collector       # la télémétrie arrive-t-elle ?
docker ps                                                 # Floci, PostgreSQL et Redpanda sont-ils vivants ?
```

### 20.2 Symptômes connus

| Symptôme | Que faire |
|---|---|
| `missing: ...` en lançant `make up` | installer l'outil (§5.0) |
| `port is already allocated` (4566, 7001, 9300) | arrêter l'autre processus ou émulateur (`ss -ltnp`) |
| Terraform échoue avec des ressources « introuvables » | Floci a redémarré : `make down && make up` |
| `terraform output ... is empty` | pas d'état : `make aws` |
| Pod en `CreateContainerConfigError` | Secrets manquants : `make app` |
| `ImagePullBackOff` | l'image n'est pas dans minikube : `make app` |
| Pod en `Pending` | manque de CPU ou de mémoire : `kubectl describe pod` ; vérifier `CPUS` et `MEMORY` |
| Redémarrages dus à la sonde *startup* | l'app ne démarre pas en 150 s : regarder ses logs (connexion à RDS ou Kafka) |
| `OOMKilled` | augmenter `resources.limits.memory` |
| `password authentication failed` | `make iam-test` ; vérifier utilisateur IAM, politique et rôle de BD |
| Les pods n'atteignent pas RDS ou MSK | vérifier `docker ps` et le pare-feu de l'hôte |
| Le consommateur ne traite rien | `kubectl -n shipping logs deploy/shipping-service-java-service -c app` |
| Pas de traces dans Tempo | `-c app` doit afficher `Picked up JAVA_TOOL_OPTIONS` ; regarder les logs du collecteur |
| Pas de lag dans Grafana | `kubectl -n observability logs deploy/kafka-lag-collector` |
| `make slo-drill` affiche `SKIP` | la page précédente est toujours active : attendre jusqu'à 30 minutes |
| `DEPRECATED: The legacy builder` | avertissement lors de la construction des images ; pas une erreur |
| Les collecteurs journalisent `connection refused` à l'installation | les backends démarrent encore ; cela se stabilise seul |

---

## 21. Versions

| Composant | Version |
|---|---|
| Fedora (noyau) | 44 (7.3.6) |
| Docker | 29.10.1 |
| minikube / Kubernetes | 1.32.0 / 1.28.3 |
| Terraform / fournisseur AWS / random | 1.17.3 / 6.75.0 / 3.9.1 |
| Helm | 3.17.3 et 4.2.2 (CI : 3.17.3) |
| Floci | 2.6.0 |
| Redpanda | v26.3.1 |
| PostgreSQL (RDS émulé) | 16 |
| Java / Spring Boot | 21 / 3.4.1 |
| Agent OpenTelemetry | 2.11.0 |
| AWS JDBC Wrapper / MSK IAM auth / SDK | 2.5.4 / 2.3.2 / 2.29.52 |
| Prometheus / Loki / Tempo / Grafana / Collector | 3.16.0 / 3.6.20 / 3.1.1 / 13.3.2 / 0.166.0 |
| Images de test | `curlimages/curl:8.11.1`, `amazon/aws-cli:2.43.4`, `postgres:16-alpine`, `kubeconform:v0.6.7` |

Consommation observée au repos : nœud minikube ~2,3 Gio (limite 8 Gio), Floci ~80 Mio, Redpanda ~110 Mio,
PostgreSQL ~45 Mio.
