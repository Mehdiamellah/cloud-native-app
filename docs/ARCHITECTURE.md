# Architecture technique

## 1. Vue d'ensemble

Le projet déploie une application web à haute disponibilité sur AWS, avec une séparation stricte
entre la zone exposée à Internet et la zone de calcul. Toute l'infrastructure est décrite en
Terraform, sans console AWS manuelle.

Principes retenus :

- **Multi-AZ** : chaque couche critique est répliquée sur au moins deux zones de disponibilité.
- **Défense en profondeur** : sous-réseaux publics/privés, Security Groups, IAM, chiffrement.
- **Élasticité** : Auto Scaling Group piloté par des métriques (CPU et requêtes ALB).
- **Stateless compute** : les instances web peuvent être remplacées à tout moment ; l'état persistant
  est dans EFS et S3.
- **Infrastructure as Code** : reproductible, versionnée, destructible.

---

## 2. Diagramme

```mermaid
flowchart LR
    Internet((Internet)) --> ALB[ALB public]
    Internet --> CF[CloudFront]
    CF --> S3[(S3 assets)]

    subgraph VPC["VPC 10.0.0.0/16"]
        subgraph Public["Sous-réseaux publics"]
            ALB
            NAT[NAT Gateway x2]
            BASTION[Bastion]
        end

        subgraph Private["Sous-réseaux privés"]
            ASG[Auto Scaling Group]
            EC2A[EC2 app - AZ a]
            EC2B[EC2 app - AZ b]
            EFS[(EFS)]
        end

        ALB --> EC2A
        ALB --> EC2B
        EC2A --> EFS
        EC2B --> EFS
        EC2A --> S3
        EC2B --> S3
        EC2A --> NAT
        EC2B --> NAT
        BASTION --> EC2A
        BASTION --> EC2B
    end

    CW[CloudWatch] --- ASG
    CW --- ALB
    CW --- EFS
```

---

## 3. Plan d'adressage

| Élément | CIDR / valeur | AZ | Rôle |
|---|---|---|---|
| VPC | `10.0.0.0/16` | — | Réseau principal |
| Subnet public 1 | `10.0.1.0/24` | `us-east-1a` | ALB, NAT 1, bastion |
| Subnet public 2 | `10.0.2.0/24` | `us-east-1b` | ALB, NAT 2 |
| Subnet public 3 (option) | `10.0.3.0/24` | `us-east-1c` | ALB, NAT 3 |
| Subnet privé 1 | `10.0.11.0/24` | `us-east-1a` | EC2 app, mount target EFS |
| Subnet privé 2 | `10.0.12.0/24` | `us-east-1b` | EC2 app, mount target EFS |
| Subnet privé 3 (option) | `10.0.13.0/24` | `us-east-1c` | EC2 app, mount target EFS |

Les sous-réseaux publics ont une route `0.0.0.0/0` vers l'Internet Gateway.
Les sous-réseaux privés ont une route `0.0.0.0/0` vers un NAT Gateway de leur AZ
(ou vers un NAT unique si `single_nat_gateway = true`).

Un **VPC Gateway Endpoint S3** est créé : le trafic S3 des instances privées ne passe pas par le NAT,
ce qui réduit les coûts et améliore la sécurité.

---

## 4. Composants

### 4.1 Réseau

- `aws_vpc` avec DNS hostnames/support activés.
- `aws_internet_gateway` pour les sous-réseaux publics.
- `aws_nat_gateway` + `aws_eip` : un par AZ par défaut (haute disponibilité).
- Tables de routage publiques et privées, une table privée par AZ.
- `aws_vpc_endpoint` de type Gateway pour S3.
- **Pas de VPC Flow Logs** : coût au Go ingéré, sans alarme associée. Choix assumé et documenté.

### 4.2 Sécurité réseau

| Security Group | Entrée | Sortie |
|---|---|---|
| `alb` | 80 depuis `0.0.0.0/0` ; 443 si certificat | 80 vers `app` |
| `app` | 80 depuis `alb` ; 22 depuis `bastion` | Tout (paquets, ECR, S3, SSM, CloudWatch) |
| `efs` | 2049 depuis `app` | — |
| `bastion` | 22 depuis `admin_cidr` (si renseigné) | Tout |

Aucune règle entrante large n'est appliquée aux instances applicatives. Elles n'ont pas d'IP publique.

### 4.3 Application Load Balancer

- ALB `internet-facing`, dans les sous-réseaux publics, sur au moins deux AZ.
- Target Group de type `instance`, port 80, health check HTTP sur `/` (configurable).
- Listener HTTP 80 : forward direct, ou redirection 301 vers HTTPS si `certificate_arn` est fourni.
- Listener HTTPS 443 optionnel avec politique TLS 1.3/1.2.
- `drop_invalid_header_fields = true`, `idle_timeout = 60`.
- `deregistration_delay = 30` pour des déploiements rapides.

### 4.4 Calcul

- **Launch Template** basé sur Ubuntu 24.04 LTS (AMI Canonical `ubuntu/images/hvm-ssd*/ubuntu-noble-24.04-amd64-server-*`).
- Type `t3.micro` par défaut, volume racine gp3 20 Go chiffré.
- IMDSv2 obligatoire (`http_tokens = "required"`).
- Rôle IAM d'instance : SSM, CloudWatch Agent, ECR (lecture), S3 (assets), EFS, Parameter Store.
- `user_data` :
  1. installe nginx, EFS utils, CloudWatch Agent, Docker ;
  2. monte EFS via un point d'accès sur `/mnt/efs` (avec retry) ;
  3. démarre Docker et le CloudWatch Agent ;
  4. si `frontend_image` est fourni : réseau Docker `app-net`, puis `docker run` du
     backend (alias réseau `backend`), puis du frontend sur `127.0.0.1:8080` ;
     sinon : page de démonstration statique ;
  5. configure nginx en reverse proxy (ou serveur statique) ;
  6. vérifie que `GET /health` répond 200, sinon l'instance est déclarée en échec.

- **Auto Scaling Group** :
  - min 2 / desired 2 / max 4 par défaut ;
  - réparti sur les sous-réseaux privés des différentes AZ ;
  - health check ELB avec grâce de 300 s ;
  - `instance_refresh` en rolling update (50 % de capacité saine) ;
  - remplacement automatique des instances unhealthy.

- **Scaling policies** :
  - Target Tracking CPU à 60 % ;
  - Target Tracking `ALBRequestCountPerTarget` à 1 000 requêtes/cible.

### 4.5 Stockage

#### S3 + CloudFront

- Bucket S3 privé, nom unique (`<projet>-<env>-assets-<random>`).
- Accès public bloqué (`block_public_acls`, `block_public_policy`, etc.).
- Chiffrement SSE-S3, versioning activé.
- Lifecycle : transition vers `STANDARD_IA` après 30 jours, expiration des versions non courantes,
  abandon des uploads multipart incomplets après 7 jours.
- CORS configurable pour les uploads navigateur.
- CloudFront avec **Origin Access Control (OAC)** : seul CloudFront peut lire le bucket.
- Cache policy `Managed-CachingOptimized`, redirection HTTP → HTTPS, IPv6 activé.

#### EFS

- Système de fichiers chiffré, mode `generalPurpose`, débit `elastic`.
- Un mount target par AZ dans les sous-réseaux privés.
- Point d'accès applicatif : UID/GID 1000, répertoire racine `/app`, permissions `0755`.
- Monté sur `/mnt/efs` via TLS et le point d'accès.
- Sauvegardes AWS Backup optionnelles (`enable_efs_backup = true`).
- Cycle de vie : transition vers Infrequent Access après 30 jours.

### 4.6 Bastion et accès d'exploitation

- Instance EC2 `t3.micro` dans le premier sous-réseau public.
- Rôle IAM SSM : accès via **Session Manager** sans port 22 ouvert.
- SSH classique possible uniquement si `admin_cidr` est renseigné et si `key_name` est fourni.
- Les instances privées sont également accessibles via SSM (rôle attaché), ce qui évite de dépendre
  du bastion pour le diagnostic.
- **EC2 Instance Connect Endpoint** optionnel (`enable_eic_endpoint = true`) : SSH vers les instances
  privées sans IP publique, sans bastion et sans clé persistante. L'AWS CLI génère une clé éphémère,
  poussée via l'API EC2 Instance Connect et contrôlée par IAM.

### 4.7 Observabilité

- CloudWatch Agent sur chaque instance : CPU, mémoire, disque `/` et `/mnt/efs`.
- Alarmes :
  - `HTTPCode_ELB_5XX_Count` > 10 sur 2 périodes ;
  - `UnhealthyHostCount` > 0 ;
  - `TargetResponseTime` p90 > 2 s ;
  - `CPUUtilization` ASG > 80 %.
- Notifications SNS par e-mail si `alarm_email` est renseigné.
- Dashboard CloudWatch : ALB, cibles saines, CPU ASG, EFS.
- **Pas de VPC Flow Logs** : facturés au Go ingéré, sans alarme associée.

---

## 5. Haute disponibilité : mécanismes et scénarios

### 5.1 Mécanismes

| Mécanisme | Effet |
|---|---|
| Multi-AZ | Perte d'une AZ sans interruption de service |
| ALB multi-AZ | Le DNS de l'ALB bascule vers les nœuds disponibles |
| ASG multi-AZ | Les instances sont réparties et remplacées automatiquement |
| Health checks ALB | Trafic envoyé uniquement aux instances saines |
| EFS multi-mount targets | Le stockage reste accessible depuis les autres AZ |
| NAT par AZ | Les instances privées gardent une sortie Internet si une AZ tombe |
| Target Tracking | Montée en charge automatique sous charge |
| `instance_refresh` | Remplacement progressif sans coupure |

### 5.2 Scénario : perte d'une instance

1. L'instance ne répond plus au health check.
2. L'ALB la retire du Target Group.
3. L'ASG détecte l'état unhealthy et termine l'instance.
4. Une nouvelle instance est lancée dans un sous-réseau privé.
5. `user_data` monte EFS et démarre l'application.
6. L'ALB la remet en service après succès du health check.

**Impact utilisateur** : aucune interruption si au moins une autre instance est saine.

### 5.3 Scénario : perte d'une AZ

1. Les instances de l'AZ disparaissent.
2. L'ALB route vers les instances de l'autre AZ.
3. L'ASG recrée des instances dans les AZ disponibles.
4. EFS reste accessible via le mount target de l'AZ survivante.
5. Le NAT de l'AZ survivante assure la sortie Internet.

**Impact** : capacité réduite temporairement, service maintenu.

### 5.4 Scénario : pic de charge

1. CPU > 60 % ou requêtes/cible > 1 000.
2. Target Tracking ajoute des instances (jusqu'à `asg_max_size`).
3. L'ALB répartit la charge sur les nouvelles instances.
4. Retour à la normale : scale-in progressif.

---

## 6. Sécurité

### 6.1 Isolation réseau

- Calcul en sous-réseau privé, sans IP publique.
- ALB et bastion uniquement en sous-réseau public.
- Security Groups en référencement croisé (pas de CIDR large entre couches).
- S3 accessible via Gateway Endpoint, sans passer par Internet.

### 6.2 Identité et accès

- Rôle IAM d'instance dédié, aucun secret dans le code.
- Policies gérées AWS pour SSM, CloudWatch, ECR.
- Policy inline limitée au bucket S3 du projet, à EFS et aux paramètres SSM du projet.
- IMDSv2 obligatoire pour limiter le SSRF.
- Accès administrateur recommandé via SSM Session Manager.

### 6.3 Chiffrement

- EBS chiffré (volume racine).
- EFS chiffré au repos.
- S3 SSE-S3 + TLS en transit via CloudFront.
- HTTPS possible sur l'ALB avec ACM.
- Communications EFS via TLS (`mount -t efs -o tls`).

### 6.4 Bonnes pratiques appliquées

- Principe du moindre privilège IAM.
- Pas de bucket public.
- Versioning S3 et cycle de vie.
- Journaux et métriques CloudWatch.
- `admin_cidr` vide par défaut : SSH fermé.
- `enable_deletion_protection` disponible pour la production.

---

## 7. Choix de conception

### Pourquoi EC2 + ASG plutôt qu'ECS Fargate ?

Le sujet propose les deux. EC2 + ASG a été retenu pour :

- la lisibilité pédagogique (réseau, IAM, user_data, ASG) ;
- la démonstration directe du montage EFS et du reverse proxy nginx ;
- la possibilité d'héberger une application conteneurisée avec Docker sans orchestration supplémentaire ;
- un coût maîtrisé avec des `t3.micro`.

ECS Fargate reste une évolution naturelle : le code Terraform peut être adapté en remplaçant
le Launch Template/ASG par une Task Definition et un Service ECS.

### Pourquoi EFS et pas seulement S3 ?

- S3 est idéal pour les assets statiques et les médias.
- EFS fournit un système de fichiers POSIX partagé, utile pour les uploads, les sessions,
  les fichiers temporaires ou une base conteneurisée.
- Les deux sont complémentaires : S3 pour le durable/global, EFS pour le partagé/POSIX.

### Pourquoi CloudFront + OAC ?

- Le bucket reste **totalement privé**.
- CloudFront fournit le cache, le TLS et l'accélération mondiale.
- OAC est la méthode recommandée par AWS (remplace OAI).

### Pourquoi un NAT par AZ ?

- Si une AZ tombe, les instances des autres AZ conservent une sortie Internet.
- C'est le choix « haute disponibilité » ; `single_nat_gateway = true` permet d'économiser.

---

## 8. Limites et évolutions

| Limite | Évolution possible |
|---|---|
| Mono-région | Réplication S3 cross-region, AMI copiées, Route 53 failover |
| Pas de WAF | AWS WAF devant ALB/CloudFront, règles OWASP |
| Pas de RDS | RDS Multi-AZ ou Aurora Serverless |
| Pas de domaine personnalisé | Route 53 + certificat ACM + alias ALB/CloudFront |
| Pas de CI/CD | GitHub Actions + `terraform plan/apply`, build/push ECR |
| State local | Backend S3 + verrouillage natif (`use_lockfile`) |
| Pas de tests | `terraform test`, Terratest, Checkov/tfsec |
| Base conteneurisée sur ASG | Déconseillé : utiliser une instance dédiée ou RDS |
