# Projet Cloud — Web Application Haute Disponibilité

Infrastructure **AWS** entièrement décrite en **Terraform** pour le sujet n°2 du module Cloud Computing
(5ᵉ année) : une application web résiliente, scalable et sécurisée, déployée sur un VPC Multi-AZ.

> **Dossier du projet :** `C:\Users\thund\Desktop\projet-cloud`
> **Région par défaut :** `us-east-1`
> **Modèle de calcul :** EC2 + Auto Scaling Group
> **OS :** Ubuntu 24.04 LTS (toutes les EC2)
> **Base de données :** non incluse (l'application sera conteneurisée et branchée sur son propre stockage)

---

## 1. Objectifs du sujet et couverture

| Exigence du sujet | Implémentation dans ce projet |
|---|---|
| VPC Multi-AZ | VPC `10.0.0.0/16`, 2 AZ, sous-réseaux publics et privés, NAT Gateway par AZ |
| Répartition de charge via ALB | Application Load Balancer public + Target Group + health checks |
| Calcul en sous-réseau privé | Instances EC2 dans les sous-réseaux privés, sans IP publique |
| Reverse proxy / bastion en sous-réseau public | ALB public + bastion EC2 public (SSH restreint / SSM) |
| Stockage statique et médias sur S3 + CDN | Bucket S3 privé + CloudFront avec Origin Access Control (OAC) |
| Stockage partagé persistant entre serveurs | Amazon EFS monté sur `/mnt/efs` via un point d'accès |
| Instances EC2 pilotées par Auto Scaling | Launch Template + ASG + Target Tracking (CPU et requêtes) |
| Résilience | Multi-AZ, remplacement automatique des instances, EFS multi-mount targets |
| Sécurité | Sous-réseaux privés, Security Groups stricts, IAM least privilege, chiffrement, IMDSv2 |
| Observabilité | CloudWatch : métriques, alarmes, dashboard, logs (optionnels) |

---

## 2. Architecture cible

```mermaid
flowchart TB
    User["Utilisateur Internet"] --> CF["CloudFront (CDN)"]
    CF --> S3["S3 privé (assets, médias)"]
    User --> ALB["Application Load Balancer public<br/>2 sous-réseaux publics / 2 AZ"]

    subgraph VPC["VPC 10.0.0.0/16 - Multi-AZ"]
        subgraph AZ1["AZ us-east-1a"]
            PUB1["Subnet public 10.0.1.0/24<br/>ALB / NAT / Bastion"]
            PRIV1["Subnet privé 10.0.11.0/24<br/>EC2 app + mount EFS"]
        end
        subgraph AZ2["AZ us-east-1b"]
            PUB2["Subnet public 10.0.2.0/24<br/>ALB / NAT"]
            PRIV2["Subnet privé 10.0.12.0/24<br/>EC2 app + mount EFS"]
        end

        ALB --> APP1["EC2 nginx + Docker<br/>ASG"]
        ALB --> APP2["EC2 nginx + Docker<br/>ASG"]
        APP1 --> EFS["EFS partagé<br/>/mnt/efs"]
        APP2 --> EFS
        APP1 --> S3
        APP2 --> S3
        ADMIN["Administrateur"] --> BASTION["Bastion public"]
        BASTION --> APP1
        ADMIN -.->|SSM Session Manager| APP1
        ADMIN -.->|SSM Session Manager| APP2
    end

    ALB --> APP1
    ALB --> APP2
    APP1 --> CW["CloudWatch<br/>métriques / alarmes / dashboard"]
    APP2 --> CW
```

### Flux principaux

1. **Utilisateur → ALB** : requête HTTP/HTTPS sur le DNS de l'ALB.
2. **ALB → EC2 privées** : répartition sur les instances saines des deux AZ (port 80, nginx).
3. **nginx → conteneur** : reverse proxy local vers `127.0.0.1:8080` (ou page de démo).
4. **EC2 → EFS** : montage NFS partagé pour les fichiers persistants.
5. **EC2 → S3** : lecture/écriture des assets via le rôle IAM (pas de clé statique).
6. **Utilisateur → CloudFront → S3** : diffusion des assets statiques avec cache.
7. **Admin → bastion / SSM** : accès d'exploitation sans exposer les instances privées.

---

## 3. Arborescence

```text
projet-cloud/
├── README.md                     # Ce fichier
├── .gitignore
├── app/
│   └── README.md                 # Comment brancher son application conteneurisée
├── docs/
│   ├── ARCHITECTURE.md           # Détails techniques et choix de conception
│   ├── DEPLOIEMENT.md            # Procédure pas à pas, tests, dépannage
│   ├── SOUTENANCE.md             # Scénario de démo et questions/réponses
│   └── COUTS.md                  # Estimation de coût et optimisations
├── scripts/
│   ├── init.ps1
│   ├── plan.ps1
│   ├── apply.ps1
│   ├── destroy.ps1
│   └── test-failover.ps1
└── terraform/
    ├── versions.tf
    ├── providers.tf
    ├── main.tf
    ├── variables.tf
    ├── locals.tf
    ├── network.tf
    ├── security-groups.tf
    ├── alb.tf
    ├── compute.tf
    ├── efs.tf
    ├── s3-cloudfront.tf
    ├── bastion.tf
    ├── ecr.tf
    ├── monitoring.tf
    ├── outputs.tf
    ├── terraform.tfvars.example
    ├── backend.tf
    ├── backend.tf.example
    └── user_data/
        └── app-bootstrap.sh.tpl
```

---

## 4. Prérequis

- **Terraform** ≥ 1.5 (testé avec 1.17.1)
- **AWS CLI v2** configurée (`aws configure`)
- Un compte AWS avec les droits de création : VPC, EC2, IAM, ELB, EFS, S3, CloudFront, CloudWatch, ECR, SNS
- Droits suffisants pour créer des rôles IAM et des instances EC2
- Toutes les EC2 utilisent **Ubuntu 24.04 LTS** (AMI Canonical, sélection automatique)
- (Optionnel) Une paire de clés EC2 existante pour le SSH
- (Optionnel) Un certificat ACM dans `us-east-1` pour HTTPS

Vérifier l'identité AWS utilisée **avant tout** :

```powershell
aws sts get-caller-identity
```

---

## 5. Démarrage rapide

```powershell
cd C:\Users\thund\Desktop\projet-cloud\terraform

# 1. Copier et adapter la configuration
Copy-Item terraform.tfvars.example terraform.tfvars
notepad terraform.tfvars

# 2. Initialiser, valider, planifier
terraform init
terraform validate
terraform plan -out=tfplan

# 3. Appliquer (crée des ressources facturables)
terraform apply tfplan

# 4. Récupérer les sorties
terraform output
```

Ou avec les scripts fournis :

```powershell
cd C:\Users\thund\Desktop\projet-cloud
.\scripts\init.ps1
.\scripts\plan.ps1
.\scripts\apply.ps1
```

> ⚠️ **Coût** : l'architecture complète coûte environ **100–130 $/mois** en on-demand
> (voir `docs/COUTS.md`). Pensez à `terraform destroy` après la soutenance.

---

## 6. Variables principales

| Variable | Défaut | Description |
|---|---|---|
| `aws_region` | `us-east-1` | Région AWS |
| `project_name` | `webapp-ha` | Préfixe de nommage |
| `environment` | `dev` | `dev`, `staging` ou `prod` |
| `az_count` | `2` | Nombre d'AZ (2 ou 3) |
| `single_nat_gateway` | `false` | `true` = 1 NAT (économie), `false` = 1 NAT/AZ (HA) |
| `instance_type` | `t3.micro` | Type des instances web |
| `asg_min_size` / `asg_desired_capacity` / `asg_max_size` | `2` / `2` / `4` | Dimensionnement de l'ASG |
| `frontend_image` | `""` | Image Docker du frontend (port 80) ; vide = page de démonstration |
| `backend_image` | `""` | Image Docker du backend (port 3000) ; vide = pas de backend |
| `frontend_host_port` | `8080` | Port loopback publié sur l'hôte |
| `health_check_path` | `/health` | Chemin testé par l'ALB (doit prouver l'app) |
| `enable_bastion` | `true` | Créer le bastion public |
| `enable_eic_endpoint` | `false` | SSH sans clé via EC2 Instance Connect Endpoint |
| `admin_cidr` | `""` | CIDR SSH autorisé ; vide = SSM uniquement |
| `certificate_arn` | `""` | Certificat ACM pour HTTPS |
| `enable_cloudfront` | `true` | Activer CloudFront + OAC |
| `enable_ecr` | `true` | Créer le dépôt ECR |
| `alarm_email` | `""` | E-mail pour les alertes SNS |
| `enable_deletion_protection` | `false` | Protection de l'ALB |

Le détail complet est dans `terraform/variables.tf` et `terraform/terraform.tfvars.example`.

---

## 7. Sorties utiles

Après `terraform apply` :

| Output | Usage |
|---|---|
| `app_url` | URL publique de l'application (ALB) |
| `alb_dns_name` | DNS de l'ALB |
| `cloudfront_domain_name` | Domaine CloudFront des assets |
| `s3_bucket_name` | Bucket S3 des assets |
| `efs_file_system_id` | ID EFS |
| `autoscaling_group_name` | Nom de l'ASG (tests de failover) |
| `bastion_instance_id` | ID du bastion |
| `eic_endpoint_id` | ID de l'EC2 Instance Connect Endpoint (si activé) |
| `ssm_start_session_command` | Commande SSM prête à copier |
| `ecr_repository_urls` | Dépôts ECR `frontend` et `backend` |
| `cloudwatch_dashboard_url` | Dashboard CloudWatch |

---

## 8. Tester la haute disponibilité

### Test 1 — Répartition de charge Multi-AZ

```powershell
$url = terraform output -raw app_url
1..10 | ForEach-Object { (Invoke-WebRequest $url).Content | Select-String "Instance|Zone" }
```

L'ID d'instance et l'AZ doivent varier entre les appels.

### Test 2 — Remplacement automatique d'une instance

```powershell
cd C:\Users\thund\Desktop\projet-cloud
.\scripts\test-failover.ps1
```

L'ASG doit recréer une instance et revenir à 2 instances `InService`.

### Test 3 — Stockage partagé EFS

Se connecter à une instance via SSM, écrire un fichier dans `/mnt/efs/uploads`,
puis vérifier sa présence depuis l'autre instance. Voir `docs/DEPLOIEMENT.md`.

---

## 9. Brancher son application conteneurisée

Le projet est prêt pour une application Docker :

1. Construire les images `frontend` et `backend`, les pousser vers ECR avec un tag `sha-<commit>`.
2. Renseigner `frontend_image` et `backend_image` dans `terraform.tfvars`.
3. `terraform apply` : le Launch Template est mis à jour, l'ASG fait un rolling update.
4. Le frontend écoute sur `80`, le backend sur `3000` (réseau Docker `app-net`, alias `backend`).
5. `GET /health` doit répondre `200` : c'est ce que l'ALB teste.

Détails : `app/README.md` et `docs/DEPLOIEMENT.md`.

---

## 10. Sécurité

- Aucune instance applicative n'a d'IP publique.
- SSH uniquement depuis le bastion, et seulement si `admin_cidr` est renseigné.
- Accès recommandé : **SSM Session Manager** (pas de port 22 ouvert).
- SSH sans clé persistante possible via **EC2 Instance Connect Endpoint** (`enable_eic_endpoint = true`).
- Génération de clé SSH optionnelle : `.\scripts\create-keypair.ps1` (voir `docs/DEPLOIEMENT.md` §9.0).
- S3 : accès public bloqué, chiffrement SSE-S3, versioning, CloudFront via OAC.
- EFS : chiffré au repos, NFS limité au Security Group applicatif.
- IAM : rôle d'instance dédié, pas de clés d'accès sur les machines.
- IMDSv2 obligatoire sur toutes les instances.
- Volumes EBS chiffrés.
- HTTPS disponible dès qu'un certificat ACM est fourni.

---

## 11. Documentation détaillée

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — architecture, flux, sécurité, choix techniques
- [`docs/DEPLOIEMENT.md`](docs/DEPLOIEMENT.md) — procédure complète, tests, dépannage
- [`docs/SOUTENANCE.md`](docs/SOUTENANCE.md) — scénario de démonstration et Q/R
- [`docs/COUTS.md`](docs/COUTS.md) — estimation et optimisation des coûts
- [`docs/RAPPORT.md`](docs/RAPPORT.md) — squelette de rapport à compléter
- [`docs/NOTES-EXPLICATION.md`](docs/NOTES-EXPLICATION.md) — notes de compréhension, fichier par fichier
- [`docs/NOTES-EXPLICATION.pdf`](docs/NOTES-EXPLICATION.pdf) — **la même chose en PDF, prête à partager**
- [`docs/SCHEMA-ARCHITECTURE.png`](docs/SCHEMA-ARCHITECTURE.png) — schéma complet : cycle d'une requête + plan de contrôle Terraform
- [`app/README.md`](app/README.md) — intégration de l'application conteneurisée

> **Régénérer le PDF** après une modification des notes :
> `python docs/build_pdf.py` (nécessite `markdown`, `pymupdf` et Chrome).
>
> **Régénérer le schéma** : `python docs/build_schema.py` (produit le `.svg` puis le `.png`).
> Pour l'insérer dans un rapport Markdown : `![Architecture](SCHEMA-ARCHITECTURE.png)`.

---

## 12. Limites connues et améliorations possibles

- **Mono-région** : pas de réplication cross-region (DR).
- **Pas de WAF** : AWS WAF peut être ajouté devant l'ALB/CloudFront.
- **Pas de RDS** : l'application gère sa propre base (conteneurisée ou externe).
- **Pas de Route 53** : l'accès se fait par le DNS de l'ALB ; un domaine personnalisé peut être ajouté.
- **Pas de CI/CD** : pipeline GitHub Actions / CodePipeline possible.
- **Pas de tests automatisés** : Terratest ou `terraform test` peuvent compléter.
- **State distant** : activé (`terraform/backend.tf`, bucket S3 + `use_lockfile`). Le bucket se crée une fois avec `scripts/bootstrap-state.ps1`.
