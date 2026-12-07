# Notes de compréhension — Projet « Web Application Haute Disponibilité »

> Document de travail issu des échanges de conception.
> Objectif : pouvoir **expliquer chaque choix** du projet à un binôme, à un professeur ou à un jury,
> avec des mots simples et des images mentales.
>
> À lire dans l'ordre, ou à utiliser comme aide-mémoire avant une soutenance.

---

> **Dernière mise à jour : 7 décembre 2026.**
> Ajout des annexes **D**, **E**, **F**, **G** et **H** et des approfondissements issus des échanges :
> `deregistration_delay`, health check (`interval` / `timeout` / `matcher`), listeners et `dynamic`,
> HSTS et sécurité du port 80, `creation_token`, permissions POSIX de l'access point EFS,
> cycle de vie S3 complet (âge vs accès, minimum 128 Ko, delete markers),
> alarmes CloudWatch, `treat_missing_data`, SNS, et le choix assumé de ne pas utiliser de Flow Logs.

### État d'avancement

| | Fichiers |
|---|---|
| ✅ **Traités en profondeur** (7) | `network.tf`, `security-groups.tf`, `compute.tf`, `alb.tf`, `efs.tf`, `s3-cloudfront.tf`, `monitoring.tf` |
| ⏳ **Restants** (8) | dont **1 de fond** : `user_data` |

### Les huit annexes

| Annexe | Sujet |
|---|---|
| **A** | `security-groups.tf` — la matrice des flux |
| **B** | `lifecycle` et `count` — remplacer vs exister |
| **C** | `compute.tf` — IAM, AMI, Launch Template, ASG, scaling |
| **D** | `alb.tf` — target group, health checks, listeners 80/443, TLS |
| **E** | Détruire proprement et ne rien payer |
| **F** | `efs.tf` — NFS partagé, access point, mount targets, chiffrement |
| **G** | `s3-cloudfront.tf` — bucket privé, OAC, SigV4, cycle de vie |
| **H** | `monitoring.tf` — alarmes, SNS, dashboard (sans Flow Logs) |

---

## Sommaire

1. [Vocabulaire de base](#1-vocabulaire-de-base)
2. [SSM : le terminal sans clé](#2-ssm--le-terminal-sans-clé)
3. [SSH sans fichier `.pem` : EC2 Instance Connect Endpoint](#3-ssh-sans-fichier-pem--ec2-instance-connect-endpoint)
4. [Clés SSH et Auto Scaling Group](#4-clés-ssh-et-auto-scaling-group)
5. [Modules Terraform vs fichiers plats](#5-modules-terraform-vs-fichiers-plats)
6. [`network.tf` : le terrain et les routes](#6-networktf--le-terrain-et-les-routes)
7. [ALB : pourquoi deux subnets publics](#7-alb--pourquoi-deux-subnets-publics)
8. [Bastion vs ALB : deux métiers différents](#8-bastion-vs-alb--deux-métiers-différents)
9. [Coûts et optimisation](#9-coûts-et-optimisation)
10. [Questions de jury — réponses prêtes](#10-questions-de-jury--réponses-prêtes)
11. [Les 10 erreurs à ne pas dire](#11-les-10-erreurs-à-ne-pas-dire)
12. [Annexe A — `security-groups.tf` : qui parle à qui](#annexe-a--security-groupstf--qui-parle-à-qui)
13. [Annexe B — `lifecycle` et `count` : remplacer vs exister](#annexe-b--lifecycle-et-count--remplacer-vs-exister)
14. [Annexe C — `compute.tf` : IAM, moule et ASG](#annexe-c--computetf--iam-moule-et-asg)
15. [Annexe D — `alb.tf` : le portier de l'immeuble](#annexe-d--albtf--le-portier-de-limmeuble)
16. [Annexe E — Détruire proprement (et ne rien payer)](#annexe-e--détruire-proprement-et-ne-rien-payer)
17. [Annexe F — `efs.tf` : le meuble à tiroirs partagé](#annexe-f--efstf--le-meuble-à-tiroirs-partagé)
18. [Annexe G — `s3-cloudfront.tf` : le coffre-fort et le livreur](#annexe-g--s3-cloudfronttf--le-coffre-fort-et-le-livreur)
19. [Annexe H — `monitoring.tf` : les capteurs et la sonnette](#annexe-h--monitoringtf--les-capteurs-et-la-sonnette)
20. [Reste à analyser — feuille de route](#reste-à-analyser--feuille-de-route)

---

## 1. Vocabulaire de base

| Terme | Définition simple | Image |
|---|---|---|
| **Clé publique** | La serrure, installée sur la machine | On peut la donner à tout le monde |
| **Clé privée** | La clé de ta poche | Ne quitte jamais ton disque |
| **`.pem`** | Un fichier contenant la **clé privée** | C'est ce que tu passes à `ssh -i` |
| **SSH** | Programme qui ouvre un terminal distant | Nécessite une clé ou un mot de passe |
| **IP** | Adresse d'une machine | Peut changer |
| **Port** | Porte numérotée sur la machine | 22 = SSH, 80 = HTTP, 443 = HTTPS |
| **Bastion** | Machine « sas » exposée sur Internet | Le hall d'entrée de l'immeuble |
| **VPC** | Réseau privé virtuel | Le terrain clôturé |
| **Subnet** | Découpage du VPC | Une rue du lotissement |
| **AZ** | Zone de disponibilité = bâtiment indépendant | Un secteur de la ville avec son propre réseau |
| **CIDR** | Plage d'adresses (`10.0.0.0/16`) | « La rue 10.0.11 » |
| **Security Group** | Pare-feu par ressource | Le videur qui vérifie qui entre |
| **ASG** | Groupe qui ajoute/retire des machines | Un chef d'équipe automatique |
| **Launch Template** | Modèle de création des instances | Le moule à gâteau |

### Le CIDR en 30 secondes

| Écriture | Adresses | Image |
|---|---|---|
| `/16` | 65 536 | tout un quartier |
| `/24` | 256 | une rue |
| `/28` | 16 | une impasse |
| `/32` | 1 | une seule maison |

> **Règle :** plus le chiffre après la barre est grand, plus la plage est petite.

**AWS réserve 5 adresses par subnet** → un `/24` = 251 adresses utilisables.

---

## 2. SSM : le terminal sans clé

### L'idée

**Le sens de la connexion est inversé.**

```
Ton PC  ──HTTPS 443 sortant──►  Service SSM (AWS)  ◄──HTTPS 443 sortant──  Agent sur l'EC2
```

- L'agent SSM (`amazon-ssm-agent`) tourne sur la machine et **appelle AWS** au démarrage.
- Il reste connecté et s'enregistre comme *managed instance*.
- Quand tu demandes une session, AWS relie ta demande à cette connexion **déjà ouverte**.

**Image :** la machine a un **câble privé permanent** vers le standard de l'immeuble. Tu appelles le standard, il te branche sur la ligne déjà ouverte. Tu n'as jamais eu besoin de la porte de la rue.

### Ce que ça supprime

- ❌ aucun port 22 ouvert ;
- ❌ aucune IP publique nécessaire ;
- ❌ aucune clé SSH ;
- ❌ aucun bastion nécessaire.

### Ce que ça demande

| Condition | Pourquoi | Où c'est géré |
|---|---|---|
| Agent SSM installé | c'est lui qui « appelle le standard » | `user_data/app-bootstrap.sh.tpl`, `bastion.tf` |
| Rôle IAM `AmazonSSMManagedInstanceCore` | c'est le badge | `compute.tf`, `bastion.tf` |
| Sortie HTTPS 443 | pour joindre AWS | NAT Gateway (`network.tf`) |
| Droit `ssm:StartSession` | côté humain | compte AWS |

### La commande

```powershell
aws ssm start-session --target i-0abc123def456789
```

Résultat : un terminal normal `ubuntu@ip-10-0-11-25:~$`.

### Limite honnête

SSM **n'est pas SSH**. Pas de `scp`, pas de `sftp`, pas de `~/.ssh/config`.
Pour du transfert de fichiers : port forwarding, ou S3.

```powershell
aws ssm start-session --target i-0123 `
  --document-name AWS-StartPortForwardingSession `
  --parameters '{"portNumber":["80"],"localPortNumber":["8080"]}'
```

---

## 3. SSH sans fichier `.pem` : EC2 Instance Connect Endpoint

### La vérité à assumer

> **SSH sans aucun identifiant n'existe pas.**
> Le protocole exige une clé ou un mot de passe. Ce n'est pas une limite d'AWS.

Ce qu'on peut supprimer, c'est la **clé persistante**. Et pour ça : **EC2 Instance Connect Endpoint (EICE)**.

### Le mécanisme

**Image :** à l'hôtel, tu n'as pas de clé de chambre. Tu montres ta pièce d'identité (ton compte AWS), la réception te donne une **carte valable 1 minute**.

1. Ton PC fabrique une paire de clés **en mémoire** ;
2. il envoie la clé **publique** à la machine via une API AWS ;
3. cette clé est valable **60 secondes** ;
4. la connexion SSH s'établit ;
5. la session finit, la clé disparaît. **Aucun fichier écrit.**

### La commande

```powershell
aws ec2-instance-connect ssh `
  --instance-id i-0abc123def456789 `
  --os-user ubuntu `
  --connection-type eice
```

### Prérequis

- `enable_eic_endpoint = true` dans Terraform ;
- paquet `ec2-instance-connect` sur l'instance (ajouté au user data) ;
- **AWS CLI ≥ 2.34** (`winget upgrade Amazon.AWSCLI`) ;
- droit IAM `ec2-instance-connect:OpenTunnel`.

### Les trois niveaux d'accès

| Besoin | Solution | Clé ? |
|---|---|---|
| Un terminal, simplement | SSM | ❌ aucune |
| Du vrai SSH sans `.pem` | EC2 Instance Connect Endpoint | ❌ clé éphémère 60 s |
| Du SSH classique | `key_name` + `create-keypair.ps1` | ✅ une clé locale |

### Alternative si on veut une clé classique

`scripts/create-keypair.ps1` génère la paire **localement** et n'envoie que la **partie publique** à AWS (`import-key-pair`).
La clé privée ne quitte jamais le disque, n'est jamais dans AWS, jamais dans le state Terraform.

---

## 4. Clés SSH et Auto Scaling Group

### La règle

> **Une seule clé ouvre toutes les instances de l'ASG**, présentes et futures.

**Pourquoi ?** La clé est déclarée **une seule fois** dans le **Launch Template** :

```hcl
key_name = var.key_name != "" ? var.key_name : null
```

Toutes les instances fabriquées avec ce moule reçoivent la même clé publique.

**Image :** 100 portes fabriquées à partir du même plan → les 100 s'ouvrent avec la même clé physique.

### Le vrai problème : l'adresse, pas la clé

Les IP changent. Donc **on ne vise jamais une IP, on vise un ID d'instance**.

```powershell
aws ec2 describe-instances `
  --filters "Name=tag:aws:autoscaling:groupName,Values=webapp-ha-dev-app-asg" `
            "Name=instance-state-name,Values=running" `
  --query 'Reservations[].Instances[].[InstanceId,PrivateIpAddress]' `
  --output table
```

- L'**ID d'instance** est stable pendant toute la vie de la machine ;
- l'**IP** ne l'est pas.

### Bastion + instances privées

**Une seule paire de clés pour tout.** Le bastion et les instances privées viennent du même moule.

**ProxyJump (recommandé)** — la clé reste sur ton PC :

```powershell
ssh -J ubuntu@<IP_BASTION> -i "$HOME\.ssh\webapp-ha-dev-key" ubuntu@10.0.11.25
```

**Agent forwarding** (`ssh -A`) — fonctionne, mais tout root sur le bastion peut utiliser ton agent.

> **Pas de `.pem` par instance. Jamais.**

---

## 5. Modules Terraform vs fichiers plats

### La vérité qui débloque tout

> **Terraform ne lit pas « des fichiers ». Il lit un dossier.**
> Tous les `.tf` d'un dossier sont collés et lus comme **un seul document**.

- Les noms de fichiers sont **pour les humains** ;
- les **sous-dossiers sont ignorés** (`user_data/` n'est pas du Terraform) ;
- **un dossier Terraform = un module**. Toujours.

**Preuve dans le projet :** `aws_vpc.this` est créé dans `network.tf` et utilisé dans `security-groups.tf`, **sans aucun import**. Parce que c'est le même document.

### Donc la vraie question

> Pas « module ou pas module ? » — tu en utilises déjà un (le **module racine**).
> Mais : **un seul module, ou plusieurs ?**

### Le module = un moule

| Mot | Ce que c'est | Image |
|---|---|---|
| Module | un dossier avec des `.tf` | le moule |
| Module racine | le dossier où tu tapes `apply` | le moule utilisé maintenant |
| Module enfant | un module appelé par un autre | un moule rangé dans l'atelier |
| `source` | le chemin du moule | l'étagère |
| Input / variable | ce qu'on verse dans le moule | les ingrédients |
| Output | ce que le moule rend | le gâteau |

```hcl
module "network" {
  source = "./modules/network"

  vpc_cidr = "10.0.0.0/16"
  az_count = 2
}

# récupérer une sortie
vpc_id = module.network.vpc_id
```

### Ce qui change, ce qui ne change pas

| | Fichiers plats | Module |
|---|---|---|
| Code du VPC | identique | **identique** |
| Nombre de ressources | 70 | **70** |
| `terraform apply` | pareil | **pareil** |
| Adresse dans le state | `aws_vpc.this` | `module.network.aws_vpc.this` |
| Référence | `aws_vpc.this.id` | `module.network.vpc_id` |

> **Un module ne crée pas « mieux ». Il range mieux.**

### Le risque du refactor

Déplacer du code dans un module change l'adresse dans le **state** (le carnet de bord de Terraform).
Terraform croit alors à une destruction + recréation.

**Solutions :**
- `terraform state mv aws_vpc.this module.network.aws_vpc.this` ;
- ou un bloc `moved`.

> **À faire AVANT le premier `apply`.** Après, c'est risqué.

### Pourquoi le projet n'utilise pas de modules

| Raison | Explication |
|---|---|
| Un seul environnement | la réutilisation n'apporte rien |
| Volume maîtrisé | 12 fichiers, ~1 400 lignes, 70 ressources |
| Lisibilité pour le jury | 1 fichier = 1 couche d'architecture |
| Dépendances visibles | `vpc_id = aws_vpc.this.id` se lit directement |

**Ce qu'un module apporterait :**

1. **Réutilisation** — corriger 1 fois au lieu de N (quand il y a N environnements) ;
2. **Standard** — impossible d'oublier un réglage critique (ex. `enable_dns_hostnames`) ;
3. **Abstraction** — 6 lignes au lieu de 130.

**Ce qu'il coûte :** indirection, lecture moins directe, refactor du state.

### Modules ≠ environnements (deux axes indépendants)

|  | 1 environnement | Plusieurs environnements |
|---|---|---|
| **Sans module** | 👉 **le projet actuel** : simple, lisible | enfer : copies, dérive, oublis |
| **Avec module** | sur-dimensionné | cas d'usage idéal |

> Les modules ne **créent** pas les environnements.
> Les environnements sont la **raison n°1** d'utiliser des modules, pas la seule.

### La phrase pour le jury

> « Le projet est volontairement organisé en fichiers plats plutôt qu'en modules. Trois raisons : un seul environnement est déployé, donc la réutilisation serait nulle ; le volume reste maîtrisé ; et la lisibilité pour le jury est supérieure, chaque fichier correspondant à une couche de l'architecture. La modularisation est prévue dès qu'un second environnement sera nécessaire, via des blocs `moved`. »

---

## 6. `network.tf` : le terrain et les routes

### L'analogie du lotissement

| Élément AWS | Dans le lotissement |
|---|---|
| VPC | le terrain clôturé |
| Subnet | une rue |
| AZ | un secteur de la ville (réseau indépendant) |
| Subnet public | rue avec boîte aux lettres sur la voie publique |
| Subnet privé | rue intérieure, sans accès depuis la rue |
| Internet Gateway | le portail principal |
| NAT Gateway | le concierge : sort acheter pour toi, personne n'entre par lui |
| Route table | les panneaux indicateurs |
| Endpoint S3 | un souterrain privé vers l'entrepôt |

### Le plan d'adressage

```
10.0.0.0/16   ← le VPC (65 536 adresses)

├── 10.0.1.0/24    PUBLIC,  AZ 1
├── 10.0.2.0/24    PUBLIC,  AZ 2
├── 10.0.11.0/24   PRIVÉ,   AZ 1
└── 10.0.12.0/24   PRIVÉ,   AZ 2
```

**Pourquoi `.11` / `.12` ?** Lisibilité : `10.0.1x` = privé, `10.0.0x` = public. Et `10.0.3` à `10.0.10` restent libres.

### Le bloc `check`

```hcl
check "subnet_cidrs_count" {
  assert {
    condition     = length(var.public_subnet_cidrs) >= var.az_count && ...
    error_message = "Fournir au moins az_count CIDR..."
  }
}
```

- Vérifie la cohérence avant construction ;
- **ne crée aucune ressource** ;
- produit un **avertissement**, pas une erreur bloquante.

> **Nuance à connaître :** ce n'est pas un verrou, c'est un détecteur de fumée.
> Pour bloquer, on utilise `validation` dans la variable ou une `precondition`.

### Anatomie d'une ressource

```hcl
resource "aws_vpc" "this" {
```

| Morceau | Nom | Qui choisit | Sens |
|---|---|---|---|
| `resource` | mot-clé | Terraform | « je déclare un objet » |
| `"aws_vpc"` | **type** | le provider | le modèle d'objet |
| `"this"` | **nom local** | **toi** | le surnom dans ton code |

Accès : `aws_vpc.this.id`, `aws_vpc.this.cidr_block`.

> `resource` **déclare**, il ne **crée** pas. La création a lieu à l'`apply`.

### Le VPC

```hcl
resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  ...
}
```

| Ligne | Rôle |
|---|---|
| `cidr_block` | la plage d'adresses du terrain |
| `enable_dns_support` | DNS interne (défaut AWS) |
| `enable_dns_hostnames` | **nom DNS pour les instances** |

> **`enable_dns_hostnames` est critique : sans elle, EFS ne se monte pas.**
> Le montage passe par un nom DNS. C'est un réglage discret dont l'oubli ne se voit que des semaines plus tard.
> **C'est l'exemple parfait pour justifier un module** (on ne peut pas l'oublier).

### `merge` et les tags

```hcl
tags = merge(local.common_tags, {
  Name = "${local.name_prefix}-vpc"
})
```

| Élément | Rôle |
|---|---|
| `local.common_tags` | la map des tags communs, définie **une fois** |
| `{ Name = ... }` | une map à la volée pour le tag spécifique |
| `"${...}"` | remplace par la valeur, puis colle le texte autour |
| `merge(a, b)` | fusionne ; **en cas de doublon, la droite gagne** |

**Résolution complète :**

```
var.project_name = "webapp-ha"
var.environment  = "dev"
      ↓
local.name_prefix = "webapp-ha-dev"
      ↓
"${local.name_prefix}-vpc" = "webapp-ha-dev-vpc"
```

**Résultat final, identique à :**

```hcl
tags = {
  Project     = "webapp-ha"
  Environment = "dev"
  ManagedBy   = "Terraform"
  Owner       = "etudiant"
  Name        = "webapp-ha-dev-vpc"
}
```

> **Pourquoi `Name` n'est pas dans `common_tags` ?** Parce que chaque ressource doit avoir un nom **différent**.

> **`providers.tf` applique aussi `default_tags`** : double sécurité assumée.
> Le provider garantit la couverture ; le bloc local garantit la lisibilité et porte le nom unique.

### Public vs privé : la vérité

> **Un subnet n'est pas public par nature. Il l'est par sa table de routage.**

| Route par défaut | Résultat |
|---|---|
| `0.0.0.0/0` → **Internet Gateway** | subnet **public** |
| `0.0.0.0/0` → **NAT Gateway** | subnet **privé** |
| aucune route `0.0.0.0/0` | isolé |

Il faut **trois** choses pour un subnet public : la route, l'association, et l'IGW.

> **Question piège :** « l'Internet Gateway rend-elle un subnet public ? »
> **Non.** Elle ne fait que rendre la route possible. C'est la **table de routage** qui décide.

### `count` : la photocopieuse

```hcl
count = var.az_count
```

- crée **N** exemplaires ;
- `count.index` vaut 0, 1, 2… ;
- on y accède par `aws_subnet.public[0]`.

### `local.azs` : ne jamais coder les AZ en dur

```hcl
azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)
```

On demande à AWS quelles zones sont disponibles, puis on prend les N premières.

**Pourquoi ?** `us-east-1a` ne désigne pas le même bâtiment selon le compte AWS. Coder en dur casse la portabilité.

### Le NAT Gateway

**Le problème :** les instances privées doivent sortir (apt, Docker, SSM, logs) sans être joignables.

**Image :** le concierge. Il sort pour toi, mais personne n'entre par lui.

**Pourquoi c'est asymétrique ?** La table de traduction n'existe que pour les connexions **initiées de l'intérieur**. Ce n'est pas une règle de pare-feu : c'est structurel.

**Détail clé :**

> **Le NAT vit dans un subnet PUBLIC**, même s'il sert les subnets privés.
> Sinon il n'aurait pas de route vers l'IGW.

**Coût :** ~0,045 $/h (≈ 33 $/mois) + 0,045 $/Go.

### `single_nat_gateway` : le compromis

```hcl
variable "single_nat_gateway" {
  default = false   # ← HA par défaut
}
```

```hcl
nat_gateway_id = var.single_nat_gateway ? aws_nat_gateway.this[0].id : aws_nat_gateway.this[count.index].id
```

| `single_nat_gateway` | NAT créés | Coût | Comportement |
|---|---|---|---|
| `false` (défaut) | 2 (un par AZ) | ≈ 66 $/mois | HA complète |
| `true` | 1 | ≈ 33 $/mois | mode dégradé assumé |

**Pourquoi le ternaire est obligatoire :** en mode mono-NAT, `this[1]` n'existe pas.
Sans le ternaire → `Error: Invalid index`.

**Ce qui casse si l'AZ du NAT tombe :**

| Composant | État |
|---|---|
| Instances de cette AZ | ❌ mortes |
| Instances de l'autre AZ | ✅ vivantes |
| **Le site** | ✅ **fonctionne** (le trafic ALB→EC2 ne passe pas par le NAT) |
| `apt` / `docker pull` | ❌ cassés |
| Agent SSM | ❌ déconnecté |
| Logs CloudWatch | ❌ interrompus |
| S3 | ✅ fonctionne (endpoint = route) |

> **Formulation correcte :** « le service reste debout, mais l'administration de la zone survivante est dégradée jusqu'à intervention manuelle. »
> **AWS ne déplace pas le NAT automatiquement.** Il est zonal.

**Panne asymétrique :**

| Panne | Mode 2 NAT | Mode 1 NAT |
|---|---|---|
| AZ du NAT | l'autre garde tout | l'autre perd la sortie Internet |
| Autre AZ | tout va bien | **tout va bien** ✅ |

### L'endpoint S3

```hcl
resource "aws_vpc_endpoint" "s3" {
  vpc_endpoint_type = "Gateway"
  route_table_ids   = aws_route_table.private[*].id
}
```

**Le problème :** le trafic S3 passerait par le NAT → facturé au Go.

**La solution :** une route privée vers S3. **Gratuit**, plus rapide, le trafic ne quitte pas AWS.

| Bénéfice | Pourquoi |
|---|---|
| Gratuit | pas de frais NAT |
| Rapide | pas de détour Internet |
| Sûr | reste dans AWS |

> Le `[*]` est le **splat** : « prends tous les éléments de la liste ».
> Seuls **S3 et DynamoDB** ont un endpoint `Gateway` gratuit.
> Le trafic SSM/ECR/CloudWatch passe **toujours** par le NAT (facturé).

### Combien de ressources ?

**20 des 70** : 1 VPC, 1 IGW, 4 subnets, 2 EIP, 2 NAT, 3 route tables, 4 associations, 2 routes, 1 endpoint.

---

## 7. ALB : pourquoi deux subnets publics

### Le malentendu central

> **L'ALB n'est pas une machine. C'est un service.**

| | Bastion | ALB |
|---|---|---|
| Nature | une **machine** EC2 | un **service** AWS |
| Nombre | 1 instance | 1 ALB, **N antennes** |
| Subnets | 1 suffit | **2 minimum** |
| SSH possible ? | ✅ oui | ❌ non |
| Redémarrable ? | ✅ oui | ❌ non |

**Image :** l'ALB est une **station de radio**. Pas un bâtiment, un service. Mais il a besoin d'**antennes** : une carte réseau (ENI) par subnet.

### La règle AWS

> **Un ALB doit être attaché à au moins deux subnets, dans deux AZ différentes.**

C'est une contrainte **dure** :

```
Error: At least two subnets in two different Availability Zones must be specified
```

**« Public » vient de `internal = false`**, pas de l'ALB lui-même :

| `internal` | Type | Subnets |
|---|---|---|
| `false` | internet-facing | 2 subnets **publics** |
| `true` | interne | 2 subnets (privés possibles) |

### Pourquoi 2 AZ ?

> **Fonctionnellement, 1 subnet suffirait. C'est la haute disponibilité qui impose 2.**

Avec 1 subnet :

```
AZ 1 tombe → ALB mort → EC2 AZ 2 vivante mais INACCESSIBLE
```

> **Fausse haute disponibilité :** on a dupliqué les serveurs, mais pas la porte.

**Règle d'or :** la HA doit être **de bout en bout**.

```
Internet → IGW → ALB → EC2 → EFS
```

Si un seul maillon est mono-AZ, toute la chaîne est mono-AZ.

### Où est l'ALB, où sont les cibles ?

| | ALB | Cibles |
|---|---|---|
| Emplacement | **subnets publics** | **subnets privés** |
| Pourquoi | doit recevoir Internet | ne doit **pas** être joignable |

> **L'ALB est le seul composant public. Les cibles restent privées.**
> Sinon, n'importe qui pourrait contourner l'ALB.

**Image :** le guichet est dans la rue, le coffre est dans la salle forte.

### Est-ce le même ALB dans les 2 subnets ?

> **Oui. 1 ALB, 1 ARN, 1 nom DNS, 2 antennes (ENI).**

**Image :** une banque avec 2 agences. Même banque, même compte, deux adresses.

L'utilisateur tape **une** adresse DNS. AWS renvoie les IP des antennes et retire celle qui tombe.

### Le cross-zone load balancing (le point crucial)

> **Chaque antenne possède le bottin complet de toutes les cibles, pas seulement celles de sa zone.**

| Type | Cross-zone par défaut | Désactivable ? |
|---|---|---|
| **ALB** | ✅ **toujours activé** | ❌ **non** |
| NLB | ❌ désactivé | ✅ oui |

**Conséquence :** l'antenne survivante de l'AZ 2 peut servir **les EC2 des deux AZ**.

**Les 3 scénarios de panne :**

| Panne | Ce qui meurt | Le site tient ? |
|---|---|---|
| 1 instance | 1 EC2 | ✅ oui (cross-zone) |
| 1 antenne ALB | 1 antenne | ✅ oui (cross-zone vers les 2 AZ) |
| 1 AZ entière | antenne + EC2 de l'AZ | ✅ oui |
| 2 AZ | tout | ❌ non |

> **2 AZ suffisent pour les 3 premiers cas.** Pas besoin d'une 3ᵉ.

### Et une 3ᵉ AZ « en dehors » ?

**Impossible.** Les antennes sont **physiquement dans les AZ de ses subnets**. Il n'y a pas de zone neutre.

Une 3ᵉ AZ serait une AZ **de plus dans la liste**, pas un refuge extérieur.
Elle couvre la **double panne simultanée**, pour +50 % de coût.

> Le code supporte déjà `az_count = 3` sans modification (validation : 2 ou 3).

---

## 8. Bastion vs ALB : deux métiers différents

### Le bastion, tel qu'il est implémenté

> Une instance dans un subnet **public**, par laquelle on accède aux instances **privées** de l'application.

C'est **exactement** le code :

```hcl
# bastion.tf
subnet_id                   = aws_subnet.public[0].id
associate_public_ip_address = true

# security-groups.tf
resource "aws_security_group_rule" "app_ssh_from_bastion" {
  from_port                = 22
  security_group_id        = aws_security_group.app.id
  source_security_group_id = aws_security_group.bastion[0].id
}
```

### Les deux chemins ne se croisent jamais

| | Chemin **web** | Chemin **admin** |
|---|---|---|
| Source | tous les visiteurs | toi (`admin_cidr`) |
| Port | 80 / 443 | 22 |
| Protocole | HTTP / HTTPS | SSH |
| Passe par l'ALB ? | ✅ oui | ❌ **non** |
| Passe par le bastion ? | ❌ non | ✅ oui |
| Destination | EC2:80 | EC2:22 |

### L'ALB gère-t-il le trafic du bastion ?

> **Non.**

- L'ALB ne parle qu'aux cibles de son **target group** ;
- le bastion n'y est **pas inscrit** ;
- les Security Groups **interdisent** à l'ALB de le joindre.

**Pourquoi ne pas l'inscrire ?** Le target group écoute en **HTTP**. Le bastion parle **SSH**. L'ALB enverrait des requêtes web à une machine sans serveur web → 502, et les health checks échoueraient.

### Pourquoi le bastion n'a pas besoin de 2 AZ

Ce n'est pas le point d'entrée des utilisateurs. S'il tombe, **SSM prend le relais**.

> Redondance du bastion = 2 × 8 $/mois et 2 ports 22 exposés, pour rien.

---

## 9. Coûts et optimisation

### Les coûts mensuels (us-east-1)

| Ressource | Prix unitaire | Mensuel |
|---|---|---|
| NAT Gateway | 0,045 $/h | **≈ 32,85 $** |
| ALB | 0,0225 $/h | ≈ 16,43 $ + LCU |
| t3.micro | 0,0104 $/h | ≈ 7,59 $ |
| EBS gp3 8 Go | 0,08 $/Go | ≈ 0,64 $ |
| Endpoint EIC | 0,01 $/h | ≈ 7,30 $ |

### Les vrais leviers d'économie

| Levier | Économie | Impact HA |
|---|---|---|
| **`single_nat_gateway = true`** | **≈ 33 $/mois** | dégradée |
| **`enable_bastion = false`** | **≈ 8 $/mois** | **aucun** (SSM) |
| `asg_desired_capacity = 1` | ≈ 8 $/mois | dégradée |
| Pas de VPC Flow Logs (déjà le cas) | ≈ 0 $ — mais évite une facture **imprévisible** | aucun |
| Pas de RDS (déjà le cas) | ≈ 30-60 $/mois | — |

### Ce qui n'économise RIEN

| Idée | Réalité |
|---|---|
| Réduire le nombre de subnets | **un subnet est gratuit** |
| Mettre l'ALB dans 1 subnet | **impossible** (AWS exige 2 AZ) |
| Faire porter le SSH par l'ALB | **impossible** (HTTP ≠ SSH) |

### Le bon compromis « 2 AZ, 1 NAT »

```hcl
single_nat_gateway   = true    # -33 $/mois
enable_bastion       = false   # -8 $/mois, SSM le remplace
asg_desired_capacity = 2       # HA conservée
```

| Niveau | État |
|---|---|
| HA de l'ALB | ✅ conservée |
| HA des instances | ✅ conservée |
| HA du NAT | ⚠️ dégradée |
| Accès admin | ✅ SSM |

---

## 10. Questions de jury — réponses prêtes

**« C'est quoi un module Terraform ? »**
> « Un dossier contenant des fichiers `.tf`, qui expose des variables d'entrée et des sorties, et qu'on appelle avec un bloc `module`. Tout projet Terraform est lui-même un module : le module racine. »

**« Différence entre module et fichiers simples ? »**
> « Aucune sur ce qui est créé. Un module n'est pas une autre façon de créer des ressources, c'est une autre façon de les regrouper. La différence est organisationnelle : un module est réutilisable et paramétrable. »

**« Pourquoi pas de modules dans votre projet ? »**
> « Un seul environnement, volume maîtrisé, lisibilité supérieure par couches. Les modules seront introduits dès qu'un second environnement sera nécessaire. »

**« Pourquoi deux AZ ? »**
> « Une AZ est un bâtiment indépendant. Avec une seule, la panne arrête tout. Avec deux, l'ALB bascule. J'ai limité à deux pour maîtriser le coût. »

**« Pourquoi des subnets publics ET privés ? »**
> « Les instances n'ont aucune raison d'être joignables depuis Internet : elles reçoivent le trafic via l'ALB. En privé, elles sont non scannables. Seuls le bastion et l'ALB sont publics. »

**« Différence subnet public / privé ? »**
> « Ce n'est pas un attribut : c'est la table de routage. Route `0.0.0.0/0` vers l'IGW = public. Sans cette route = privé, même dans un VPC avec une IGW. »

**« Pourquoi un NAT ? L'IGW ne suffit pas ? »**
> « L'IGW est bidirectionnel : il exposerait les instances. Le NAT permet une sortie à sens unique — nécessaire pour apt, Docker, SSM et CloudWatch. »

**« Pourquoi un NAT par AZ ? »**
> « Un NAT est zonal. Avec un seul NAT, la panne de son AZ prive l'autre zone de connectivité sortante. Un NAT par AZ évite le trafic inter-AZ et maintient la disponibilité. »

**« Pourquoi un endpoint S3 ? »**
> « Sans lui, le trafic S3 passerait par le NAT et serait facturé au Go. L'endpoint passerelle est gratuit, plus rapide, et le trafic ne quitte pas AWS. »

**« À quoi sert `enable_dns_hostnames` ? »**
> « Il donne un nom DNS aux instances et permet la résolution interne, indispensable pour monter EFS. C'est un réglage discret dont l'oubli ne se voit que des semaines plus tard. »

**« Pourquoi l'ALB a-t-il besoin de deux subnets ? »**
> « C'est une exigence AWS : deux subnets dans deux AZ. Un ALB mono-zone serait un point unique de défaillance. La HA doit être de bout en bout. »

**« Est-ce le même ALB dans les deux subnets ? »**
> « Oui : un ALB, un ARN, un nom DNS, deux interfaces réseau. Comme une banque avec deux agences. »

**« Une antenne survivante peut-elle servir les cibles de l'autre AZ ? »**
> « Oui, grâce au cross-zone load balancing, toujours activé sur ALB et non désactivable, contrairement au NLB. »

**« L'ALB gère-t-il le trafic SSH du bastion ? »**
> « Non. Le bastion n'est pas dans le target group, et les Security Groups interdisent à l'ALB de le joindre. Les deux plans sont séparés. »

**« Comment accédez-vous aux instances sans clé SSH ? »**
> « Par SSM Session Manager, qui inverse le sens de connexion : l'agent appelle AWS en sortie. Aucun port ouvert, aucune clé. Pour un vrai SSH, EC2 Instance Connect Endpoint génère une clé éphémère valable 60 secondes. »

**« Une seule clé pour toutes les instances de l'ASG ? »**
> « Oui. La clé est déclarée dans le Launch Template : toutes les instances issues du même moule reçoivent la même clé publique. On cible ensuite les instances par ID ou par tag, jamais par IP. »

---

## 11. Les 10 erreurs à ne pas dire

| ❌ Ne pas dire | ✅ Dire |
|---|---|
| « L'ALB est une machine » | « L'ALB est un service managé qui projette une ENI par subnet » |
| « L'IGW rend le subnet public » | « C'est la table de routage qui rend le subnet public » |
| « Un module crée plus de ressources » | « Un module range, il ne crée pas différemment » |
| « Les modules créent les environnements » | « Les environnements sont des states séparés » |
| « SSH sans clé existe » | « EC2 Instance Connect génère une clé éphémère de 60 s » |
| « Il faut un `.pem` par instance » | « Une seule paire, déclarée dans le Launch Template » |
| « Le bastion est indispensable » | « SSM et EIC le remplacent ; il reste pour l'architecture demandée » |
| « Un subnet coûte cher » | « Un subnet est gratuit ; le coût vient du NAT » |
| « Le NAT bascule automatiquement » | « Le NAT est zonal ; il faut intervenir manuellement » |
| « Le cross-zone se configure sur ALB » | « Il est toujours actif sur ALB, impossible à désactiver » |

---

## Récapitulatif en 10 phrases

1. **Une clé SSH = une serrure publique sur la machine + une clé privée dans ta poche.**
2. **SSM inverse le sens de connexion** : la machine appelle AWS. Aucun port, aucune clé.
3. **SSH sans clé n'existe pas** ; EC2 Instance Connect génère une clé qui vit 60 secondes.
4. **L'ASG copie un moule** : toutes les instances partagent la même clé publique.
5. **On ne vise jamais une IP, on vise un ID d'instance.**
6. **Terraform lit un dossier, pas des fichiers** ; un dossier = un module.
7. **Un module range mieux, il ne crée pas mieux.**
8. **Un subnet est public par sa table de routage, pas par nature.**
9. **Le NAT est une porte à sens unique**, zonal, cher, et il vit dans le subnet public.
10. **L'ALB n'est pas une machine** : 1 ALB, 2 antennes, cross-zone toujours actif.

---

## Annexe A — `security-groups.tf` : qui parle à qui

### Le concept : un videur en liste blanche

Un Security Group (SG) est un **pare-feu attaché à une ressource**.

> « Je laisse entrer : les livreurs (port 80) et le personnel (port 22).
> Tout ce qui n'est pas sur la liste reste dehors. »

### Les 3 propriétés à connaître

| Propriété | Signification | Conséquence |
|---|---|---|
| **Refus par défaut** | un SG neuf ne laisse rien passer | il faut **ajouter** chaque autorisation |
| **Stateful** (avec mémoire) | la réponse à une connexion autorisée l'est automatiquement | **pas besoin de règle inverse** |
| **Additif** | plusieurs SG sur une instance = union des droits | jamais de soustraction |

> **On ne peut pas écrire « interdire ».** On peut seulement *ne pas autoriser*.

**Preuve du *stateful* dans le code :** le SG EFS n'a **aucune** règle `egress`, et pourtant EFS répond. Parce que c'est l'instance qui **initie** la connexion ; la réponse est autorisée automatiquement.

### SG vs NACL — la question piège

| | **Security Group** | **NACL** |
|---|---|---|
| Niveau | la **ressource** | le **subnet** |
| État | **stateful** | **stateless** |
| Règles | **allow uniquement** | allow **et** deny |
| Ordre | toutes évaluées | évaluées **dans l'ordre** |
| Défaut | tout refusé | tout autorisé |

> Le projet n'utilise que des SG. C'est la pratique standard.

### La grande idée : référencer une **identité**, pas une **adresse**

```hcl
# ❌ fragile : dépend des IP
cidr_blocks = ["10.0.1.0/24", "10.0.2.0/24"]

# ✅ robuste : dépend du rôle
source_security_group_id = aws_security_group.alb.id
```

**Traduction :** *« le SG app accepte le port 80 depuis toute ressource qui porte le SG alb. »*

| Raison | Explication |
|---|---|
| Survit aux changements d'IP | l'ALB change d'IP ? le SG reste le même |
| Compatible auto-scaling | chaque nouvelle instance porte le même SG |
| Moindre privilège | seul l'ALB entre, pas n'importe quelle machine du subnet |
| Auto-documenté | la ligne se lit comme une phrase |

**Analogie :** « je laisse entrer **les employés** » (identité) plutôt que « je laisse entrer **les gens de la rue de gauche** » (adresse).

> C'est pour ça que le fichier ne contient presque **aucun CIDR** : seulement `0.0.0.0/0` (Internet public) et `var.admin_cidr` (ton IP d'admin).

### Anatomie d'une règle

| Champ | Rôle |
|---|---|
| `type` | `ingress` = entrant / `egress` = sortant |
| `from_port` / `to_port` | plage de ports (`80`–`80` = un seul) |
| `protocol` | `tcp`, `udp`, `icmp`, ou `-1` (tous) |
| `cidr_blocks` | des adresses |
| `source_security_group_id` | **ou** une identité |
| `security_group_id` | **le SG auquel la règle s'applique** |
| `description` | documentation, visible dans la console |

> **`ingress` = connexion initiée de l'extérieur vers la ressource.**
> **`egress` = connexion initiée par la ressource vers l'extérieur.**
> Et grâce au *stateful*, **jamais besoin de la règle inverse pour la réponse**.

### Les 5 Security Groups

| SG | Rôle | Règles ingress | Règles egress |
|---|---|---|---|
| **alb** | point d'entrée web depuis Internet | 80 (`0.0.0.0/0`), 443 si certificat | `web_port` → SG `app` |
| **app** | les instances applicatives | `web_port` ← SG `alb` ; 22 ← SG `bastion` ; 22 ← SG `eic` | tout → `0.0.0.0/0` |
| **efs** | le stockage partagé | 2049 ← SG `app` | **aucune** (*stateful*) |
| **bastion** | accès admin | 22 ← `var.admin_cidr` **seulement** | tout → `0.0.0.0/0` |
| **eic** | SSH sans clé | — | 22 → SG `app` |

### La matrice des flux

| Source | Destination | Port | Autorisé ? |
|---|---|---|---|
| Internet | **ALB** | 80 | ✅ |
| Internet | **ALB** | 443 | ✅ si certificat |
| **ALB** | App | 80 | ✅ |
| **Bastion** | App | 22 | ✅ si activé |
| **EIC** | App | 22 | ✅ si activé |
| App | **EFS** | 2049 | ✅ |
| App | Internet | tous | ✅ (sortie) |
| **Internet** | **App** | 22 / 80 | ❌ **non** |
| Internet | **Bastion** | 22 | ✅ **seulement** `admin_cidr` |
| **Internet** | **EFS** | 2049 | ❌ **non** |

> **Les trois lignes en ❌ font toute la sécurité du projet.**

### Les 4 choix d'ingénierie

**1. `name_prefix` + `create_before_destroy`** → voir Annexe B.

**2. Règles séparées plutôt que blocs intégrés**

```hcl
# ✅ style utilisé
resource "aws_security_group" "alb" { ... }
resource "aws_security_group_rule" "alb_http_in" { ... }
```

| Avantage | Pourquoi |
|---|---|
| `count` possible | activer/désactiver **une** règle |
| pas de conflit | les blocs intégrés entrent en conflit avec les règles externes |
| lisibilité | une règle = un bloc nommé = une ligne du plan |
| pas de recréation | modifier une règle ne recrée pas le SG |

**3. Un SG par rôle = un rayon d'explosion limité**

> Si l'ALB est compromis, il ne peut atteindre que le port 80 des instances. Il ne touche ni EFS ni le bastion.

**4. `admin_cidr = ""` : le défaut sûr**

| Configuration | Port 22 du bastion |
|---|---|
| Défaut du projet | **fermé** |
| `"203.0.113.10/32"` | ouvert à **une seule IP** |
| `"0.0.0.0/0"` | ❌ **jamais** |

> **Le projet est sûr sans configuration.** Il faut un geste explicite pour exposer un port d'administration. C'est l'inverse de nombreux tutoriels.

### Le compromis honnête sur l'egress

L'egress des instances est `0.0.0.0/0`, parce qu'elles doivent joindre apt, Docker Hub, SSM, CloudWatch, ECR.

**La phrase :** *« Le filtrage réel est assuré en entrée : aucun trafic non sollicité ne peut atteindre l'instance. Un durcissement de l'egress via des VPC endpoints et des prefix lists serait la prochaine étape en production. »*

### Combien de ressources ?

**11 par défaut** (5 SG + 6 règles). Les autres sont conditionnelles :
- `+1` si `admin_cidr` est renseigné ;
- `+1` si un certificat existe ;
- `+3` si `enable_eic_endpoint = true`.

---

## Annexe B — `lifecycle` et `count` : remplacer vs exister

### 1. `lifecycle` : les consignes au déménageur

`lifecycle` est un **bloc spécial** que Terraform comprend nativement. Il ne décrit pas la ressource : il décrit **comment Terraform doit la gérer**.

> Ce n'est pas la notice de fabrication de l'objet, c'est la **consigne donnée au déménageur**.

| Option | Effet |
|---|---|
| `create_before_destroy` | créer le nouveau **avant** de détruire l'ancien |
| `prevent_destroy` | **interdire** la destruction |
| `ignore_changes` | ignorer certaines modifications |
| `replace_triggered_by` | remplacer si autre chose change |
| `precondition` / `postcondition` | vérifications avant/après |

### 2. Le comportement par défaut de Terraform

Quand une ressource doit être **remplacée**, Terraform fait par défaut :

> **1. Détruire l'ancienne. → 2. Créer la nouvelle.**

**Problème avec un Security Group :** il ne peut pas être supprimé tant qu'il est **attaché** à une carte réseau.

```
Error: deleting EC2 Security Group (sg-0abc123):
DependencyViolation: resource sg-0abc123 has a dependent object
```

> Terraform est bloqué : il ne peut ni détruire l'ancien, ni créer le nouveau.

### 3. La solution : inverser l'ordre

```hcl
lifecycle {
  create_before_destroy = true
}
```

> **1. Créer la nouvelle. → 2. Basculer les références. → 3. Détruire l'ancienne.**

**Analogie du pont :** on ne démolit pas le vieux pont avant d'avoir construit le nouveau. On construit **à côté**, on dévie la circulation, **puis** on démolit. À aucun moment il n'y a zéro pont.

| | Chronologie |
|---|---|
| **Sans** | `t0` ancien actif → `t1` destruction ❌ `DependencyViolation` → ⛔ apply bloqué |
| **Avec** | `t0` ancien actif → `t1` nouveau créé (les 2 existent) → `t2` bascule → `t3` ancien détruit ✅ |

### 4. Pourquoi cela impose `name_prefix`

Les noms de SG sont **uniques dans un VPC**. Pour que les deux existent en même temps, il faut **deux noms différents**.

| Écriture | Comportement |
|---|---|
| `name = "mon-sg"` | nom **fixe** → conflit |
| `name_prefix = "mon-sg-"` | nom fixe + **suffixe aléatoire** → unique |

> **`name_prefix` et `create_before_destroy` vont toujours ensemble.** L'un sans l'autre ne fonctionne pas.

### 5. `count` conditionnel : l'interrupteur d'existence

```hcl
count = var.enable_eic_endpoint ? 1 : 0
```

| `enable_eic_endpoint` | `count` | Résultat |
|---|---|---|
| `true` | `1` | la ressource existe → `aws_security_group.eic[0]` |
| `false` | `0` | la ressource **n'existe pas** → liste vide `[]` |

> **Analogie :** une photocopieuse réglée sur « 0 ou 1 copie ». À 0, elle ne sort rien.

**Le ternaire se lit :** `condition ? valeur_si_vrai : valeur_si_faux`.

### 6. Le piège quand `count = 0`

```hcl
aws_security_group.eic[0].id
# Error: Invalid index — la liste est vide
```

> **Règle d'or : tout ce qui appartient à un ensemble conditionnel doit partager la même condition.**

C'est pourquoi le SG `eic`, ses 2 règles et l'endpoint portent tous :

```hcl
count = var.enable_eic_endpoint ? 1 : 0
```

Ils apparaissent et disparaissent **ensemble**.

### 7. Les deux mécanismes sont indépendants

| | `lifecycle` | `count` |
|---|---|---|
| Question | **« Comment remplacer ? »** | **« Est-ce que ça existe ? »** |
| Porte sur | le **cycle de vie** | le **nombre d'exemplaires** |
| Valeurs | `true` / `false` | un **nombre** |
| Effet | change l'**ordre** | change l'**existence** |

> **`lifecycle` ne dit pas *si* la ressource existe. `count` ne dit pas *comment* elle est remplacée.**

### 8. La phrase pour le jury

> « `create_before_destroy` inverse l'ordre par défaut de Terraform : la nouvelle ressource est créée avant la destruction de l'ancienne. C'est indispensable pour les Security Groups, qui ne peuvent pas être supprimés tant qu'ils sont attachés à une interface réseau — sans cela, l'apply échouerait avec une `DependencyViolation`. Ce mécanisme impose `name_prefix` plutôt que `name`, afin que la nouvelle ressource, portée par un suffixe aléatoire, puisse coexister avec l'ancienne. Le `count` conditionnel répond à un autre besoin : rendre l'endpoint EC2 Instance Connect optionnel. Toutes les ressources liées partagent la même condition, afin d'apparaître et de disparaître ensemble. »

---

## Annexe C — `compute.tf` : IAM, moule et ASG

### Le rôle du fichier

**10 ressources.** C'est le **carrefour** : il dépend du réseau, des Security Groups, d'EFS, de S3, de CloudFront, de l'ALB et d'ECR.

**Analogie globale :** c'est le **service des ressources humaines** du projet.
Il embauche (IAM), il définit le **profil de poste** (Launch Template), il gère l'**équipe** (ASG) et il décide **quand recruter** (scaling).

---

### 1. IAM : le badge des instances

#### Le vocabulaire à ne pas confondre

| Terme | Ce que c'est | Image |
|---|---|---|
| **Utilisateur** (`user`) | une **personne** ou un programme | un employé |
| **Rôle** (`role`) | une **identité temporaire**, endossable | un badge de mission |
| **Politique** (`policy`) | une **liste de droits** | la liste des portes autorisées |
| **Instance Profile** | l'**enveloppe** qui transporte le rôle | la pochette du badge |

> **Une instance EC2 ne peut pas porter un rôle directement.** Elle porte un **instance profile**, qui contient le rôle.

**Analogie :** le badge ne se colle pas sur la peau. Il se met dans une **pochette** accrochée à la veste. La pochette, c'est l'instance profile.

#### La politique de confiance

```hcl
data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}
```

**Traduction :** *« Qui peut porter ce badge ? Le service EC2. »*

C'est la **politique de confiance** : elle répond à **« qui peut endosser ? »**, pas à « quelles portes ouvre-t-il ? ».

> **`data` = lecture, pas création.** Ce bloc calcule un JSON, il ne crée aucune ressource.

#### Les politiques managées

| Politique attachée | Ce qu'elle permet | Pourquoi |
|---|---|---|
| `AmazonSSMManagedInstanceCore` | SSM Session Manager | **c'est ce qui rend l'accès sans clé possible** |
| `CloudWatchAgentServerPolicy` | métriques et logs | supervision |
| `AmazonEC2ContainerRegistryReadOnly` | **lire** ECR | télécharger l'image Docker |

> « Managée » = AWS la maintient. Tu ne l'écris pas, tu l'**emprunte**.

#### La politique inline : les 4 droits précis

| Bloc | Actions | Ressource | Piège |
|---|---|---|---|
| `S3ListBucket` | `s3:ListBucket` | le **bucket** | pas de `/*` ici |
| `S3Objects` | `GetObject`, `PutObject`, `DeleteObject` | `arn/*` (les **objets**) | le `/*` est obligatoire |
| `EFSClient` | `Describe*`, `ClientMount`, `ClientWrite` | `*` | imposé par AWS |
| `SSMParameters` | `GetParameter(s)` | `.../parameter/{projet}/{env}/*` | **moindre privilège exemplaire** |

> **Le piège S3 :** `ListBucket` s'applique **au bucket**, `GetObject` **aux objets** (`arn/*`). Les mélanger est l'erreur classique.

> **Nuance EFS :** `ClientMount` / `ClientWrite` ne sont **appliqués** que si le montage utilise l'autorisation IAM. Sinon, c'est le Security Group qui protège.

#### Comment l'instance obtient ses credentials

Via l'**IMDS** (*Instance Metadata Service*), à l'adresse `169.254.169.254`.

L'instance demande ses credentials et reçoit des clés **temporaires**, renouvelées automatiquement.

> **Aucune clé n'est stockée sur le disque.** On ne met **jamais** d'`access_key` dans le code.

---

### 2. L'AMI Ubuntu : une recherche, pas une création

```hcl
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]
}
```

**Analogie :** tu ne fabriques pas le disque de démarrage. Tu **feuillettes le catalogue** AWS.

| Critère | Valeur | Pourquoi |
|---|---|---|
| `owners` | `099720109477` | **identifiant officiel de Canonical** |
| `name` | `...ubuntu-noble-24.04-amd64-server-*` | Ubuntu 24.04 LTS 64 bits |
| `architecture` | `x86_64` | Intel/AMD |
| `virtualization-type` | `hvm` | virtualisation moderne |
| `most_recent` | `true` | la plus récente |

> **Sécurité :** n'importe qui peut publier une AMI nommée « ubuntu ». Vérifier l'`owner` empêche de démarrer une image piégée. **Très bon point de jury.**

> **Risque assumé de `most_recent` :** l'OS peut changer sans décision explicite. En production, on **épingle** un ID précis. Ici, `instance_refresh` permet de déployer proprement.

---

### 3. Le Launch Template : le moule

| Champ | Valeur | Rôle |
|---|---|---|
| `image_id` | l'AMI trouvée | le système d'exploitation |
| `instance_type` | `t3.micro` | la taille |
| `key_name` | `null` par défaut | **pas de SSH → SSM uniquement** |
| `iam_instance_profile` | le profil | le badge |
| `vpc_security_group_ids` | `[SG app]` | le pare-feu |

> `key_name = var.key_name != "" ? var.key_name : null` → si aucune clé n'est fournie, **aucune clé n'est installée**. Une seule clé, si fournie, ouvre **toutes** les instances.

#### Le script de démarrage : trois mécanismes empilés

```hcl
user_data = base64encode(templatefile("${path.module}/user_data/app-bootstrap.sh.tpl", { ... }))
```

| Mécanisme | Rôle |
|---|---|
| `templatefile(...)` | lit le `.tpl` et **remplace les `${...}`** |
| `base64encode(...)` | **encode** : EC2 attend du base64 |
| `path.module` | le dossier courant (jamais de chemin absolu) |

**Analogie :** `templatefile` est un **formulaire pré-rempli** ; `base64encode` le met dans une **enveloppe** que la machine sait ouvrir.

`try(aws_cloudfront_distribution.this[0].domain_name, "")` : CloudFront est conditionnel ; `try` évite le crash si la distribution n'existe pas.

#### IMDSv2 : la sécurité des métadonnées

| Paramètre | Effet |
|---|---|
| `http_tokens = "required"` | **impose IMDSv2** (avec jeton) |
| `http_put_response_hop_limit = 1` | interdit plus d'un saut réseau |

**Le problème résolu — le SSRF :** une faille web peut amener le serveur à requêter `169.254.169.254` et voler les credentials.

| Version | Protection |
|---|---|
| IMDSv1 | ❌ un simple GET suffit |
| **IMDSv2** | ✅ exige un **jeton** obtenu par `PUT` |

> **`hop_limit = 1`** empêche aussi un **conteneur Docker** d'atteindre les métadonnées de l'hôte.

#### Le disque

| Paramètre | Valeur | Pourquoi |
|---|---|---|
| `device_name` | `/dev/xvda` | disque racine Linux |
| `volume_size` | 20 Go | Docker + images |
| `volume_type` | `gp3` | moins cher et plus rapide que `gp2` |
| `encrypted` | `true` | chiffrement au repos |
| `delete_on_termination` | `true` | **pas de disque fantôme facturé** |

#### `tag_specifications` : taguer les objets **créés**

Le moule crée **deux** objets : l'instance **et** son volume.

```hcl
tag_specifications { resource_type = "instance" ... }
tag_specifications { resource_type = "volume"   ... }
```

> Sans le second, les volumes n'auraient aucun tag → impossibles à identifier dans la facture.

---

### 4. L'ASG : le chef d'équipe

#### Où placer les machines

```hcl
vpc_zone_identifier = aws_subnet.private[*].id
```

`[*]` = « tous les éléments » → **une instance par AZ** → haute disponibilité.

#### Le lien avec l'ALB

```hcl
target_group_arns = [aws_lb_target_group.app.arn]
```

> **C'est LA ligne qui relie `compute.tf` à `alb.tf`.** Chaque instance s'inscrit **automatiquement** dans le target group, et s'en retire à sa destruction.

#### Le health check : le point crucial

| Type | Question posée | Détecte |
|---|---|---|
| `EC2` | « la machine est-elle allumée ? » | une panne matérielle |
| **`ELB`** | « l'application répond-elle en HTTP ? » | **aussi** un crash applicatif |

> **Une instance peut être « running » et ne rien servir** : nginx planté, Docker en échec, EFS non monté. Avec `EC2`, l'ASG la laisse tourner. Avec `ELB`, il la **remplace**.

**`health_check_grace_period = 600`** → 10 minutes, parce que le bootstrap est long (`apt`, nginx, Docker, EFS, agents). Trop court = l'ASG tue des instances en cours de démarrage, en boucle.

#### Les trois tailles

| Paramètre | Valeur | Image |
|---|---|---|
| `min_size` | 2 | le plancher |
| `desired_capacity` | 2 | la cible |
| `max_size` | 4 | le plafond |

> **`min_size = 2`** garantit **une instance par AZ**. Avec 1, une panne d'AZ laisserait zéro machine.

#### `force_delete = true`

| Contexte | Valeur |
|---|---|
| Lab / `terraform destroy` | ✅ `true` |
| Production | ❌ `false` (protection) |

> Choix de confort assumé pour le projet.

#### La version du moule

| Version | Signification |
|---|---|
| `$Latest` | la **dernière** version créée |
| `$Default` | la version marquée par défaut |
| `1`, `2`… | une version **figée** |

> `$Latest` : toute modification du moule s'applique aux **prochaines** instances. Les existantes ne changent pas — c'est `instance_refresh` qui s'en charge.

#### Le remplacement sans coupure

```hcl
instance_refresh {
  strategy = "Rolling"
  preferences {
    min_healthy_percentage = 50
    instance_warmup        = 120
  }
}
```

```
Étape 1 : 2 anciennes
Étape 2 : 1 ancienne + 1 nouvelle   ← 50 % de sain garanti
Étape 3 : 1 ancienne + 2 nouvelles
Étape 4 : 2 nouvelles
```

> **C'est le déploiement zero-downtime.** Très bon point de soutenance : tu ne dis pas seulement « ça scale », tu dis « ça se met à jour sans coupure ».

#### Le bloc `dynamic`

L'ASG n'accepte pas `tags = {...}`. Il exige **un bloc `tag` par étiquette**.

`dynamic` est une **boucle qui génère des blocs** :

| Élément | Rôle |
|---|---|
| `dynamic "tag"` | « génère des blocs `tag` » |
| `for_each = <map>` | itère sur chaque paire clé/valeur |
| `tag.key` / `tag.value` | la paire courante |
| `content { ... }` | le contenu de chaque bloc |

**Analogie :** une **photocopieuse à blocs**.

> `propagate_at_launch = true` : les tags sont **transmis aux instances**.

#### `depends_on` : les deux prérequis

| Dépendance | Pourquoi |
|---|---|
| `aws_lb_listener.http` | l'écouteur doit exister avant l'inscription |
| `aws_efs_mount_target.this` | **le script monte EFS** : les mount targets doivent exister |

> **Pourquoi `depends_on` est nécessaire ici ?** La dépendance est **implicite** : elle passe par le script `user_data`, que Terraform ne peut pas analyser.

---

### 5. Les politiques de scaling : le régulateur de vitesse

**Analogie :** tu ne dis pas « accélère de 3 km/h ». Tu dis « maintiens 110 km/h ».
Ici : *« maintiens le CPU moyen à 60 % »*. AWS crée les alarmes et ajuste **tout seul**.

| Politique | Métrique | Cible | Détecte |
|---|---|---|---|
| CPU | `ASGAverageCPUUtilization` | 60 % | une charge **calculatoire** |
| Requêtes | `ALBRequestCountPerTarget` | 1000/min | une charge **de trafic** |

> **Pourquoi deux ?** Une API qui renvoie du statique peut saturer en requêtes **sans** monter le CPU. Les deux métriques sont complémentaires ; AWS applique la plus contraignante.

**L'asymétrie :**

| Sens | Vitesse | Pourquoi |
|---|---|---|
| Scale-out | rapide | protéger l'utilisateur |
| Scale-in | **lent** | éviter le *flapping* |

> **Le flapping** : retirer une instance dès que le CPU baisse de 1 %, puis la rajouter 30 s plus tard. Coûteux et instable.

> `resource_label` est obligatoire sur `ALBRequestCountPerTarget` : la métrique doit savoir **quel** ALB et **quel** target group observer.

---

### 6. Combien de ressources ?

**10 par défaut** : 1 rôle, 3 attachements, 1 politique inline, 1 instance profile, 1 Launch Template, 1 ASG, 2 politiques de scaling.

> Les `data` (rôle de confiance, politique, AMI) ne créent **rien**.

---

### 7. Phrases pour le jury

> « Le rôle IAM est l'identité et ses permissions ; l'instance profile est le conteneur qui permet à une instance EC2 de recevoir ce rôle. Les credentials sont temporaires, obtenus via l'IMDS — aucun secret n'est stocké sur le disque. »

> « L'AMI est résolue par une `data` source filtrée sur l'identifiant officiel de Canonical, ce qui évite toute image usurpée. »

> « Le Launch Template est le modèle de fabrication : AMI, type, profil IAM, Security Group, script de démarrage et options de métadonnées. Toutes les instances de l'ASG en sont issues. »

> « Le health check ELB interroge l'application en HTTP : il détecte un nginx planté ou un conteneur en échec, pas seulement une machine éteinte. La période de grâce de 600 secondes couvre la durée du bootstrap. »

> « La mise à jour se fait par `instance_refresh` en stratégie Rolling, avec 50 % de machines saines garanties et un warmup de 120 secondes : aucun downtime. »

> « IMDSv2 est imposé et le hop limit réduit à 1, ce qui bloque les attaques SSRF et l'accès aux métadonnées depuis les conteneurs. »

> « Le scaling est en Target Tracking : deux métriques complémentaires, le CPU pour la charge calculatoire et le nombre de requêtes par cible pour la charge de trafic. »

---

## Annexe D — `alb.tf` : le portier de l'immeuble

### Le rôle du fichier

**3 ressources par défaut, 4 si un certificat est fourni :**

| Ressource | Rôle | Nombre |
|---|---|---|
| `aws_lb.this` | l'ALB lui-même | 1 |
| `aws_lb_target_group.app` | la liste des serveurs « de garde » | 1 |
| `aws_lb_listener.http` | l'accueil sur le port 80 | 1 |
| `aws_lb_listener.https` | l'accueil sur le port 443 | 0 ou 1 |

**Analogie globale : l'entrée d'un immeuble de bureaux.**

| Élément | Équivalent AWS | Image |
|---|---|---|
| la porte d'entrée | l'ALB | le bâtiment |
| l'agent d'accueil | le **listener** | « vous entrez par ici, au 80 » |
| la consigne donnée à l'agent | la **default_action** | « tous les visiteurs vont au 3e étage » |
| le tableau des employés présents | le **target group** | qui est là, qui peut prendre un client |
| la ronde du responsable | le **health check** | il appelle chaque employé pour vérifier qu'il répond |
| le client qui finit son dossier | `deregistration_delay` | on ne l'interrompt pas au milieu |

> **Le fichier ne contient aucun serveur.** Il contient la **porte**, le **plan de circulation** et **la liste des serveurs** — les serveurs, eux, sont dans `compute.tf`.

---

### 1. L'ALB : `aws_lb.this`

```hcl
resource "aws_lb" "this" {
  name               = "${local.name_prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id
```

| Champ | Valeur | Pourquoi |
|---|---|---|
| `internal = false` | **public** | il doit être joignable depuis Internet |
| `load_balancer_type` | `application` | couche 7 : il lit l'URL, les en-têtes, le Host |
| `security_groups` | **un seul** : celui de l'ALB | on ne met **jamais** le SG des instances ici |
| `subnets` | `aws_subnet.public[*].id` | les **2** subnets publics, un par AZ |

> **`[*]`** = « tous les éléments de la liste ». Le code ne dit pas « deux » : il dit « tous les subnets publics ». Si demain `az_count = 3`, l'ALB en utilise 3 **sans modifier une ligne**.

> **Rappel (section 7) :** l'ALB n'est pas une machine, c'est un **service**. Il crée une **carte réseau (ENI) dans chaque subnet** fourni. C'est pour cela qu'on lui donne des subnets, pas une adresse IP.

#### Les trois options de sécurité et de comportement

```hcl
  enable_deletion_protection = var.enable_deletion_protection
  drop_invalid_header_fields = true
  idle_timeout               = 60
```

| Option | Valeur | Ce qu'elle fait |
|---|---|---|
| `enable_deletion_protection` | variable (souvent `false`) | empêche `terraform destroy` de supprimer l'ALB |
| `drop_invalid_header_fields` | `true` | **rejette** les en-têtes HTTP malformés |
| `idle_timeout` | 60 s | coupe une connexion inactive au bout de 60 s |

> **`drop_invalid_header_fields = true` :** c'est une protection contre le **request smuggling**. Un attaquant envoie des en-têtes ambigus pour que le proxy et le serveur ne les interprètent pas de la même façon. L'ALB les jette avant qu'ils arrivent. **Très bon point de jury sécurité**, et une seule ligne.

> **`idle_timeout` va de 1 à 4000 s.** 60 s est le défaut AWS. On l'augmente si l'application a des requêtes longues (upload lent, WebSocket, rapport qui calcule 3 minutes). Ici, l'app est une page web : 60 s suffit.

> ⚠️ **Nuance honnête :** `idle_timeout` ne doit pas être **plus court** que le `timeout` de votre application. Sinon l'ALB coupe une connexion que le serveur croyait encore vivante → erreur **504** aléatoire.

---

### 2. Le target group : la liste des serveurs de garde

```hcl
resource "aws_lb_target_group" "app" {
  name        = "${local.name_prefix}-tg"
  port        = var.web_port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.this.id
  target_type = "instance"
```

#### Pourquoi `target_type = "instance"` et pas autre chose ?

| `target_type` | La cible est… | Quand l'utiliser |
|---|---|---|
| **`instance`** | une **instance EC2** (par son ID) | ✅ **notre cas** : l'ASG inscrit ses instances |
| `ip` | une **adresse IP** | conteneurs, ECS, IP hors VPC |
| `lambda` | une **fonction Lambda** | sans serveur |
| `alb` | un **autre ALB** | architectures complexes |

> **Point clé :** avec `instance`, l'ALB vise **le port de l'instance** (`web_port` = 80, où nginx écoute). Le conteneur, lui, est sur 8080 en loopback — nginx fait le relais. L'ALB **ne connaît pas** le conteneur.

> **Pourquoi `vpc_id` ?** Un target group appartient à **un** VPC. C'est ce qui empêche d'inscrire une machine d'un autre réseau.

#### `deregistration_delay = 30` : le client finit son dossier

Quand une instance quitte le groupe (scale-in, remplacement, `terraform destroy`), l'ALB ne la retire pas instantanément.

```
1. L'ALB arrête d'envoyer de NOUVELLES requêtes à l'instance
2. Il attend 30 secondes
3. Seulement ensuite, l'instance peut être détruite
```

**Analogie :** un employé qui part ne raccroche pas au nez du client en cours. Il finit son dossier, puis s'en va.

#### Ce que ce n'est **pas** (confusion fréquente)

> ❌ « la durée que l'ALB met à récupérer les requêtes pour les redistribuer »

| Question | Réponse |
|---|---|
| L'ALB « récupère »-t-il les requêtes ? | **Non.** Il **cesse immédiatement** d'en envoyer de nouvelles. |
| La redistribution attend-elle 30 s ? | **Non.** Les nouvelles requêtes partent **tout de suite** vers les autres cibles saines. |
| Que fait l'ALB pendant 30 s ? | Il laisse **les connexions déjà ouvertes** se terminer. |
| Que fait-il après 30 s ? | Il **coupe de force** ce qui reste. |

```
t = 0 s   l'instance est retirée  →  plus AUCUNE nouvelle requête pour elle
                                    les autres instances prennent TOUT le trafic
t = 0→30  les connexions en cours continuent     ← c'est le "draining"
t = 30 s  les connexions restantes sont fermées
```

**Le mot exact en anglais est `draining`** (vidange) : on vide le seau avant de le retirer. Le nom AWS vient de l'appel API `DeregisterTargets`.

> **Deux nuances techniques :**
> - Pendant le draining, l'ALB envoie `Connection: close` au client en HTTP/1.1, pour qu'il ne réutilise pas la connexion.
> - **Le délai ne s'applique pas** quand une cible devient **malsaine** : dans ce cas le trafic est coupé **immédiatement**, sans draining. Le draining concerne les **retraits volontaires** (scale-in, remplacement, destruction).

> ⚠️ **La règle de dimensionnement :** `deregistration_delay` doit être **supérieur à la durée de la plus longue requête** de l'application. Sinon une réponse en cours est coupée → **502** côté client.

#### Qui déclenche le draining ? (la question à ne pas confondre)

> **Ni « l'ALB ne reçoit plus de requêtes », ni « l'EC2 est en panne ».**
> Le déclencheur est un **acte explicite** : *quelqu'un retire la cible du target group* (`DeregisterTargets`).

| Situation | Déclencheur | Draining ? |
|---|---|---|
| **Scale-in** (l'ASG réduit) | l'ASG termine une instance | ✅ **oui** |
| **`instance_refresh`** (nouveau Launch Template) | l'ASG remplace une instance | ✅ **oui** |
| **`terraform destroy`** / `apply` | Terraform supprime la ressource | ✅ **oui** |
| **Retrait manuel** (console / CLI) | `DeregisterTargets` | ✅ **oui** |
| **Instance en panne** (app morte, 5xx, timeout) | le **health check** échoue | ❌ **non — coupure immédiate** |

> **Deux mécanismes, deux métiers :**

| | Health check | `deregistration_delay` |
|---|---|---|
| **Question posée** | « est-elle encore vivante ? » | « a-t-elle fini son travail ? » |
| **Décision** | automatique | volontaire |
| **Effet** | coupe **tout de suite** | laisse finir, puis coupe |
| **Protège** | l'utilisateur (d'un serveur cassé) | l'utilisateur (d'une réponse tronquée) |

#### La séquence exacte d'un scale-in (qui fait quoi)

```text
1. L'ASG décide de retirer une instance
2. L'ASG appelle ELB : DeregisterTargets
3. La cible passe à l'état "draining"
       → l'ALB cesse IMMÉDIATEMENT de lui envoyer du neuf
       → les connexions ouvertes continuent
4. Après deregistration_delay (30 s), l'état passe à "unused"
5. SEULEMENT LÀ, l'ASG termine l'instance
```

> **Conséquence pratique :** `deregistration_delay` **allonge directement la durée d'un scale-in** et d'un `instance_refresh`. 30 s × le nombre d'instances remplacées = du temps en plus sur le déploiement.
>
> **C'est le prix de la propreté** : on préfère un déploiement 30 s plus long qu'un utilisateur qui voit sa requête coupée.

| Valeur | Effet |
|---|---|
| **30 s** (notre choix) | déploiements rapides, adapté à des requêtes courtes |
| 300 s (défaut AWS) | très prudent, mais chaque retrait coûte 5 minutes |
| 0 s | **dangereux** : coupure des requêtes en cours |

> **Le compromis à assumer :** 30 s suppose que **aucune requête ne dure plus de 30 s**. Si l'application avait un export PDF de 2 minutes, il faudrait monter cette valeur — sinon l'utilisateur verrait une **coupure en pleine réponse (502)**. C'est exactement le genre de détail qu'un jury aime entendre.

---

### 3. Le health check : la ronde du responsable

```hcl
  health_check {
    enabled             = true
    path                = var.health_check_path
    port                = "traffic-port"
    protocol            = "HTTP"
    matcher             = "200-399"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
```

| Paramètre | Valeur | Signification |
|---|---|---|
| `path` | `/` (variable) | **l'URL interrogée** |
| `port` | `traffic-port` | le **même port** que celui du trafic (80) |
| `matcher` | `200-399` | quels codes HTTP comptent comme « en vie » |
| `interval` | 30 s | une question toutes les 30 s |
| `timeout` | 5 s | au-delà, pas de réponse = échec |
| `healthy_threshold` | 2 | **2 succès d'affilée** → « sain » |
| `unhealthy_threshold` | 3 | **3 échecs d'affilée** → « retiré » |

#### La chronologie exacte (à savoir refaire)

```
t = 0     l'application tombe (elle est encore jugée saine)
          ⚠️ angle mort : jusqu'à 30 s avant la prochaine vérification
t = 30    vérification n°1 → échec   (timeout 5 s)
t = 60    vérification n°2 → échec
t = 90    vérification n°3 → échec   ← 3 échecs d'affilée
t = 95    la cible est retirée du service
```

| Mesure | Formule | Valeur |
|---|---|---|
| **Déclarer saine** (au mieux) | `(healthy_threshold − 1) × interval` = 1 × 30 | **30 s** |
| **Déclarer saine** (au pire) | angle mort + 30 s | **≈ 60 s** |
| **Retirer du service** (au pire) | angle mort + `(unhealthy_threshold − 1) × interval` + timeout | 30 + 60 + 5 = **≈ 95 s** |

> **Le vrai chiffre à retenir :** une instance morte continue de recevoir du trafic pendant **environ 90 à 95 secondes**. Pendant ce temps, l'utilisateur voit des **502/504**.

> **D'où vient l'« angle mort » ?** L'application peut tomber **juste après** une vérification réussie. Il faut alors attendre le prochain cycle (jusqu'à 30 s) avant que l'échec soit détecté.

> **Diminuer `interval` accélère la détection, mais augmente le trafic de vérification** (une requête par cible toutes les 30 s, par défaut). C'est un compromis classique.

#### `matcher` : ce qui compte comme sain

| Code | Sens | Dans `200-399` ? |
|---|---|---|
| `200` | OK | ✅ |
| `301` / `302` | redirection | ✅ **oui — c'est la vraie raison de la plage** |
| `404` | introuvable | ❌ **non — 404 > 399 → échec** |
| `500` / `502` / `503` | erreur serveur | ❌ échec |

> **Correction d'une erreur précédente de ce document :** j'avais écrit que `404` était « dans la plage ». **C'est faux.** `404` est **hors** de `200-399`, donc il compte comme un **échec**.

> **Pourquoi `200-399` et pas `200` tout court ?** Parce que nginx redirige souvent (`301` vers `/index.html`, ou `http` → `https`). Un `matcher = "200"` strict déclarerait ces instances **malsaines**.

> ⚠️ **Le risque réel (différent de celui que j'avais décrit) :** avec `matcher = "200-399"` et `path = "/"`, une application **API** qui répond `404` sur `/` serait jugée **malsaine en boucle** → l'ASG la remplacerait indéfiniment. C'est pour cela que `health_check_path` est une **variable** : on la passe à `/health` pour une API.

#### `/` ou `/health` ? Le choix compte

Le script de bootstrap crée **les deux** (voir `user_data/app-bootstrap.sh.tpl`) :

```nginx
location = /health {
    return 200 "healthy\n";       # ← nginx répond seul, sans le conteneur
}

location / {
    proxy_pass http://127.0.0.1:8080;   # ← traverse nginx PUIS le conteneur
}
```

| `health_check_path` | Ce qui est testé | Détecte un conteneur mort ? |
|---|---|---|
| **`/`** (notre défaut) | nginx **et** le conteneur | ✅ **oui** (502 → échec) |
| `/health` | **nginx uniquement** | ❌ **non** (répond 200 quand même) |

> **Le contre-intuitif :** `/health` est **moins** exigeant que `/`. Il prouve seulement que nginx est vivant. **Pour une application conteneurisée, `/` est le bon choix** : c'est le seul qui détecte un conteneur planté.
>
> `/health` sert quand l'application **n'a pas de route `/`** (API pure) — sinon elle renverrait 404 et serait déclarée malsaine.

#### Les deux règles techniques à retenir

> **`timeout` doit être inférieur à `interval`.** Sinon plusieurs vérifications se chevauchent et les compteurs deviennent incohérents. Ici : **5 < 30** ✅.

> **`enabled = true`** est redondant (c'est le défaut) mais **explicite** : on lit le fichier et on sait que le health check est actif. Certains le désactivent volontairement pour un target group de test.

---

### 4. Le listener HTTP : `aws_lb_listener.http`

Un **listener** = « j'écoute sur ce port, et voici quoi faire des requêtes ».

**Analogie :** l'agent d'accueil. Il est posté à une porte précise (le port 80) et applique **une consigne par défaut**.

#### ❌ Les trois erreurs de lecture à ne pas faire

| Croyance fausse | Réalité |
|---|---|
| « les listeners pointent l'un vers l'autre » | **Jamais.** Les deux pointent vers **le même target group**. |
| « le port est dynamique » | **Non.** `port = 80` et `port = 443` sont **écrits en dur**. `dynamic` ne concerne pas le port. |
| « sans certificat, le 443 renvoie vers le 80 » | **Non.** Sans certificat, le listener 443 **n'existe pas** (`count = 0`). |

> **`forward` ≠ `redirect`** — la distinction la plus importante du fichier :
>
> | | Qui fait le travail ? | Réponse au client |
> |---|---|---|
> | **`forward`** | **l'ALB** transporte la requête vers l'instance | rien, le client attend sa page |
> | **`redirect`** | **le navigateur** refait la requête lui-même | un code **301** + la nouvelle adresse |
>
> **Image :** `forward` = « je vous accompagne à l'étage ». `redirect` = « ce n'est pas ici, allez à la porte d'à côté ». Dans le second cas, **c'est le client qui marche**, pas l'ALB.

#### Les deux cas, dessinés

**Sans certificat** — un seul listener :

```text
navigateur ──80──▶ [listener :80] ──forward──▶ [target group] ──▶ EC2
                    (aucun listener :443 n'existe)
```

**Avec certificat** — deux listeners, et **deux allers-retours** :

```text
1) navigateur ──80──▶ [listener :80] ──redirect 301──▶ navigateur
                                                          │
2)                          navigateur ──443──▶ [listener :443] ──forward──▶ [target group] ──▶ EC2
```

> **Le second aller-retour est fait par le navigateur**, pas par l'ALB. L'ALB ne « transfère » jamais du 80 vers le 443 : il **demande au client de recommencer** en HTTPS.

#### Peut-on ne garder que le listener 443 ? (oui — voici le prix)

**Techniquement, oui, sans aucune difficulté.** Un ALB peut n'avoir **qu'un seul listener**, sur 443. Il suffit de ne pas créer `aws_lb_listener.http`.

| Question | Réponse |
|---|---|
| Est-ce que ça marche ? | ✅ **oui**, parfaitement |
| Est-ce que c'est obligatoire d'avoir le redirect ? | ❌ **non** |
| Est-ce que c'est recommandé pour un site public ? | ⚠️ **non**, pour la raison ci-dessous |

**Ce que voit l'utilisateur qui tape `http://` :**

| Configuration | Résultat |
|---|---|
| avec listener 80 en `redirect` | `301` → le navigateur bascule en HTTPS → **page affichée** ✅ |
| **sans** listener 80 | **rien n'écoute sur le port 80** → `ERR_EMPTY_RESPONSE` / `ERR_CONNECTION_REFUSED` ❌ |

> **Le point clé :** sans listener 80, il n'y a **aucune redirection possible**, donc **aucun rattrapage**. L'utilisateur tombe sur une page d'erreur, pas sur le site.

**Les trois cas où le 443 seul est un bon choix :**

| Cas | Pourquoi |
|---|---|
| **API interne** | les clients sont des programmes, configurés en `https://` — personne ne tape l'URL |
| **Domaine en HSTS preload** | le navigateur **sait déjà** passer en HTTPS avant toute connexion |
| **Service derrière un CDN** | CloudFront termine le TLS et force HTTPS en périphérie ; l'origine peut rester en HTTP |

> **Pourquoi le redirect coûte « zéro » :** il ne crée **aucune instance**, **aucun calcul**. C'est une réponse de quelques octets renvoyée par l'ALB. Le garder ne coûte rien, l'enlever fait perdre le rattrapage des visiteurs en `http://`.

**Comment l'implémenter dans notre code :** il faudrait ajouter un `count` au listener HTTP, ou une variable du type `http_listener_mode = "redirect" | "disabled"`. Aujourd'hui le listener 80 est **toujours** créé — c'est un choix assumé : *« on ne laisse jamais un visiteur dans le vide »*.

> **La phrase pour le jury :** *« Le listener 80 ne sert pas de contenu : il ne sert qu'à rattraper les visiteurs qui arrivent en HTTP. Le supprimer est possible, mais cela transforme une redirection invisible en page d'erreur pour l'utilisateur. »*

#### Le port 80 expose-t-il les données ? (question de sécurité)

> **Réponse courte :** le redirect ne **crée** pas de risque, mais il ne **protège** rien non plus. Le risque vient de la **première requête**, déjà partie en clair.

**Le point crucial : le 301 arrive APRÈS.**

```text
1. le navigateur envoie la requête en CLAIR sur le port 80   ← déjà trop tard
2. l'ALB répond 301                                          ← le redirect
3. le navigateur recommence, chiffré, sur le 443
```

> **L'image :** c'est un panneau « attention, route non sécurisée » planté **après** le virage. Il ne protège pas la portion déjà parcourue.

**Ce qui circule en clair dans cette première requête :**

| Élément | Risque |
|---|---|
| **l'URL complète** (chemin + query string) | `http://site.fr/reset?token=abc` → le token est lisible sur le réseau |
| **les cookies** | ⚠️ **seulement** s'ils ne sont pas marqués `Secure` |
| **le corps d'un POST** | un formulaire soumis en `http://` envoie le mot de passe en clair |
| **les en-têtes** | `Authorization`, `Referer`, etc. |

**Ce que le redirect apporte quand même :**

| Effet | Valeur |
|---|---|
| le client ne **continue** pas en HTTP | ✅ coupe l'exposition après la 1re requête |
| le `301` est **mis en cache** par le navigateur | ✅ les visites suivantes vont droit en HTTPS |
| il **prévient** l'utilisateur (invisible) | ✅ meilleure expérience qu'une erreur |

**Les trois vraies protections (le redirect ne les remplace pas) :**

| Protection | Où ? | Ce qu'elle fait |
|---|---|---|
| **cookie `Secure`** | dans l'application | le navigateur **n'envoie jamais** le cookie en HTTP |
| **HSTS** (`Strict-Transport-Security`) | en-tête HTTP renvoyé par le site | après la 1re visite, le navigateur **refuse** HTTP et **réécrit** l'URL avant l'envoi |
| **HSTS preload** | liste intégrée aux navigateurs | protège **même la toute première visite** |
| liens et formulaires en `https://` | dans les pages | l'utilisateur ne commence jamais en HTTP |

> **HSTS est la seule réponse qui agit AVANT l'envoi.** C'est pour ça que le redirect seul ne suffit pas en production.

**Détail à connaître : un `301` sur un POST perd le corps.**

Le navigateur transforme le `POST` en `GET` (comportement de la norme pour 301/302). Un formulaire soumis en HTTP n'est donc **pas rejoué** en HTTPS : les données sont **perdues** — mais elles ont déjà transité en clair. C'est pourquoi les formulaires doivent être **servis** en HTTPS.

**L'autre jambe : ALB → EC2 en HTTP**

| Segment | Chiffré ? |
|---|---|
| navigateur → ALB | ✅ **HTTPS** (TLS terminé par l'ALB) |
| ALB → EC2 (port 80) | ❌ **HTTP en clair** — mais dans un **subnet privé** |

> Le trafic ne traverse **pas** Internet, mais il traverse le **réseau du VPC**. Quiconque a un accès réseau interne (instance compromise, mirroring de trafic, administrateur malveillant) peut le lire.
>
> **Acceptable ici**, car l'application ne manipule pas de données réglementées. En contexte PCI-DSS ou santé, on active le **chiffrement de bout en bout** (listener HTTPS + target group HTTPS sur le port 443 des instances).

**Ce qu'il faudrait ajouter au projet (amélioration) :**

```nginx
# uniquement si un certificat existe, sinon HSTS casserait le site
add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
```

> ⚠️ **Piège :** HSTS **sans** HTTPS rend le site **inaccessible** (le navigateur force `https://` vers un port qui n'écoute pas). Il doit donc être ajouté **conditionnellement**, dans la branche `certificate_arn != ""` du template.

> **Et `X-Forwarded-Proto` ?** Le template nginx le transmet déjà à l'application : elle peut ainsi savoir que la requête d'origine était en HTTP et forcer elle-même un `Secure` sur ses cookies.

**La phrase pour le jury :**

> « Le redirect 301 ne protège pas la première requête : elle est déjà partie en clair. Ce sont les cookies `Secure` et l'en-tête HSTS qui protègent réellement, parce qu'ils agissent avant l'envoi. Le redirect est un filet d'expérience utilisateur, pas une mesure de sécurité. »

```hcl
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"
```

> `load_balancer_arn` : **le lien** avec l'ALB. C'est ce champ qui rattache l'écouteur à la porte.

#### Le problème : une seule consigne, mais deux cas possibles

Notre projet doit fonctionner **avec ou sans certificat** :

| Situation | `certificate_arn` | Comportement souhaité |
|---|---|---|
| Pas de domaine / pas de certificat | `""` (vide) | le port 80 **sert directement** l'application |
| Certificat ACM fourni | `"arn:aws:acm:..."` | le port 80 **redirige** vers le 443 |

On ne peut pas écrire les deux : l'ALB n'accepte **qu'une** action par défaut par listener.

#### La solution : `dynamic` avec une liste de 0 ou 1 élément

```hcl
  dynamic "default_action" {
    for_each = var.certificate_arn == "" ? [1] : []
    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.app.arn
    }
  }

  dynamic "default_action" {
    for_each = var.certificate_arn == "" ? [] : [1]
    content {
      type = "redirect"
      redirect {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }
```

#### Décortiquons la condition

```hcl
var.certificate_arn == "" ? [1] : []
```

| Partie | Sens |
|---|---|
| `condition ? A : B` | « si condition alors A, sinon B » (l'opérateur **ternaire**) |
| `[1]` | une liste **d'un** élément → le bloc est **créé 1 fois** |
| `[]` | une liste **vide** → le bloc est **créé 0 fois** |

> **`[1]` n'est pas une valeur utile.** C'est juste un **compteur déguisé** : « fais-le une fois ». On pourrait écrire `["x"]` ou `[true]`, ça marcherait pareil. La valeur n'est jamais lue.
>
> **Analogie :** `for_each` est une **photocopieuse**. On lui donne **une feuille** (`[1]`) → elle imprime un exemplaire. On lui donne **zéro feuille** (`[]`) → elle n'imprime rien.

**Résultat :**

| `certificate_arn` | 1er bloc `forward` | 2e bloc `redirect` |
|---|---|---|
| `""` | ✅ créé | ❌ absent |
| `"arn:..."` | ❌ absent | ✅ créé |

> **Pourquoi pas un `if` ?** HCL n'a pas de `if` autour d'un bloc. Les deux outils disponibles sont `count` (sur une **ressource**) et `dynamic` (sur un **bloc**). Ici, on veut agir sur **un bloc à l'intérieur** d'une ressource → `dynamic` est le seul choix.

> **Pourquoi pas `count` sur le listener ?** Parce que dans le cas « sans certificat », **on veut quand même le listener HTTP**. Il ne doit pas disparaître, seulement changer de consigne. `count` supprimerait tout le listener.

#### `HTTP_301` : redirection permanente

| Code | Nom | Signification | Cache navigateur |
|---|---|---|---|
| **301** | Moved Permanently | « cette adresse a définitivement déménagé » | ✅ **mis en cache longtemps** |
| 302 | Found | « redirection temporaire » | ❌ non mis en cache |
| 307 / 308 | équivalents stricts | conservent la méthode HTTP | selon le code |

> **Pourquoi 301 ?** On veut que le navigateur **retienne** « ce site est en HTTPS » et n'appelle plus le 80. C'est plus efficace.

> ⚠️ **Le piège du 301 :** il est **difficile à annuler**. Un navigateur qui a mémorisé un 301 continue de rediriger même après correction. Pendant une migration ou un test, on préfère souvent **302**. Notre choix de 301 est valable **parce que** le HTTPS est une destination stable et définitive.

> **Ce que le `redirect` ne précise pas reste inchangé :** on ne met ni `host` ni `path` → l'ALB **conserve** le nom de domaine et le chemin. On ne redirige que le **schéma** et le **port**.

---

### 5. Le listener HTTPS : `aws_lb_listener.https`

```hcl
resource "aws_lb_listener" "https" {
  count = var.certificate_arn == "" ? 0 : 1
```

> **`count` ici, `dynamic` là-haut.** Pourquoi cette différence ?
>
> | Cas | Ce qu'on veut | Outil |
> |---|---|---|
> | Listener HTTPS | **ne pas exister du tout** sans certificat | `count = 0` |
> | Action par défaut du 80 | **exister mais changer** de type | `dynamic` |
>
> **Règle :** `count` agit sur **la ressource entière** ; `dynamic` agit sur **un bloc à l'intérieur**.

> **Conséquence :** sans certificat, `plan` annonce **3 ressources** ; avec certificat, **4**. C'est normal, ce n'est pas une erreur.

```hcl
  port            = 443
  protocol        = "HTTPS"
  ssl_policy      = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn = var.certificate_arn
```

#### La politique TLS : `ELBSecurityPolicy-TLS13-1-2-2021-06`

C'est la **liste des versions de TLS et des algorithmes** que l'ALB accepte pour négocier le chiffrement.

| Version | Statut dans cette politique |
|---|---|
| **TLS 1.3** | ✅ accepté |
| **TLS 1.2** | ✅ accepté |
| TLS 1.1 | ❌ **refusé** |
| TLS 1.0 | ❌ **refusé** |

**Analogie :** c'est le **panneau à l'entrée** : « on parle le français et l'anglais moderne ; les dialectes obsolètes, non ».

> **Pourquoi c'est un bon choix :** TLS 1.0 et 1.1 sont **officiellement obsolètes (RFC 8996)** et vulnérables (BEAST, POODLE). Les refuser est une **exigence de conformité** (PCI-DSS notamment).
>
> **Le compromis :** un très vieux client (Internet Explorer 10, Android 4) ne pourra plus se connecter. En 2026, c'est acceptable — et c'est **exactement** le sens de la phrase à dire au jury.

> **Le nom se lit :** `TLS13` = TLS 1.3, `1-2` = TLS 1.2 aussi, `2021-06` = version de la politique publiée par AWS en juin 2021.

#### L'action par défaut du HTTPS

```hcl
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
```

> Ici, **pas de `dynamic`** : le listener HTTPS n'existe que si le certificat existe, donc son action est **toujours** `forward`. Aucune condition à gérer.

> ⚠️ **Pas de bloc `redirect` ici :** rediriger le 443 vers le 443 serait une **boucle infinie**. C'est une erreur classique de débutant.

---

### 6. Les liens avec les autres fichiers

| Ce fichier utilise… | …défini dans | Lien |
|---|---|---|
| `aws_security_group.alb` | `security-groups.tf` | **qui** a le droit d'entrer |
| `aws_subnet.public[*]` | `network.tf` | **où** l'ALB pose ses cartes réseau |
| `aws_vpc.this` | `network.tf` | **à quel réseau** appartient le target group |
| `local.name_prefix` | `locals.tf` | le préfixe des noms |
| `var.web_port` | `variables.tf` | le port visé (80) |
| `var.health_check_path` | `variables.tf` | l'URL de la ronde |
| `var.certificate_arn` | `variables.tf` | active ou non HTTPS |
| `aws_lb_target_group.app.arn` | utilisé par `compute.tf` | **l'ASG y inscrit ses instances** |

#### Le cercle complet d'une requête

```
Internet
   │
   ▼
[ALB : listener 443]              alb.tf
   │  default_action = forward
   ▼
[target group : la liste]         alb.tf
   │  choix d'une instance SAINE
   ▼
[instance EC2 : nginx :80]        compute.tf  ← l'ASG l'a inscrite
   │  proxy
   ▼
[conteneur : 8080]                user_data
```

> **La double boucle à ne pas oublier :**
> - `compute.tf` **connaît** `alb.tf` (`target_group_arns = [aws_lb_target_group.app.arn]`) → l'ASG **inscrit** les instances.
> - `alb.tf` **ne connaît pas** `compute.tf` → l'ALB ne crée aucune instance.
>
> **Il n'y a donc pas de dépendance circulaire :** le lien va dans **un seul sens** dans le code.

> **Et le health check ?** Il est **dans `alb.tf`** (le target group), mais c'est **l'ASG** qui l'utilise comme critère de remplacement (`health_check_type = "ELB"`). Chaque fichier a une moitié de la logique.

---

### 7. Questions pièges et réponses

| Question | Réponse courte |
|---|---|
| « L'ALB a-t-il une adresse IP fixe ? » | **Non.** Il expose un **nom DNS**. Pour une IP fixe : AWS Global Accelerator, ou un NLB devant. |
| « Pourquoi deux subnets pour l'ALB ? » | Exigence AWS : **au moins deux AZ**. Sinon une panne d'AZ rend le service indisponible. |
| « Où sont les règles de routage par URL ? » | **Ici il n'y en a pas** : une seule `default_action`. Un routage `/api` → un groupe, `/static` → un autre, serait dans des `aws_lb_listener_rule` (non utilisés). |
| « Les sessions utilisateur sont-elles collantes ? » | **Non**, `stickiness` n'est pas activé. L'application est **sans état** : si elle a besoin de sessions, elles doivent aller dans un **store partagé** (Redis, DynamoDB), pas dans la mémoire d'une instance — sinon le load balancing casse. |
| « Que se passe-t-il si les deux instances tombent ? » | L'ALB renvoie **503** (aucune cible saine). L'ASG les recrée, mais il y a une **coupure** : `min_size = 2` ne protège que d'une panne sur deux. |
| « Pourquoi `HTTP` entre l'ALB et l'instance, pas HTTPS ? » | Le trafic reste dans un **subnet privé**, sur un réseau isolé. Ajouter TLS interne doublerait le coût CPU sans gain réel ici. En environnement réglementé, on l'active (chiffrement de bout en bout). |
| « Comment obtenir le certificat ? » | **ACM** (AWS Certificate Manager), gratuit pour un ALB, avec validation DNS du domaine. Puis on renseigne `certificate_arn`. **Aucune clé privée à gérer.** |

---

### 8. Phrases pour le jury

> « L'ALB est un service de couche 7 : il termine la connexion, lit la requête HTTP et choisit un serveur sain. C'est pour cela qu'il exige un Security Group et un subnet par zone de disponibilité. »

> « Le target group est l'annuaire des serveurs disponibles. L'ASG y inscrit automatiquement chaque instance et l'en retire à sa destruction : le lien est déclaré une seule fois, dans `compute.tf`. »

> « Le health check interroge l'application en HTTP toutes les 30 secondes. Trois échecs consécutifs la retirent du service en 90 secondes ; deux succès la réintègrent. Ce déséquilibre volontaire évite d'exclure une instance sur un incident réseau passager. »

> « Le `deregistration_delay` de 30 secondes laisse les requêtes en cours se terminer avant la suppression d'une instance : c'est la contrepartie du déploiement sans coupure. »

> « Le listener HTTP s'adapte à la configuration : si aucun certificat n'est fourni, il sert directement l'application ; si un certificat ACM est présent, il redirige en 301 vers HTTPS. Ce comportement conditionnel est obtenu avec un bloc `dynamic` piloté par une liste de zéro ou un élément. »

> « La politique TLS n'accepte que TLS 1.3 et 1.2, conformément à la RFC 8996 qui déprécie les versions antérieures. »

> « `drop_invalid_header_fields` rejette les en-têtes HTTP malformés et ferme la porte aux attaques de type request smuggling. »

---

### 9. Récapitulatif en une image

> L'ALB est **l'agent d'accueil** d'un immeuble.
> Le **listener** est la porte où il se tient.
> La **default_action** est la consigne qu'il applique.
> Le **target group** est le tableau des employés présents.
> Le **health check** est la ronde qui met le tableau à jour.
> Le **deregistration_delay** est le temps qu'on laisse à un employé pour finir avec son client.

---

## Annexe E — Détruire proprement (et ne rien payer)

### 1. Deux protections qui n'ont rien à voir

| | `lifecycle { prevent_destroy = true }` | `enable_deletion_protection = true` |
|---|---|---|
| **Qui bloque ?** | **Terraform** | **AWS** |
| **Niveau** | dans le code (`compute.tf` en a un) | attribut de la ressource |
| **Protège contre** | `terraform destroy`, `apply` qui remplace | **tout le monde** : Terraform, console, CLI, autre outil |
| **Message d'erreur** | `Instance cannot be destroyed` (Terraform) | `InvalidConfigurationRequest` (AWS) |

**La différence en une image :**

| Mécanisme | Image |
|---|---|
| `prevent_destroy` | un **mot collé sur ta propre porte** : « ne pas démolir ». Seul **toi** le lis. |
| `deletion_protection` | un **verrou posé par le syndic** : tout le monde doit le respecter, même si tu ne lis pas le mot. |

> **Conséquence pratique :** `deletion_protection` fonctionne **même si le state Terraform est perdu** ou si quelqu'un passe par la console. C'est la protection la plus solide des deux.

---

### 2. Pourquoi protéger un ALB en particulier ?

Un ALB n'est pas « une machine de plus ». C'est **la porte d'entrée** :

| Si l'ALB disparaît | Conséquence |
|---|---|
| les instances restent saines | …mais **personne ne peut les joindre** : **panne totale** |
| on le recrée | son **nom DNS change** (`webapp-ha-dev-alb-1234567890.us-east-1.elb.amazonaws.com`) |
| un enregistrement Route 53 pointait dessus | il pointe maintenant **dans le vide** |
| CloudFront l'avait comme origine | origine cassée |
| WAF / certificat / règles y étaient attachés | à reconfigurer |

> **Le point clé :** le nom DNS d'un ALB contient un **identifiant aléatoire**. On ne peut pas le « retrouver » à l'identique après une recréation. Tout ce qui pointait dessus casse.

### Les quatre scénarios réels qu'elle évite

| Scénario | Ce qui se passe sans protection |
|---|---|
| **Faute de frappe** : `terraform destroy` au lieu de `terraform plan` | l'infrastructure de prod disparaît |
| **Mauvais contexte** : mauvais compte AWS, mauvais `-var-file`, mauvais workspace | on détruit le mauvais environnement |
| **Remplacement involontaire** : on renomme l'ALB, on change ses subnets, on passe `internal = true` | Terraform **détruit puis recrée** → coupure + DNS changé |
| **Automatisation** : un job CI, un script, un coéquipier pressé | destruction silencieuse |

> **Le 3e cas est le plus insidieux.** Une modification qui *paraît* anodine peut forcer un remplacement. Avec la protection, la suppression est refusée, **l'`apply` échoue**, et l'ancien ALB continue de servir. On préfère une erreur bruyante à une panne silencieuse.

---

### 3. Le prix de la protection (à assumer)

`enable_deletion_protection = true` **empêche `terraform destroy` d'aboutir**. Et `destroy` **n'est pas atomique** :

```
Terraform supprime dans l'ordre des dépendances :
  instances ✅ → target group ✅ → ALB ❌ (AWS refuse)
  → il s'arrête là
  → NAT gateways, VPC, EFS… sont TOUJOURS LÀ
  → et TOUJOURS FACTURÉS
```

> **C'est le vrai danger :** un destroy qui échoue à mi-chemin laisse une infrastructure **incomplète mais payante**. C'est exactement le scénario « je croyais avoir tout supprimé ».

**Donc :**

| Contexte | Valeur | Raison |
|---|---|---|
| Lab / projet étudiant | **`false`** ✅ (notre choix) | on veut pouvoir tout détruire en une commande |
| Production | **`true`** | une panne de 30 min coûte plus cher que le temps de nettoyage |

> **Dans notre projet, la variable existe et vaut `false` par défaut.** Le mécanisme est **câblé** mais désactivé : c'est un choix conscient, pas un oubli. À dire tel quel au jury.

---

### 4. Détruire malgré la protection : les deux étapes

> **La règle en une phrase :** *si `enable_deletion_protection = true`, il faut d'abord le passer à `false` avec un `apply`, **puis** détruire.*
> **Dans notre projet, il vaut `false`** → `terraform destroy` suffit, en une seule commande.

**Il faut d'abord désactiver, puis détruire.**

```powershell
# Étape 1 — désactiver la protection
terraform apply -var="enable_deletion_protection=false"

# Étape 2 — détruire
terraform destroy
```

> **Pourquoi pas `terraform destroy -var="enable_deletion_protection=false"` ?**
> Parce qu'un `destroy` ne fait que **supprimer** : il ne met **pas à jour** l'ALB pour désactiver son attribut. AWS refuserait quand même. Il faut **un `apply` réussi** avant.

> **Bonne nouvelle :** la désactivation se fait **sans recréer l'ALB** (attribut modifiable sur place, `ModifyLoadBalancerAttributes`). Aucune coupure, aucun nouveau nom DNS.

---

### 5. La procédure de nettoyage complet

#### Étape 0 — Vérifier qu'on est sur le bon compte

```powershell
aws sts get-caller-identity
```

> **Toujours en premier.** Détruire le mauvais compte est irréversible.

#### Étape 1 — Prévisualiser

```powershell
cd terraform
terraform plan -destroy
```

> Tu dois voir **autant de `destroy` que de ressources dans ton state**. Si tu vois autre chose (`change`, `replace`), arrête et comprends pourquoi.

#### Étape 2 — Détruire

```powershell
.\scripts\destroy.ps1
```

> Laisser tourner **jusqu'au bout**. Compter **5 à 10 minutes** : l'ALB, les NAT gateways et les instances ont chacun leur délai de suppression côté AWS.
>
> ⚠️ **Ne pas faire `Ctrl+C`.** Un destroy interrompu laisse un état intermédiaire ; il faut le **relancer** (Terraform reprend là où il s'est arrêté).

#### Étape 3 — Vérifier qu'il ne reste **rien** qui coûte

Le state peut être vide alors qu'AWS garde des objets. Voici la **liste des postes facturés**, avec la commande de contrôle :

```powershell
# 1. Les NAT gateways — LE poste le plus cher (~33 $/mois chacun)
aws ec2 describe-nat-gateways --query "NatGateways[?State!='deleted'].[NatGatewayId,State]" --output table

# 2. L'ALB
aws elbv2 describe-load-balancers --query "LoadBalancers[].[LoadBalancerName,State.Code]" --output table

# 3. Les instances EC2
aws ec2 describe-instances --filters "Name=instance-state-name,Values=pending,running,stopping,stopped" --query "Reservations[].Instances[].[InstanceId,State.Name]" --output table

# 4. Les volumes EBS (facturés même détachés !)
aws ec2 describe-volumes --query "Volumes[].[VolumeId,State,Size]" --output table

# 5. Les Elastic IP non attachées (facturées ~3,60 $/mois)
aws ec2 describe-addresses --query "Addresses[].[PublicIp,AssociationId]" --output table

# 6. L'endpoint EC2 Instance Connect (~7,30 $/mois)
aws ec2 describe-instance-connect-endpoints --query "InstanceConnectEndpoints[].[InstanceConnectEndpointId,State]" --output table

# 7. EFS
aws efs describe-file-systems --query "FileSystems[].[FileSystemId,Name,SizeInBytes.Value]" --output table

# 8. S3
aws s3 ls

# 9. ECR
aws ecr describe-repositories --query "repositories[].repositoryName" --output table

# 10. CloudWatch Logs
aws logs describe-log-groups --query "logGroups[].[logGroupName,storedBytes]" --output table
```

> **Tout doit être vide ou `deleted` / `delete-complete`.** Si une ligne subsiste, elle **coûte de l'argent chaque heure**.

> **Le filtre par tag** fonctionne aussi, puisque tout est tagué `Project = webapp-ha` :
> ```powershell
> aws resourcegroupstaggingapi get-resources --tag-filters Key=Project,Values=webapp-ha --query "ResourceTagMappingList[].ResourceARN" --output table
> ```
> **Une seule commande pour tout voir.** Si elle renvoie une liste vide, il ne reste rien.

#### Étape 4 — Regarder la seule source de vérité : la facture

```powershell
aws ce get-cost-and-usage --time-period Start=2026-12-01,End=2026-12-08 --granularity DAILY --metrics BlendedCost --group-by Type=DIMENSION,Key=SERVICE
```

> ⚠️ **La facturation a 12 à 24 h de retard.** Ne pas conclure « c'est bon » dans les 5 minutes.
>
> Dans un **compte AWS Academy / Learner Lab**, Cost Explorer est souvent **désactivé** : utilise l'onglet *Billing* ou la commande par tags ci-dessus.

#### Étape 5 — Le filet de sécurité

Créer une **alerte de budget** (gratuit, et ça sauve) :

```
Billing and Cost Management → Budgets → Créer un budget
  Type          : Cost budget
  Montant       : 5 $
  Alerte        : à 50 % et à 100 %
  Destinataire  : ton e-mail
```

> **Un budget ne coupe rien** : il **prévient**. Mais un e-mail à 2,50 $ te laisse le temps de réagir avant que la note monte.

> **Si tu es en Learner Lab :** la fin du lab coupe tout automatiquement, mais **les ressources persistent entre deux sessions**. Un NAT gateway oublié le lundi tourne encore le vendredi. Le contrôle par tags reste utile.

---

### 6. Les quatre échecs classiques de `destroy`

| Erreur | Cause | Solution |
|---|---|---|
| `InvalidConfigurationRequest: deletion protection is enabled` | notre ALB | `apply -var="enable_deletion_protection=false"` puis `destroy` |
| `RepositoryNotEmptyException` | **des images dans ECR** | ⚠️ **notre `ecr.tf` n'a pas `force_delete`** → vider le dépôt, ou ajouter l'attribut |
| `BucketNotEmpty` | des objets dans S3 | ✅ déjà couvert : `s3_force_destroy = true` |
| `DependencyViolation` (Security Group) | une ENI / un ALB encore attaché | attendre 1-2 min et **relancer** `destroy` |

> **Le cas ECR est un vrai trou dans notre configuration actuelle.** `force_delete` n'est pas défini, donc un dépôt contenant une image **bloque le destroy**. Deux options : vider le dépôt à la main, ou ajouter `force_delete = true` sur `aws_ecr_repository.app` (cohérent avec `s3_force_destroy` et `force_delete = true` de l'ASG).

#### Le plan B : si `destroy` reste bloqué

1. **Relancer** `terraform destroy` (souvent suffisant : les dépendances ont fini de se détacher).
2. Si ça bloque encore, supprimer **manuellement dans la console**, dans cet ordre :
   `ALB → ASG → instances → volumes → NAT gateways → EIP → EFS → subnets → IGW → VPC`.
3. Puis **resynchroniser le state**, sinon Terraform croit encore que tout existe :
   ```powershell
   terraform state list
   terraform state rm <adresse_de_la_ressource>
   ```

> ⚠️ **Supprimer à la main sans nettoyer le state** est la cause n°1 des `terraform plan` incompréhensibles ensuite.

---

### 7. L'ordre à ne pas inverser

```text
1. aws sts get-caller-identity        ← le bon compte ?
2. terraform plan -destroy            ← qu'est-ce qui va partir ?
3. terraform destroy                  ← laisser finir
4. contrôle par tags                  ← reste-t-il quelque chose ?
5. facture (J+1)                      ← la vérité
```

---

### 8. Phrases pour le jury

> « La protection contre la suppression est un verrou côté AWS, pas côté Terraform : elle bloque aussi une suppression faite depuis la console. Elle est désactivée en environnement de lab pour permettre un `destroy` complet, et activée en production. »

> « Détruire un ALB change son nom DNS : tout ce qui pointe dessus — Route 53, CloudFront, WAF — casse. C'est la vraie raison de le protéger, au-delà du simple risque de fausse manœuvre. »

> « Le nettoyage est vérifié par une requête sur les tags du projet, puis contrôlé sur la facture : un `terraform destroy` réussi ne garantit pas qu'aucune ressource facturée ne subsiste. »

---

## Annexe F — `efs.tf` : le meuble à tiroirs partagé

### Le rôle du fichier

**4 ressources par défaut (5 si les sauvegardes sont activées) :**

| Ressource | Rôle | Nombre |
|---|---|---|
| `aws_efs_file_system.this` | le **système de fichiers** lui-même | 1 |
| `aws_efs_access_point.app` | la **porte d'entrée** avec identité imposée | 1 |
| `aws_efs_mount_target.this` | la **prise réseau** dans chaque AZ | `az_count` = **2** |
| `aws_efs_backup_policy.this` | les sauvegardes automatiques | 0 ou 1 |

> **Total : 4** par défaut (1 + 1 + 2 + 0), **5** avec `enable_efs_backup = true`.

---

### 1. Pourquoi EFS est **indispensable** ici

#### Le problème concret

L'ASG crée **2 instances**, et il les **remplace** régulièrement.

| Où écrit l'application ? | Que se passe-t-il ? |
|---|---|
| sur le **disque local** de l'instance A | l'instance B **ne voit rien** |
| un utilisateur uploade sur A | la requête suivante part sur B → **404** |
| A est remplacée par `instance_refresh` | **tous les fichiers sont perdus** |

> **Le disque d'une instance EC2 est éphémère.** Il naît et meurt avec elle. Un ASG + un disque local = **des données qui disparaissent au premier remplacement**.

#### L'analogie

| Stockage | Image |
|---|---|
| **EBS** (disque de l'instance) | le **tiroir personnel** de ton bureau : personne d'autre n'y accède, et il part à la poubelle avec ton départ |
| **EFS** | le **meuble à tiroirs du couloir** : tout le monde y accède, et il reste quand les employés changent |

> **EFS = un système de fichiers en réseau**, basé sur le protocole **NFS v4.1**. Les instances le montent comme un dossier local (`/mnt/efs`), mais les données vivent **en dehors** d'elles.

#### Pourquoi pas S3 ou EBS ?

| Option | Adapté ? | Pourquoi |
|---|---|---|
| **EFS** | ✅ **notre choix** | POSIX, monté comme un dossier, partagé, survit aux instances |
| **S3** | ❌ pour des fichiers applicatifs | stockage **objet** : il faut **réécrire l'application** pour utiliser une API, pas un chemin |
| **EBS multi-attach** | ❌ | limité, un seul type de volume, très contraignant |
| **RDS** | ❌ | c'est une base de données, pas un système de fichiers |

> **La phrase clé :** *« EFS, c'est du NFS managé. L'application continue d'écrire dans un dossier — elle n'a pas besoin de connaître S3. »*

---

### 2. Le système de fichiers : `aws_efs_file_system.this`

```hcl
resource "aws_efs_file_system" "this" {
  creation_token   = "${local.name_prefix}-efs"
  encrypted        = true
  performance_mode = "generalPurpose"
  throughput_mode  = "elastic"

  lifecycle_policy {
    transition_to_ia = "AFTER_30_DAYS"
  }
```

#### `creation_token` : ce n'est **pas** un nom

> **EFS n'a pas de champ « nom ».** Il a un `creation_token`.

| Rôle | Explication |
|---|---|
| **jeton d'idempotence** | si l'appel API est rejoué, AWS renvoie **le même** système de fichiers au lieu d'en créer un deuxième |
| **unicité** | unique par région et par compte |
| **limite** | 64 caractères |

**Analogie :** ce n'est pas l'étiquette sur le meuble, c'est le **numéro de commande**. Si tu renvoies deux fois le même bon de commande, le menuisier ne fabrique pas deux meubles.

> **Le vrai nom, c'est le tag `Name`.** C'est lui qu'on voit dans la console.

##### Le mot à comprendre : **idempotence**

> **Idempotent** = « faire l'opération **deux fois** donne **le même résultat** que la faire **une fois** ».

| Opération | Idempotente ? |
|---|---|
| `x = 5` | ✅ oui (le refaire ne change rien) |
| `x = x + 1` | ❌ non (le refaire incrémente encore) |
| **`CreateFileSystem(creation_token = "webapp-ha-dev-efs")`** | ✅ **oui** — le 2e appel renvoie **le même** système |

##### Le scénario concret que ça protège

```
1. Terraform envoie  CreateFileSystem(token = "webapp-ha-dev-efs")
2. AWS CRÉE le système de fichiers ✅
3. la réponse se perd en route (coupure réseau, timeout du SDK)
4. le SDK AWS RETENTE automatiquement l'appel
```

| Sans jeton | Avec jeton |
|---|---|
| le 2e appel crée un **2e système de fichiers** | le 2e appel renvoie **le 1er** |
| 💸 deux systèmes facturés, deux à nettoyer | ✅ un seul |

> **Les SDK AWS retentent automatiquement** en cas d'erreur réseau. Sans jeton, chaque retry risquerait de dupliquer la ressource. C'est **exactement** le problème que l'idempotence résout.

##### Pourquoi `${local.name_prefix}-efs` et **surtout pas** `uuid()`

| Expression | Valeur à chaque `apply` | Résultat |
|---|---|---|
| `"${local.name_prefix}-efs"` ✅ | **toujours** `webapp-ha-dev-efs` | même système, stable |
| `uuid()` ❌ | **une nouvelle** chaîne | un **nouveau système de fichiers à chaque apply** 💸 |

> **Le jeton doit être déterministe.** Il identifie **l'intention** (« le EFS de ce projet »), pas **l'appel**.
>
> `uuid()` transformerait la protection en générateur de ressources fantômes. C'est un piège classique.

> **Nuance :** Terraform suit déjà la ressource par son **ID** dans le state. Le jeton est une sécurité **de l'API AWS**, pas de Terraform — il protège des retries du SDK et des créations concurrentes.

#### `encrypted = true` : chiffrement **au repos**

| Question | Réponse |
|---|---|
| Qui chiffre ? | AWS, avec la clé managée `aws/elasticfilesystem` (KMS) |
| Qu'est-ce qui est chiffré ? | **les données et les métadonnées** sur le stockage |
| Peut-on l'activer **après** création ? | ❌ **non — définitif** |

> **Point à retenir :** le chiffrement au repos se choisit **à la création**. Se tromper impose de **recréer** le système de fichiers. C'est un argument pour le mettre **d'emblée**, même en lab.

#### `performance_mode` : deux profils

| Mode | Latence | Débit | Pour qui ? |
|---|---|---|---|
| **`generalPurpose`** ✅ | **la plus basse** | jusqu'à 35 000 IOPS | usage général, quelques dizaines de clients |
| `maxIO` | plus élevée | très élevé, opérations massivement parallèles | milliers de clients simultanés, HPC |

> **On prend `generalPurpose`** : 2 instances, une application web. `maxIO` serait **contre-productif** (plus de latence pour un débit dont on n'a pas besoin).

#### `throughput_mode` : comment le débit est fourni

| Mode | Fonctionnement | Coût |
|---|---|---|
| `bursting` | crédits qui s'accumulent quand on ne consomme pas | inclus, mais **plafonné** |
| `provisioned` | on **réserve** X Mo/s | **cher** (payé même sans usage) |
| **`elastic`** ✅ | s'adapte **automatiquement** à la demande | **au Go transféré** |

> **`elastic` = « je paie ce que je consomme ».** Avec un trafic de démo, le coût de débit est **quasi nul** — et on n'a pas à dimensionner à l'avance.
>
> **Le piège de `bursting` :** une fois les crédits épuisés, le débit **s'effondre** — ce qui se voit en production sous charge.

#### `lifecycle_policy` : déplacer le froid vers le moins cher

```hcl
lifecycle_policy {
  transition_to_ia = "AFTER_30_DAYS"
}
```

| Classe | Prix (us-east-1) | Quand ? |
|---|---|---|
| **Standard** | ~**0,30 $/Go-mois** | accès fréquent |
| **Infrequent Access (IA)** | ~**0,016 $/Go-mois** | fichiers non lus depuis 30 jours |

> **Économie : environ 19 fois moins cher** pour les données froides.

**Les deux contreparties à assumer :**

| Contrepartie | Détail |
|---|---|
| frais d'**accès** à l'IA | relire un fichier en IA coûte quelques centimes par Go |
| **latence** légèrement supérieure | premier accès un peu plus lent |

> **Amélioration possible :** `transition_to_primary_storage_class = "AFTER_1_ACCESS"` remet automatiquement le fichier en Standard dès qu'il est relu. Non utilisé ici, mais c'est le réglage idéal en production.

---

### 3. L'access point : la porte avec badge

```hcl
resource "aws_efs_access_point" "app" {
  file_system_id = aws_efs_file_system.this.id

  posix_user {
    uid = 1000
    gid = 1000
  }

  root_directory {
    path = "/app"
    creation_info {
      owner_uid   = 1000
      owner_gid   = 1000
      permissions = "0755"
    }
  }
```

#### Le problème qu'il résout

**Sans access point**, monter EFS donne accès à **tout le système de fichiers**, avec l'identité de celui qui monte (souvent **root**). N'importe quelle instance compromise pourrait lire, écrire ou **effacer** tout.

**Avec un access point**, on obtient deux garanties :

| Garantie | Ce qu'elle fait |
|---|---|
| **confinement** (`root_directory.path`) | la racine visible devient `/app` : **impossible de sortir** par `../` |
| **identité imposée** (`posix_user`) | toutes les opérations sont vues comme **uid 1000**, quoi que fasse le client |

**L'image :** au lieu de donner **les clés de l'immeuble**, on donne un **badge** qui n'ouvre que le **3e étage**, et le système d'accès enregistre « employé n°1000 » **quoi qu'il arrive**.

> **Très bon point de jury :** c'est une défense **côté serveur**. Même si l'instance est compromise, elle ne peut pas sortir de `/app` ni changer d'identité.

#### Pourquoi `uid = 1000` ?

Sur Ubuntu, l'utilisateur `ubuntu` a **uid 1000**. C'est aussi l'uid typique de l'utilisateur dans une image Docker non-root.

| Élément | Valeur |
|---|---|
| `uid` / `gid` | `1000` |
| `permissions` | `0755` = propriétaire **rwx**, groupe **r-x**, autres **r-x** |

> **`creation_info` ne s'applique qu'à la création.** Si `/app` existe déjà, ces permissions sont **ignorées** — le dossier garde les siennes.

> ⚠️ **La limite honnête à connaître :** le conteneur doit tourner avec **uid 1000**. S'il tourne en `root` (uid 0) ou en `www-data` (uid 33), il **ne pourra pas écrire** — l'access point impose 1000, sans négociation.
>
> C'est aussi pour ça que **nginx** (uid 33) ne doit pas écrire sur `/mnt/efs` : dans ce projet, il ne fait que **lire** du statique et **proxyfier**. Les écritures passent par le conteneur.

#### Décoder `0755` : ce que « others » peut vraiment faire

```
0   7      5      5
│   │      │      │
│   │      │      └── others (tout le reste) : r-x
│   │      └───────── group  (gid 1000)      : r-x
│   └──────────────── owner  (uid 1000)      : rwx
└──────────────────── type : 0 = fichier/dossier normal
```

| Bit | Sur un **fichier** | Sur un **dossier** |
|---|---|---|
| `r` (4) | **lire** le contenu | **lister** (`ls`) |
| `w` (2) | **modifier** le contenu | **créer / supprimer** des entrées |
| `x` (1) | **exécuter** le programme | **traverser** (entrer / résoudre un chemin) |

> **La réponse à ta question :** sur un **dossier**, `x` ne veut **pas** dire « exécuter ». Il veut dire **« traverser »**.
> Sans `x`, un processus **ne peut même pas résoudre** `/mnt/efs/app/fichier.txt`, même s'il a le droit de lire le fichier.

**Ce que `0755` autorise réellement sur `/app` :**

| Qui | Peut lister ? | Peut entrer ? | Peut **créer / supprimer** ? |
|---|---|---|---|
| **uid 1000** (le conteneur) | ✅ | ✅ | ✅ **oui — seul à pouvoir écrire** |
| **gid 1000** | ✅ | ✅ | ❌ non |
| **others** | ✅ | ✅ | ❌ **non** |

> **Le bit qui compte, c'est `w`.** Et il n'est présent **que** pour le propriétaire. Le reste est de la **lecture**.

**Pourquoi ne pas mettre `0750` (sans « others ») ?**

| Mode | Effet | Risque |
|---|---|---|
| `0755` ✅ | tous peuvent **lire**, seul uid 1000 **écrit** | quasi nul |
| `0750` | seuls uid/gid 1000 accèdent | plus strict, mais **casse** tout outil tournant sous un autre uid (nginx, agent CloudWatch, scripts) |
| `0700` | seul uid 1000 accède | **très** strict — à réserver à un volume purement applicatif |

> **`0755` est le mode standard** des racines d'access point EFS. `0750` serait **plus strict** et fonctionnerait ici, mais `0755` reste **défendable** : le `w` est bien réservé au propriétaire.

**Et surtout : les permissions sont la 3e couche, pas la 1re.**

| Couche | Ce qu'elle empêche |
|---|---|
| 1. **subnet privé** | personne depuis Internet ne peut joindre EFS |
| 2. **Security Group (2049 depuis `app`)** | une machine **sans** le SG `app` ne peut **même pas monter** |
| 3. **permissions POSIX** | une fois monté, on ne peut pas écrire hors du propriétaire |
| 4. **access point `/app`** | même monté, on **ne sort pas** du répertoire |

> Le bit « others peut traverser » ne profite qu'à des clients qui **peuvent déjà monter** — c'est-à-dire uniquement les instances `app`.

#### « J'ai accès à la VM, je fais ce que je veux ? »

**Non — et c'est précisément le but.** Il faut distinguer trois pouvoirs.

| Pouvoir | Qui l'a ? | Limite |
|---|---|---|
| **agir sur la machine** | toi (SSM/SSH + `sudo`) | ✅ oui, tu es root **localement** |
| **agir sur EFS** | l'access point | ❌ **root lui-même est ramené à uid 1000** |
| **agir sur l'infrastructure** | Terraform + IAM | ❌ pas depuis la machine |

**Le point qui impressionne : l'access point désarme root.**

> Avec un access point EFS, **toutes** les requêtes sont émises avec le `posix_user` déclaré (1000). Même `sudo` sur l'instance écrit **en tant que uid 1000**, et **ne peut pas remonter** au-dessus de `/app`.

| Sans access point | Avec access point |
|---|---|
| root du client = **root sur EFS** | root du client = **uid 1000 sur `/app`** |
| peut tout lire, tout effacer | ne peut rien faire hors de `/app` |

**Et « faire ce que je veux » sur la machine est un piège :**

| Ce que tu fais à la main | Ce qui se passe |
|---|---|
| installer un paquet | **perdu** au prochain remplacement d'instance |
| modifier un fichier de conf | **perdu** — `instance_refresh` repart du Launch Template |
| créer un utilisateur | **perdu** |

> **La règle du cloud :** *« les instances sont du bétail, pas des animaux de compagnie »*. On ne les soigne pas une par une : on les **remplace**. Ce qui doit durer se met dans le **Launch Template**, le **user_data** ou **EFS** — jamais dans une machine.

> **Le principe de moindre privilège :** si ton accès est compromis, l'attaquant obtient **une instance**, pas le système. C'est le **rayon d'explosion** (*blast radius*) réduit.

> **En production, on va plus loin :** pas de SSH du tout, SSM avec **journalisation de session**, pas de `sudo`, accès limité dans le temps. Notre projet est déjà dans cet esprit : `key_name = ""` par défaut → **SSM uniquement**.

---

### 4. Les mount targets : une prise par AZ

```hcl
resource "aws_efs_mount_target" "this" {
  count = var.az_count

  file_system_id  = aws_efs_file_system.this.id
  subnet_id       = aws_subnet.private[count.index].id
  security_groups = [aws_security_group.efs.id]
}
```

#### Ce qu'est réellement un mount target

> **Un mount target n'est pas un « serveur EFS ».** C'est une **interface réseau (ENI)** créée dans un subnet, avec **une adresse IP privée**.

```
EFS (le meuble)
  │
  ├── mount target dans subnet privé AZ-a  → IP 10.0.11.x  ← ENI
  └── mount target dans subnet privé AZ-b  → IP 10.0.12.x  ← ENI
```

**Analogie :** le meuble à tiroirs est au sous-sol, mais il faut une **trappe dans chaque bâtiment**. Si le bâtiment B n'a pas de trappe, ses occupants doivent traverser la rue (trafic **inter-AZ** : latence et coût).

| Règle AWS | Détail |
|---|---|
| **1 mount target maximum par AZ** | par système de fichiers |
| L'instance monte le mount target de **son AZ** en priorité | sinon elle traverse |
| Consomme **une IP** du subnet | à prévoir dans le dimensionnement |

#### `count` + `count.index` : un par AZ, automatiquement

```hcl
count     = var.az_count
subnet_id = aws_subnet.private[count.index].id
```

| `count.index` | Subnet utilisé |
|---|---|
| 0 | `aws_subnet.private[0]` (AZ-a) |
| 1 | `aws_subnet.private[1]` (AZ-b) |

> **Pourquoi `private` et non `public` ?** EFS n'a **aucune raison** d'être joignable depuis Internet. Le trafic reste **interne** au VPC.

#### Le Security Group : NFS seulement

```hcl
security_groups = [aws_security_group.efs.id]
```

Dans `security-groups.tf` :

```hcl
resource "aws_security_group_rule" "efs_nfs_from_app" {
  type                     = "ingress"
  from_port                = 2049
  to_port                  = 2049
  protocol                 = "tcp"
  security_group_id        = aws_security_group.efs.id
  source_security_group_id = aws_security_group.app.id
}
```

| Élément | Valeur |
|---|---|
| Port | **2049** = NFS |
| Source | **le SG des instances app** — pas un CIDR |
| Effet | le bastion, ou n'importe quelle autre machine, **ne peut pas** monter EFS |

> **`source_security_group_id` plutôt qu'un CIDR :** c'est une autorisation **par identité**, pas par adresse. Une instance qui n'a pas le SG `app` ne passe pas, **même dans le même subnet**.

---

### 5. La politique de sauvegarde

```hcl
resource "aws_efs_backup_policy" "this" {
  count = var.enable_efs_backup ? 1 : 0

  file_system_id = aws_efs_file_system.this.id
  backup_policy { status = "ENABLED" }
}
```

| Aspect | Détail |
|---|---|
| Ce que ça fait | active les **sauvegardes quotidiennes** via **AWS Backup** |
| Défaut | `false` (variable `enable_efs_backup`) |
| Coût | stockage des sauvegardes + éventuel coût de restauration |

> **Pourquoi `false` par défaut ?** Parce qu'un lab n'a pas de données à sauvegarder, et que ça ajoute une ligne de facture.
>
> **En production : `true`, sans discussion.** Un EFS supprimé par erreur **sans sauvegarde** est une perte définitive. C'est le même raisonnement que `enable_deletion_protection`.

> **Nuance :** une sauvegarde **ne protège pas** d'une suppression accidentelle si la politique de rétention est trop courte. Il faut aussi penser au **coffre-fort (vault lock)** en contexte réglementé.

---

### 6. Le montage côté instance : le lien avec `compute.tf`

Le fichier `efs.tf` **crée** le stockage. C'est `user_data/app-bootstrap.sh.tpl` qui le **monte**.

```bash
mkdir -p /mnt/efs

for attempt in $(seq 1 30); do
  if mount -t efs -o tls,accesspoint=${efs_access_point_id} ${efs_id}:/ /mnt/efs; then
    break
  fi
  sleep 10
done

mountpoint -q /mnt/efs || exit 1
```

#### `tls` : le chiffrement **en transit**

| Segment | Chiffré ? |
|---|---|
| données **au repos** (sur le disque EFS) | ✅ `encrypted = true` |
| données **en transit** (instance ↔ EFS) | ✅ option `tls` |

> **L'option `tls` utilise `stunnel`.** C'est **exactement** pour ça que le bootstrap installe le paquet `stunnel4` à la ligne 14. **Sans lui, le montage échoue.**
>
> **Sans `tls`, le NFS circule en clair** dans le VPC — lisible par quiconque capture le trafic interne.

#### La boucle de 30 tentatives

```bash
for attempt in $(seq 1 30); do ... sleep 10; done
```

**Pourquoi ?** Un mount target met **quelques dizaines de secondes** à devenir disponible après sa création.

| Sans la boucle | Avec la boucle |
|---|---|
| `mount` échoue → le script s'arrête (`set -e`) → instance cassée | jusqu'à **5 minutes** d'attente → montage réussi |

> **C'est le pendant opérationnel du `depends_on`.** Terraform garantit que le mount target **existe** ; il ne garantit pas qu'il est **prêt à répondre**. La boucle couvre ce délai.

#### `/etc/fstab` : survivre à un redémarrage

```bash
echo "${efs_id}:/ /mnt/efs efs _netdev,tls,accesspoint=...,nofail 0 0" >> /etc/fstab
```

| Option | Rôle |
|---|---|
| `_netdev` | « c'est un **périphérique réseau** » → systemd attend que le réseau soit prêt |
| **`nofail`** | si EFS est injoignable au boot, **la machine démarre quand même** |
| `tls` | chiffrement en transit |

> ⚠️ **Sans `nofail`, c'est le crash au démarrage.** Un système de fichiers réseau indisponible bloque le boot : l'instance ne répond plus, l'ASG la tue, elle redémarre, elle bloque encore → **boucle infinie**. `nofail` est la ligne qui évite ce scénario.

---

### 7. Les liens avec les autres fichiers

| Ce fichier utilise… | …défini dans | Pourquoi |
|---|---|---|
| `aws_subnet.private[*]` | `network.tf` | où poser les mount targets |
| `aws_security_group.efs` | `security-groups.tf` | qui peut parler en NFS |
| `local.name_prefix`, `local.common_tags` | `locals.tf` | nommage et tags |
| `var.az_count` | `variables.tf` | nombre de mount targets |
| `var.enable_efs_backup` | `variables.tf` | activer les sauvegardes |

| Ce fichier est utilisé par… | Comment |
|---|---|
| `compute.tf` (ligne 136-137) | `efs_id` et `efs_access_point_id` passés au **template** |
| `compute.tf` (ligne 233) | `depends_on = [aws_efs_mount_target.this]` |
| `monitoring.tf` (ligne 169-170) | alarmes sur `TotalIOBytes` et `PercentIOLimit` |
| `outputs.tf` | expose l'ID du système et de l'access point |

#### La chaîne complète

```
network.tf       → les subnets privés
security-groups  → le SG efs (2049 depuis app)
efs.tf           → le meuble + le badge + les prises
compute.tf       → le script monte /mnt/efs  (depends_on)
monitoring.tf    → surveille les IO
```

---

### 8. Questions pièges et réponses

| Question | Réponse |
|---|---|
| « EFS, c'est un disque ? » | **Non**, c'est un **système de fichiers en réseau** (NFS). Aucune taille à provisionner : il grandit tout seul. |
| « Que se passe-t-il si une AZ tombe ? » | Le mount target de cette AZ disparaît, mais les instances de l'autre AZ continuent : elles utilisent **leur** mount target. |
| « Peut-on monter EFS depuis Internet ? » | **Non** : les mount targets sont dans des subnets **privés**, et le SG n'autorise que le SG `app`. |
| « Combien coûte un EFS vide ? » | **Rien en stockage.** On paie au Go stocké et au Go transféré. |
| « Pourquoi pas un bucket S3 monté ? » | Il existe des montages S3 (mountpoint-s3), mais **pas de POSIX complet** : pas de verrous, pas de permissions Unix, pas d'écriture aléatoire. |
| « Où sont les données si l'instance meurt ? » | **Dans EFS.** C'est précisément l'intérêt : la nouvelle instance remonte le même `/mnt/efs`. |
| « Qui peut lire les données ? » | Toute instance portant le SG `app`, et **seulement dans `/app`** grâce à l'access point. |

---

### 9. Phrases pour le jury

> « EFS est nécessaire dès que l'ASG a plus d'une instance : le disque d'une EC2 est éphémère et local, donc les fichiers déposés sur une instance seraient invisibles aux autres et perdus à son remplacement. »

> « L'access point est un contrôle d'accès côté serveur : il confine le montage au répertoire `/app` et impose l'identité uid 1000, quelle que soit l'identité du client. Même une instance compromise ne peut pas sortir de son répertoire. »

> « Un mount target est une interface réseau dans un subnet : il en faut un par zone de disponibilité pour éviter le trafic inter-AZ. C'est aussi pour cela qu'il consomme une adresse IP. »

> « Le chiffrement est assuré sur les deux plans : au repos par KMS, à la création et de façon définitive ; en transit par l'option `tls` du montage, qui s'appuie sur stunnel. »

> « La boucle de montage avec 30 tentatives et l'option `nofail` dans fstab traitent le cas où EFS n'est pas encore disponible : sans elles, l'instance échouerait au démarrage et l'ASG entrerait dans une boucle de remplacement. »

> « La politique de cycle de vie déplace les fichiers non lus depuis 30 jours vers Infrequent Access, à environ un vingtième du prix du stockage standard. »

---

### 10. Récapitulatif en une image

> **EFS** = le **meuble à tiroirs** du couloir (partagé, il reste quand les gens partent).
> **L'access point** = le **badge** qui n'ouvre qu'un étage et impose ton identité.
> **Le mount target** = la **trappe** dans chaque bâtiment (une par AZ).
> **Le SG** = le **garde** qui ne laisse entrer que les employés du service `app`.
> **Le chiffrement** = le meuble fermé à clé (au repos) **et** le coursier escorté (en transit).

---

## Annexe G — `s3-cloudfront.tf` : le coffre-fort et le livreur

### Le rôle du fichier

**11 ressources** avec CloudFront (8 sans) :

| Ressource | Rôle | Toujours ? |
|---|---|---|
| `random_id.bucket_suffix` | le suffixe unique du nom de bucket | ✅ |
| `aws_s3_bucket.assets` | le **bucket** | ✅ |
| `aws_s3_bucket_ownership_controls` | ACL désactivées | ✅ |
| `aws_s3_bucket_public_access_block` | **les 4 verrous** | ✅ |
| `aws_s3_bucket_versioning` | historique des objets | ✅ |
| `aws_s3_bucket_server_side_encryption_configuration` | chiffrement au repos | ✅ |
| `aws_s3_bucket_lifecycle_configuration` | cycle de vie + nettoyage | ✅ |
| `aws_s3_bucket_cors_configuration` | uploads navigateur | ✅ |
| `aws_cloudfront_origin_access_control` | **l'OAC** | si `enable_cloudfront` |
| `aws_cloudfront_distribution` | **le CDN** | si `enable_cloudfront` |
| `aws_s3_bucket_policy` | autorise **uniquement** CloudFront | si `enable_cloudfront` |

> Un `data` (`aws_cloudfront_cache_policy.optimized`) ne crée rien : il **lit** une politique managée AWS.

---

### 1. L'analogie

| Élément | Image |
|---|---|
| **S3** | un **entrepôt** fermé à clé, à un seul endroit |
| **CloudFront** | un **réseau de livreurs** présent dans le monde entier |
| **OAC** | le **badge nominatif signé** du livreur |
| **bucket policy** | la **consigne affichée sur la porte** : « seul le porteur de CE badge peut entrer » |
| **`AWS:SourceArn`** | « et ce badge doit être celui de **MA** distribution » |

> **Le fichier fait deux choses apparemment contradictoires :** il **ferme** le bucket à tout le monde, puis il **ouvre une seule porte** à CloudFront. C'est le cœur du sujet.

---

### 2. Le mot `assets`, le label, et le nom du bucket

#### `assets` : ce que le mot veut dire

> **« assets » = les ressources statiques d'un site** : images, CSS, JavaScript, polices, PDF, vidéos, icônes.

| Type de contenu | Où vit-il ? |
|---|---|
| **assets** (statique, identique pour tous) | **S3 + CloudFront** |
| pages générées par l'application | EC2 derrière l'ALB |
| fichiers **uploadés par les utilisateurs** | EFS |

> **Pourquoi pas les assets sur les instances ?** Ils seraient **dupliqués** sur chaque machine, **perdus** à chaque remplacement d'instance, et servis **sans cache de bordure**.

#### Le label Terraform n'est pas le nom AWS

```hcl
resource "aws_s3_bucket" "assets" {
         └── type ──┘  └─ label ─┘
```

| Partie | Rôle |
|---|---|
| `aws_s3_bucket` | le **type** de ressource, imposé par le provider |
| **`assets`** | le **label** : un nom **libre**, purement interne à Terraform |

> **Le label n'est PAS le nom AWS.** Le vrai nom est la valeur de l'attribut `bucket` : `webapp-ha-dev-assets-a3f9c1e2`. Le label ne sert qu'à **référencer** la ressource dans le code (`aws_s3_bucket.assets.arn`).

| Label | Quand l'utiliser |
|---|---|
| **`this`** | il n'y a **qu'un** objet de ce type dans le fichier (`aws_vpc.this`, `aws_lb.this`) |
| **`assets`** | le nom **décrit le rôle** et le fichier pourrait en contenir d'autres (`assets`, `backups`, `logs`) |

> **Le label annonce l'intention.** Ici : ce bucket stocke des **assets**, pas des sauvegardes ni des logs.

#### Pourquoi un `random_id`

```hcl
resource "random_id" "bucket_suffix" {
  byte_length = 4
}

resource "aws_s3_bucket" "assets" {
  bucket        = "${local.name_prefix}-assets-${random_id.bucket_suffix.hex}"
  force_destroy = var.s3_force_destroy
```

| Contrainte | Détail |
|---|---|
| **Les noms S3 sont uniques dans le MONDE** | tous comptes AWS, toutes régions confondus |
| Longueur | 3 à 63 caractères, minuscules, chiffres, `-` |

> **Sans suffixe**, `webapp-ha-dev-assets` serait déjà pris par quelqu'un — et l'`apply` échouerait avec `BucketAlreadyExists`.

`random_id` avec `byte_length = 4` produit **8 caractères hexadécimaux** :

```
webapp-ha-dev-assets-a3f9c1e2
```

| Propriété | Détail |
|---|---|
| **stable** | généré **une fois**, stocké dans le state, réutilisé à chaque `apply` |
| détruit avec le projet | un `destroy` + `apply` donne un **nouveau** nom |

> **La différence avec `uuid()`** (vue dans `efs.tf`) : `random_id` est une **ressource Terraform**, donc sa valeur **persiste**. `uuid()` serait recalculé à chaque plan.

> ⚠️ **La limite honnête :** si le state est perdu, le nom change → les URLs CloudFront changent. Une perte de state est donc aussi une perte de continuité des assets.

**`force_destroy`** (défaut `true`) : permet de supprimer le bucket **même s'il contient des objets**. Cohérent avec le choix « lab » du projet.

---

### 3. Les 4 verrous : rendre le bucket **totalement privé**

#### Verrou 1 — désactiver les ACL

```hcl
resource "aws_s3_bucket_ownership_controls" "assets" {
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}
```

> **`BucketOwnerEnforced` = les ACL sont DÉSACTIVÉES.** Le propriétaire du bucket possède tout, point.

| Mode | Comportement |
|---|---|
| `BucketOwnerEnforced` ✅ | ACL ignorées — **le mode moderne** |
| `ObjectWriter` | celui qui écrit possède l'objet |
| `BucketOwnerPreferred` | ACL prises en compte |

> **Pourquoi c'est essentiel :** 90 % des fuites S3 historiques viennent d'une **ACL publique** posée par erreur. En désactivant les ACL, cette erreur devient **impossible**.

#### Verrou 2 — le blocage d'accès public

```hcl
resource "aws_s3_bucket_public_access_block" "assets" {
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
```

| Option | Sens exact |
|---|---|
| `block_public_acls` | **refuse** un `PUT` qui pose une ACL publique |
| `ignore_public_acls` | **ignore** les ACL publiques déjà existantes |
| `block_public_policy` | **refuse** une policy qui accorde un accès public |
| `restrict_public_buckets` | **neutralise** l'accès public même si une policy existe |

> **La nuance à connaître :** deux paires.
> `block_*` = **empêche d'en créer**. `ignore_*` / `restrict_*` = **neutralise ce qui existe déjà**.
>
> Il faut **les quatre** : les deux premières agissent sur les ACL, les deux dernières sur les policies.

> **C'est la réponse à « votre bucket est-il privé ? »** : pas un verrou, **quatre**, à deux niveaux (ACL et policy).

---

### 4. Chiffrement, versioning, cycle de vie, CORS

#### Chiffrement au repos

```hcl
apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
```

| Aspect | Détail |
|---|---|
| Qui chiffre ? | S3, **avant** d'écrire sur le disque |
| Clé | `AES256` = clé managée S3 (SSE-S3) |
| Alternative | `aws:kms` (SSE-KMS) — traçable dans CloudTrail, mais coûte des appels KMS |

> **`AES256` suffit ici** : chiffrement systématique, sans coût supplémentaire ni limite de débit KMS.

#### Versioning : l'historique

```hcl
versioning_configuration { status = "Enabled" }
```

| Avantage | Risque |
|---|---|
| un `DELETE` ne détruit pas vraiment : on peut **restaurer** | chaque version **coûte** du stockage |
| protège d'un écrasement accidentel | les versions s'accumulent **sans limite** |

> **C'est pour ça que le lifecycle existe** (juste en dessous). Versioning **sans** nettoyage des versions = facture qui monte en silence.

#### Cycle de vie : une **règle**, pas une action

```hcl
resource "aws_s3_bucket_lifecycle_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id

  rule {
    id     = "cycle-froid-et-nettoyage"
    status = "Enabled"

    filter { prefix = "" }

    abort_incomplete_multipart_upload { days_after_initiation = 7 }

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    noncurrent_version_expiration { noncurrent_days = 30 }
  }
}
```

> **Un règlement intérieur, exécuté automatiquement par S3**, une fois par jour.

| Point | Détail |
|---|---|
| Qui exécute ? | **S3**, pas Terraform. Terraform ne fait que **déposer la règle**. |
| Quand ? | **une fois par jour**, en asynchrone (~00:00 UTC) |
| Effet à l'`apply` | **aucun** — un objet créé aujourd'hui ne bouge pas avant 30 jours |
| Durée de vie de la règle | tant que la ressource existe ; `terraform destroy` la supprime |

> **C'est la réponse à « que se passe-t-il à l'apply ? » :** **rien**. Le lifecycle est une **règle**, pas une **action**. Il faut du **temps** — c'est la première incompréhension des débutants.

##### L'anatomie d'une règle

| Champ | Obligatoire ? | Rôle |
|---|---|---|
| `id` | ✅ | nom **lisible**, unique dans le bucket (255 car. max) |
| `status` | ✅ | `Enabled` ou `Disabled` |
| **`filter`** | ✅ *(provider v4+)* | **à quels objets** la règle s'applique |
| les actions | au moins une | ce qu'on fait de ces objets |

> **`status = "Disabled"` est une bonne pratique d'exploitation** : on garde la règle écrite et documentée, mais inactive — au lieu de l'effacer.

##### `filter` : le piège de syntaxe

```hcl
filter { prefix = "" }
```

| Valeur | Cible |
|---|---|
| **`prefix = ""`** | **tous les objets** du bucket ✅ |
| `prefix = "logs/"` | seulement les objets sous `logs/` |
| `prefix = "uploads/2026/"` | un sous-arbre précis |

> **Pourquoi un bloc `filter` et pas un `prefix` direct dans `rule` ?** L'ancienne syntaxe (`prefix` au niveau de `rule`) est **dépréciée depuis le provider v4**. `filter` permet aussi de filtrer par **tags** et par **taille**.
>
> **Si un tutoriel montre `prefix` directement dans `rule`, il est daté.**

```hcl
filter { tag { key = "classe", value = "temporaire" } }
filter { object_size_greater_than = 1048576 }   # > 1 Mo
```

##### `abort_incomplete_multipart_upload` — **le plus important**

**Le mécanisme.** Au-delà de ~100 Mo, S3 impose (ou recommande) le **multipart upload** :

```
1. le client découpe le fichier en parties (5 Mo à 5 Go)
2. il envoie les parties EN PARALLÈLE
3. S3 les stocke temporairement
4. le client envoie "CompleteMultipartUpload"
5. S3 assemble et crée l'objet final
```

**Le problème : si l'étape 4 n'arrive jamais** (onglet fermé, coupure réseau, timeout, conteneur tué).

| Ce qui reste alors dans le bucket | Détail |
|---|---|
| les parties sont **stockées** | ✅ |
| elles sont **facturées** | ✅ au tarif Standard |
| elles **n'apparaissent pas** dans la console | ✅ ce ne sont pas des « objets » |
| `aws s3 ls` ne les montre pas | ✅ |
| la facture, **si** | ✅ |

> **C'est le coût invisible n°1 de S3.** Un upload de 5 Go qui échoue à 90 % laisse **4,5 Go facturés indéfiniment**, sans que rien ne l'affiche.

| Sans la règle | Avec la règle |
|---|---|
| les parties restent **pour toujours** | supprimées **7 jours** après leur initiation |
| facture qui monte en silence | nettoyage automatique |
| invisible dans la console | visible par `list-multipart-uploads` |

```powershell
aws s3api list-multipart-uploads --bucket webapp-ha-dev-assets-xxxxxxxx
```

> **Si cette commande renvoie des lignes, tu paies pour du vide.** C'est le type de vérification qui impressionne un jury.

> **Pourquoi 7 jours et pas 1 ?** Pour laisser le temps à un upload **lent mais légitime** de se terminer (connexion mobile, gros fichier). 1 jour risquerait de tuer un upload encore en cours.

##### `transition` — la classe de stockage

| Classe | Prix /Go-mois | Récupération | Usage |
|---|---|---|---|
| **Standard** | **0,023 $** | immédiate | données chaudes |
| **Standard-IA** ✅ | **0,0125 $** | immédiate | froid, mais consultable |
| Glacier Instant Retrieval | 0,004 $ | milliseconde | archive consultable |
| Glacier Flexible | 0,0036 $ | minutes/heures | archive rare |
| Deep Archive | 0,00099 $ | **12 heures** | archive légale |

> **Pourquoi pas Glacier ?** Les assets doivent rester servables **instantanément**. Glacier ajouterait des minutes de latence **et** des frais de restauration.

###### ⚠️ Piège 1 — c'est basé sur l'**ÂGE**, pas sur l'**ACCÈS**

> `days = 30` signifie **« 30 jours après la création de l'objet »**, et **non** « 30 jours sans y accéder ».

| Conséquence | Détail |
|---|---|
| un `logo.png` créé il y a 31 jours et consulté **chaque jour** | passe **quand même** en IA |
| chaque lecture en IA | génère des **frais de récupération** (~0,01 $/Go) |

###### ⚠️ Le piège à ne jamais confondre : **S3 ≠ EFS**

| | **S3 lifecycle `transition`** | **EFS `transition_to_ia`** |
|---|---|---|
| Déclencheur | **l'âge de l'objet** (depuis sa création) | **l'absence d'accès** (depuis la dernière lecture) |
| Un fichier lu **tous les jours** | ⚠️ **passe quand même en IA** après 30 j | reste en Standard |
| Un fichier jamais lu | passe en IA après 30 j | passe en IA après 30 j |
| Peut-on « rajeunir » un objet ? | ❌ non — seule une **réécriture** crée un objet neuf | ✅ oui — chaque lecture remet le compteur à zéro |

> **La phrase à retenir :** *« Le lifecycle S3 raisonne en **âge**, EFS raisonne en **inactivité**. »*
>
> **Conséquence directe :** un `logo.png` créé il y a 6 mois et servi 10 000 fois par jour **est** en Infrequent Access, et **chaque lecture** génère des frais de récupération. La transition n'est donc pertinente que sur des fichiers **gros et rarement lus**.
>
> **La seule exception :** `INTELLIGENT_TIERING` — une **classe de stockage**, pas une règle de cycle de vie — **observe** les accès et bascule automatiquement. C'est le seul mécanisme S3 qui s'adapte à l'usage réel.

###### ⚠️ Piège 2 — les petits objets sont surfacturés

> En Standard-IA, **chaque objet est facturé au minimum 128 Ko**, même s'il pèse 10 Ko.

**Exemple — 1 000 icônes de 10 Ko :**

| Classe | Taille facturée | Coût mensuel |
|---|---|---|
| Standard | 10 Mo réels | ~0,0002 $ |
| Standard-IA | 1 000 × 128 Ko = **128 Mo** | ~0,0016 $ |

> **L'IA est ici ~7× plus chère !** 128 Ko / 10 Ko = **12,8×** la taille réelle. Pour des milliers de petits fichiers, la transition est **contre-productive**.

###### ⚠️ Piège 3 — la durée minimale est de 30 jours

> Un objet supprimé avant 30 jours en IA est **facturé quand même** pour 30 jours.

###### Le verdict honnête sur notre règle

| Type d'assets | `transition` vers IA ? |
|---|---|
| grosses vidéos, PDF, archives rarement lus | ✅ **pertinent** |
| milliers de petites icônes / morceaux JS | ❌ **contre-productif** |

> **Notre bucket sert des assets web** — donc plutôt des **petits fichiers chauds**. La règle fonctionne, mais elle est surtout **démonstrative** : elle montre la maîtrise du lifecycle.
>
> **Le bon outil pour un accès imprévisible serait `INTELLIGENT_TIERING`**, qui **surveille l'accès** et bascule tout seul — en échange de **frais de surveillance par objet**, donc à éviter sur des millions de petits objets.
>
> **Le dire au jury, c'est montrer que tu connais la limite de ton choix**, pas que tu récites une règle.

##### `noncurrent_version_expiration` — la dette du versioning

| Terme | Définition |
|---|---|
| **version courante** (*current*) | la **dernière** version uploadée |
| **version non courante** (*noncurrent*) | **toutes les précédentes** |

**Le scénario, jour par jour :**

```
Jour 0   upload app.js v1  →  current = v1
Jour 1   upload app.js v2  →  current = v2,  noncurrent = v1   ← le compteur de v1 démarre
Jour 30  v1 est non courante depuis 29 jours  →  conservée
Jour 31  v1 est non courante depuis 30 jours  →  SUPPRIMÉE ✅
```

> **`noncurrent_days` compte à partir du moment où la version devient non courante**, pas depuis sa création.

| Sans `noncurrent_version_expiration` | Avec |
|---|---|
| chaque écrasement **conserve** l'ancienne version **pour toujours** | l'historique est purgé après 30 j |
| le bucket grossit **en silence** | la taille se stabilise |
| coût qui augmente à chaque déploiement | coût maîtrisé |

> **Exemple :** `app.js` de 500 Ko, redéployé **2 fois par jour**.
> Sans purge : 500 Ko × 2 × 365 = **365 Mo de versions mortes par an**, pour un seul fichier.
> Avec la règle : au maximum **30 jours d'historique** (≈ 30 Mo).

**La distinction à ne pas rater :**

| Action lifecycle | Ce qu'elle supprime | Présente ici ? |
|---|---|---|
| **`noncurrent_version_expiration`** | les **anciennes versions** seulement | ✅ **oui** |
| `expiration { days = X }` | la **version courante** (l'objet lui-même) | ❌ **non** |

> **C'est volontaire :** nos assets ne doivent **jamais** être supprimés automatiquement. On nettoie **l'historique**, pas le contenu.
>
> **Si le jury demande « pourquoi pas `expiration` ? »** → *« Parce que ce bucket est une source de vérité : une règle qui efface le contenu actif serait un risque, pas une optimisation. »*

**Le trou restant : les *delete markers*.** Dans un bucket versionné, un `DELETE` sans version ne supprime rien : S3 crée un **marqueur de suppression**.

| Point | Détail |
|---|---|
| Un delete marker est **lui-même une version** | il s'accumule |
| Il est **minuscule** mais compte comme objet | liste ralentie, coût marginal |
| `noncurrent_version_expiration` **ne le supprime pas** | il faut `expiration { expired_object_delete_marker = true }` |

> **C'est un manque assumé :** si les assets étaient souvent supprimés, les marqueurs s'accumuleraient. Ici on ne supprime jamais d'asset → impact nul. À citer comme **amélioration**, pas comme défaut.

##### Ce qui n'est **pas** dans la règle

| Absent | Conséquence | Faut-il l'ajouter ? |
|---|---|---|
| `expiration` | les objets ne sont jamais supprimés | ❌ **non** — voulu |
| `expired_object_delete_marker` | marqueurs qui s'accumulent | ⚠️ seulement si suppressions fréquentes |
| transition vers Glacier | pas d'archivage long terme | ❌ non — latence inacceptable |
| `INTELLIGENT_TIERING` | pas d'adaptation à l'accès réel | 💡 **la vraie alternative** |

##### Les commandes de vérification

```powershell
# La règle réellement appliquée par AWS
aws s3api get-bucket-lifecycle-configuration --bucket <nom-du-bucket>

# Les uploads interrompus qui coûtent de l'argent
aws s3api list-multipart-uploads --bucket <nom-du-bucket>

# Les classes de stockage réellement utilisées
aws s3api list-objects-v2 --bucket <nom-du-bucket> --query "Contents[].[Key,StorageClass]" --output table
```

> **La première est la plus utile en soutenance** : elle prouve que la règle est **appliquée côté AWS**, pas seulement écrite dans le code.

##### Phrases pour le jury

> « La configuration de cycle de vie est une règle exécutée **quotidiennement par S3**, pas par Terraform : elle ne supprime rien immédiatement, elle planifie. »

> « L'`abort_incomplete_multipart_upload` traite le coût invisible n°1 de S3 : les parties d'un upload interrompu restent facturées sans apparaître dans la console. Sept jours laissent le temps à un upload lent mais légitime de se terminer. »

> « Le `transition` est basé sur l'**âge** de l'objet, pas sur son **accès** — contrairement à EFS. Un fichier consulté tous les jours passera quand même en Infrequent Access après 30 jours. »

> « En Standard-IA, chaque objet est facturé au minimum 128 Ko : pour des milliers de petites icônes, la transition coûte **plus cher** que le Standard. Le bon outil pour un accès imprévisible serait Intelligent-Tiering. »

> « Le `noncurrent_version_expiration` est la contrepartie obligatoire du versioning : sans lui, chaque écrasement conserve l'ancienne version indéfiniment et la facture croît en silence. »

#### CORS : les uploads depuis le navigateur

```hcl
cors_rule {
  allowed_headers = ["*"]
  allowed_methods = ["GET", "HEAD", "PUT", "POST"]
  allowed_origins = var.s3_cors_allowed_origins   # défaut : ["*"]
  expose_headers  = ["ETag"]
  max_age_seconds = 3000
}
```

> **CORS** (*Cross-Origin Resource Sharing*) = la **liste des sites** autorisés à faire des requêtes vers ce bucket depuis un navigateur.

| Élément | Rôle |
|---|---|
| `PUT` / `POST` | upload **direct** du navigateur vers S3 (URL présignée) |
| `expose_headers = ["ETag"]` | le navigateur peut lire l'ETag (identifiant de l'objet) |
| `max_age_seconds = 3000` | le navigateur **mémorise** la réponse preflight 50 min |

> ⚠️ **Le défaut `["*"]` est permissif.** En production, on restreint aux domaines réels :
> `["https://mon-site.fr", "https://www.mon-site.fr"]`.
>
> Pourquoi c'est « acceptable » ici : un upload n'est possible qu'avec une **URL présignée** valide, qui porte déjà l'autorisation. Le CORS `*` n'ouvre donc pas le bucket — mais il laisse **tout site** initier une requête. À durcir en prod, et à assumer si le jury pose la question.

---

### 5. L'OAC : le cœur du fichier

#### Le problème

Tu veux que **CloudFront** lise le bucket, mais que **personne d'autre** ne puisse le lire.

| Mauvaise solution | Pourquoi c'est grave |
|---|---|
| rendre le bucket **public** | n'importe qui lit les objets, sans passer par le CDN |
| autoriser le bucket à `*` | idem, et souvent signalé par les scanners de sécurité |

#### La solution : une signature, pas une IP

```hcl
resource "aws_cloudfront_origin_access_control" "this" {
  count = var.enable_cloudfront ? 1 : 0

  name                              = "${local.name_prefix}-oac"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}
```

| Champ | Valeur | Sens |
|---|---|---|
| `origin_type = "s3"` | l'origine est un bucket S3 | — |
| **`signing_behavior = "always"`** | **toujours** signer | jamais de requête anonyme vers l'origine |
| **`signing_protocol = "sigv4"`** | signature AWS v4 | seul protocole supporté |

> **Analogie :** CloudFront ne montre pas un **mot de passe**, il présente une **signature** que seul AWS peut vérifier. Chaque requête vers le bucket est **signée cryptographiquement**.

#### OAI vs OAC : le tableau qui fait la différence

| Critère | **OAI** (ancien) | **OAC** (moderne) ✅ |
|---|---|---|
| Mécanisme | identité « utilisateur canonique » | **signature SigV4** |
| Authentification | un ID dans la policy | signature cryptographique |
| Méthodes | **lecture seule** | GET/HEAD **+ PUT/POST/DELETE** |
| SSE-KMS | ❌ problèmes | ✅ supporté |
| Statut AWS | legacy | **recommandé** |

> **Les tutoriels qui utilisent encore OAI sont datés.** OAC est le remplaçant officiel — le dire au jury montre une veille à jour.

#### La policy du bucket : la consigne sur la porte

```hcl
policy = jsonencode({
  Statement = [{
    Principal = { Service = "cloudfront.amazonaws.com" }
    Action    = "s3:GetObject"
    Resource  = "${aws_s3_bucket.assets.arn}/*"
    Condition = {
      StringEquals = {
        "AWS:SourceArn" = aws_cloudfront_distribution.this[0].arn
      }
    }
  }]
})
```

| Élément | Sens |
|---|---|
| `Principal = Service cloudfront.amazonaws.com` | « le service CloudFront » |
| `Action = s3:GetObject` | **lecture seule** (pas d'écriture, pas de liste) |
| `Resource = arn/*` | les **objets** (le `/*` est obligatoire) |
| **`Condition AWS:SourceArn = <MA distribution>`** | ⚠️ **la ligne la plus importante** |

#### Pourquoi `AWS:SourceArn` est **indispensable**

> **Sans la condition, le bucket est lisible par N'IMPORTE QUELLE distribution CloudFront de N'IMPORTE QUEL compte AWS.**

**Le nom du problème : le *confused deputy* (adjoint confus).**

```
Le bucket fait confiance au SERVICE CloudFront.
                                    ↑
              pas à TA distribution en particulier.

Sans SourceArn :
  attacker (autre compte) crée sa propre distribution CloudFront
  → sa distribution signe avec OAC
  → le service CloudFront est bien le principal autorisé
  → TON bucket lui donne les objets 💀
```

| Avec `SourceArn` | Sans `SourceArn` |
|---|---|
| seule **ta** distribution peut lire | **toutes** les distributions peuvent lire |
| ✅ correct | ❌ fuite silencieuse |

> **C'est LA différence entre une configuration correcte et une configuration « qui marche ».** Le bucket reste privé dans les deux cas — mais dans le second, il est privé **des bonnes personnes seulement**.

> **À dire au jury :** *« La condition `AWS:SourceArn` restreint l'autorisation à cette distribution précise. Sans elle, le principal étant un service global, n'importe quelle distribution CloudFront pourrait lire le bucket : c'est l'attaque du député confus. »*

---

### 6. La distribution

```hcl
enabled             = true
is_ipv6_enabled     = true
default_root_object = "index.html"
price_class         = var.cloudfront_price_class     # PriceClass_100
```

| Champ | Effet |
|---|---|
| `default_root_object` | une requête sur `/` renvoie `index.html` |
| `price_class = PriceClass_100` | uniquement les **points de présence Amérique du Nord + Europe** |

> **`PriceClass_100` = la moins chère.** Compromis : un utilisateur en Asie est servi depuis l'Europe → **latence plus élevée**.
> `PriceClass_All` couvre le monde, mais coûte plus cher. Choix assumé pour un projet européen.

#### L'origine : `bucket_regional_domain_name`, pas `bucket_domain_name`

```hcl
domain_name = aws_s3_bucket.assets.bucket_regional_domain_name
```

| Attribut | Valeur | Problème |
|---|---|---|
| `bucket_domain_name` | `bucket.s3.amazonaws.com` | renvoie un **307** vers la région |
| **`bucket_regional_domain_name`** ✅ | `bucket.s3.us-east-1.amazonaws.com` | **direct**, pas de redirection |

> **La redirection casse la signature SigV4** et ajoute de la latence. Toujours utiliser l'endpoint **régional**.

#### L'`origin_id` : une étiquette, pas un identifiant

```hcl
origin_id          = "s3-assets"
target_origin_id   = "s3-assets"
```

> C'est un **nom logique interne à la distribution**. Il sert à **relier** le comportement de cache à son origine. Avec plusieurs origines, chaque `origin_id` doit être **unique** et **identique** des deux côtés.

#### Le comportement de cache

| Champ | Valeur | Effet |
|---|---|---|
| `viewer_protocol_policy` | `redirect-to-https` | un visiteur en HTTP reçoit un **301** vers HTTPS |
| `allowed_methods` | `GET, HEAD, OPTIONS` | **lecture seule** (`OPTIONS` = preflight CORS) |
| `cached_methods` | `GET, HEAD` | seules ces méthodes sont mises en cache |
| `compress` | `true` | **gzip/brotli** automatique |
| `cache_policy_id` | `Managed-CachingOptimized` | TTL par défaut **86 400 s (24 h)** |

> **`redirect-to-https` est meilleur que notre redirect ALB**, parce que CloudFront possède **déjà** un certificat TLS valide (`*.cloudfront.net`). Le HTTP n'est jamais servi.

> **`compress = true`** : un fichier JS de 500 Ko part en ~120 Ko. **Gain immédiat**, une ligne.

> **`CachingOptimized`** ne transmet **ni cookies, ni query string, ni en-têtes** à l'origine. C'est ce qui maximise le taux de cache — et c'est parfait pour des assets statiques.
> **En contrepartie :** impossible de servir du contenu personnalisé. C'est un cache **pour tous**.

#### Le certificat

```hcl
viewer_certificate {
  cloudfront_default_certificate = true
}
```

> CloudFront fournit **gratuitement** un certificat pour `dxxxxx.cloudfront.net`. Pas de domaine personnalisé — ce qui est **suffisant ici** : le CDN ne sert que des assets, l'application passe par l'ALB.
>
> **Pour un domaine custom**, il faudrait un certificat ACM **en us-east-1** (contrainte propre à CloudFront) + `aliases`.

#### `wait_for_deployment = false`

| Valeur | Comportement |
|---|---|
| `true` | Terraform attend la **propagation mondiale** : **15 à 25 minutes** |
| **`false`** ✅ | Terraform rend la main **dès la création** |

> **Le compromis honnête :** l'`apply` est rapide, mais l'URL CloudFront peut renvoyer **403 pendant plusieurs minutes** après le `apply`. C'est un choix de confort pour les itérations — **en CI/CD, on mettrait `true`**.

---

### 7. Les liens avec les autres fichiers

| Ce fichier utilise… | …défini dans |
|---|---|
| `local.name_prefix`, `local.common_tags` | `locals.tf` |
| `var.enable_cloudfront`, `cloudfront_price_class`, `s3_force_destroy`, `s3_cors_allowed_origins` | `variables.tf` |

| Ce fichier est utilisé par… | Comment |
|---|---|
| `compute.tf` (l. 45, 51) | l'**IAM** autorise `s3:ListBucket` et les objets |
| `compute.tf` (l. 138-139) | `s3_bucket` et `cloudfront_domain` passés au **template** |
| `outputs.tf` (l. 33, 38) | expose le domaine CDN et le nom du bucket |

> **Nuance importante :** l'instance a des droits IAM **directs** sur S3 (`PutObject`, `DeleteObject`). Elle n'écrit **pas** via CloudFront. CloudFront est un **chemin de lecture** pour les utilisateurs, pas pour les serveurs.

```text
ÉCRITURE :  utilisateur ──(URL présignée)──▶ S3
LECTURE  :  utilisateur ──▶ CloudFront ──(OAC signé)──▶ S3
SERVEUR  :  instance ──(rôle IAM)──▶ S3
```

---

### 8. Les limites à assumer

| Limite | Conséquence | Solution en prod |
|---|---|---|
| **Pas d'invalidation** | un fichier remplacé garde son ancienne version **jusqu'à 24 h** | noms versionnés (`app.a3f9.js`) ou `aws_cloudfront_invalidation` |
| **`wait_for_deployment = false`** | 403 possibles quelques minutes après l'`apply` | passer à `true` en CI |
| **CORS `["*"]`** | tout site peut initier une requête | restreindre aux domaines réels |
| **`PriceClass_100`** | latence élevée hors Europe/Amérique du Nord | `PriceClass_All` |
| **Pas de domaine custom** | URL technique `dxxx.cloudfront.net` | ACM us-east-1 + `aliases` + Route 53 |

> **Le plus important est le premier.** Un déploiement qui remplace `app.js` **sans changer son nom** ne sera **pas** visible avant l'expiration du cache. C'est l'erreur n°1 des débutants sur CloudFront.

---

### 9. Coûts

| Poste | Tarif | Notre volume |
|---|---|---|
| S3 Standard | 0,023 $/Go-mois | quelques Mo → **~0** |
| S3 → `STANDARD_IA` | 0,0125 $/Go-mois après 30 j | idem |
| CloudFront | **1 To/mois gratuit la 1re année**, puis ~0,085 $/Go | **~0** |
| Requêtes CloudFront | ~0,0075 $/10 000 | négligeable |

> **Ce fichier est quasiment gratuit** en usage de démo. Ce sont les NAT gateways et l'ALB qui coûtent.

---

### 10. Questions pièges

| Question | Réponse |
|---|---|
| « Le bucket est-il public ? » | **Non.** 4 verrous + ACL désactivées + aucun accès anonyme. |
| « Comment CloudFront lit-il un bucket privé ? » | **OAC** : signature SigV4 + policy restreinte par `AWS:SourceArn`. |
| « Pourquoi pas une OAI ? » | Legacy, lecture seule, incompatible SSE-KMS. OAC est le remplaçant. |
| « Que se passe-t-il si je supprime la distribution ? » | La policy reste mais ne correspond plus à aucune distribution → accès refusé, bucket toujours privé. |
| « Où sont les fichiers ? » | Dans S3. CloudFront ne stocke que des **copies temporaires** (cache). |
| « Peut-on écrire via CloudFront ? » | **Non** ici : `allowed_methods` est en lecture seule. |
| « Le versioning ne fait-il pas exploser la facture ? » | Sans `noncurrent_version_expiration`, **oui**. C'est pour ça qu'il est là. |

---

### 11. Phrases pour le jury

> « Le bucket est privé sur quatre plans : les ACL sont désactivées, les ACL publiques sont bloquées et ignorées, les policies publiques sont refusées et l'accès public est restreint. Aucun objet n'est accessible anonymement. »

> « CloudFront accède au bucket via un Origin Access Control : chaque requête vers l'origine est signée en SigV4, et la policy n'autorise que cette distribution précise grâce à la condition `AWS:SourceArn`. »

> « Sans cette condition, le principal étant le service CloudFront global, n'importe quelle distribution d'un autre compte pourrait lire le bucket : c'est l'attaque du député confus. »

> « Le lifecycle traite trois problèmes invisibles : les uploads multipart interrompus, qui sont facturés sans apparaître dans la console ; le passage en Infrequent Access après 30 jours ; et l'expiration des anciennes versions, sans quoi le versioning ferait croître la facture indéfiniment. »

> « CloudFront est configuré en `redirect-to-https` avec son certificat par défaut : le HTTP n'est jamais servi, et le bucket n'est jamais exposé. »

> « La limite connue est l'absence d'invalidation : un fichier remplacé sans changer de nom reste servi par le cache jusqu'à 24 heures. En production, on utilise des noms versionnés. »

---

### 12. Récapitulatif en une image

> **S3** = un **entrepôt** fermé à clé, dont personne ne connaît l'adresse.
> **Les 4 verrous** = quatre serrures différentes sur la porte.
> **CloudFront** = un **réseau de livreurs** partout dans le monde.
> **L'OAC** = un **badge signé** que seul AWS sait vérifier.
> **`AWS:SourceArn`** = « seul **CE** livreur-là, pas les livreurs des autres entreprises ».
> **Le lifecycle** = le **service de nettoyage** qui vide les cartons oubliés.

---

## Annexe H — `monitoring.tf` : les capteurs et la sonnette

### Le rôle du fichier

**5 ressources par défaut, 7 au maximum.**

| Ressource | Rôle | Toujours ? |
|---|---|---|
| `aws_sns_topic.alerts` | le **haut-parleur** | si `alarm_email != ""` |
| `aws_sns_topic_subscription.email` | l'abonnement e-mail | si `alarm_email != ""` |
| `aws_cloudwatch_metric_alarm.alb_5xx` | erreurs générées **par l'ALB** | ✅ |
| `aws_cloudwatch_metric_alarm.unhealthy_hosts` | au moins une cible **malsaine** | ✅ |
| `aws_cloudwatch_metric_alarm.target_response_time` | latence **p90** des cibles | ✅ |
| `aws_cloudwatch_metric_alarm.asg_cpu` | **CPU moyen** de l'ASG | ✅ |
| `aws_cloudwatch_dashboard.this` | **le tableau de bord** | ✅ |

> **Défaut : `alarm_email = ""`** → **5 ressources** seulement. Sans e-mail, une alarme ne prévient personne — mais elle reste **visible dans la console** et **utilisable par le dashboard**.
>
> **Les VPC Flow Logs ont été volontairement retirés du code** (section 7) : coût au Go ingéré, aucune alarme associée.

---

### 1. L'analogie

| Élément | Image |
|---|---|
| **métrique** | un **capteur** (thermomètre, compteur de vitesse) |
| **alarme** | le **seuil** réglé sur le thermomètre |
| **`alarm_actions`** | le **fil** qui relie le thermomètre à la sonnette |
| **SNS** | le **haut-parleur** qui prévient tout le monde |
| **dashboard** | le **tableau de bord** de la voiture |
| **Flow Logs** | le **carnet du portier** — *non utilisés ici, voir § 7* |

> **Ce fichier fait trois métiers différents :**
> **mesurer** (les métriques), **alerter** (les alarmes + SNS), **raconter** (le dashboard).
> C'est le fichier qui répond à la question : *« comment savez-vous que votre haute disponibilité fonctionne ? »*

---

### 2. L'anatomie d'une alarme

Les 4 alarmes partagent **exactement** la même structure, seuls 5 champs changent.

```hcl
resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "${local.name_prefix}-alb-5xx"
  alarm_description   = "Trop de réponses 5XX renvoyées par l'ALB"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "HTTPCode_ELB_5XX_Count"
  namespace           = "AWS/ApplicationELB"
  period              = 60
  statistic           = "Sum"
  threshold           = 10
  treat_missing_data  = "notBreaching"
  dimensions          = { LoadBalancer = aws_lb.this.arn_suffix }
  alarm_actions       = aws_sns_topic.alerts[*].arn
}
```

| Champ | Sens | Notre valeur |
|---|---|---|
| `namespace` + `metric_name` | **quelle** métrique | `AWS/ApplicationELB` · `HTTPCode_ELB_5XX_Count` |
| `dimensions` | **quel objet** mesurer | cet ALB précis |
| `period` | **fenêtre** d'agrégation, en secondes | `60` = 1 minute |
| `statistic` ou `extended_statistic` | **comment** agréger dans la fenêtre | `Sum`, `Average`, `Maximum`, ou `p90` |
| `comparison_operator` | le **sens** de la comparaison | `GreaterThanThreshold` |
| `threshold` | le **seuil** | `10`, `0`, `2`, `80` |
| `evaluation_periods` | **combien de fenêtres consécutives** doivent dépasser | `2` ou `3` |
| `treat_missing_data` | quoi faire quand **aucune donnée** | `notBreaching` |
| `alarm_actions` | **qui prévenir** | toutes les cibles SNS existantes |

> **`period` × `evaluation_periods` = le délai de réaction.**
> `60 s × 2 = 2 minutes`. Une alarme ne dit **jamais** « tout de suite » : elle dit « depuis N minutes ».
> **Plus le seuil est nerveux, plus il faut de périodes** — sinon la moindre micro-pointe réveille quelqu'un.

---

### 3. Les 4 alarmes, une par une

#### 3.1 `alb_5xx` — « l'ALB n'arrive plus à servir »

| Champ | Valeur | Pourquoi |
|---|---|---|
| métrique | `HTTPCode_ELB_5XX_Count` | 5xx **générés par l'ALB lui-même** |
| `statistic` | `Sum` | on compte des **erreurs**, pas une moyenne |
| seuil | `10` en 1 min, **2 périodes** | 10 erreurs/min pendant 2 min |
| dimension | `LoadBalancer` seul | la métrique est **par ALB** |

> **`ELB_5XX` ≠ `Target_5XX`.** C'est la distinction que le jury adore.

| Métrique | Qui produit l'erreur ? | Exemple |
|---|---|---|
| **`HTTPCode_ELB_5XX_Count`** | **l'ALB** | `503` : aucune cible saine, `504` : la cible ne répond pas |
| `HTTPCode_Target_5XX_Count` | **l'application** | `500` : exception dans le conteneur |

> ⚠️ **Notre trou assumé :** on surveille les erreurs de l'**ALB**, pas celles de l'**application**. Un bug qui renvoie 500 sur toutes les pages **ne déclenchera pas** cette alarme (il fera monter `Target_5XX`, qu'on ne surveille pas).
> **L'amélioration tient en 12 lignes** : un second `aws_cloudwatch_metric_alarm` sur `HTTPCode_Target_5XX_Count`. À citer comme **piste**, c'est honnête et ça montre qu'on a compris la différence.

#### 3.2 `unhealthy_hosts` — « une machine est tombée »

| Champ | Valeur | Pourquoi |
|---|---|---|
| métrique | `UnhealthyHostCount` | cibles qui échouent au health check |
| `statistic` | **`Maximum`** | ⚠️ le choix décisif |
| seuil | `0` | **la moindre cible malsaine suffit** |
| `evaluation_periods` | `2` | éviter le faux positif d'un redémarrage |

> **Pourquoi `Maximum` et pas `Average` ?** Avec 6 instances, **1** malsaine donne une moyenne de `0,17` — donc **au-dessus de 0**, mais fragile. `Maximum` garantit que **1 = 1**, quel que soit le nombre d'instances.
>
> **C'est l'alarme la plus importante du fichier** : elle est le **détecteur de panne** de la haute disponibilité. Si elle ne sonne jamais, soit tout va bien, soit elle est mal configurée.

> ⚠️ **Subtilité :** `UnhealthyHostCount` **existe** même à 0. Donc `treat_missing_data = notBreaching` ne masque rien ici. C'est pour la métrique `alb_5xx` que ce réglage compte (voir § 5).

#### 3.3 `target_response_time` — « c'est lent »

| Champ | Valeur | Pourquoi |
|---|---|---|
| métrique | `TargetResponseTime` | temps **cible** → réponse |
| `extended_statistic` | **`p90`** | ⚠️ pas `Average` |
| seuil | `2` secondes | perceptible par un humain |
| `evaluation_periods` | `3` | 3 minutes : la latence est **bruitée** |
| dimensions | `LoadBalancer` **+ `TargetGroup`** | la métrique est **par target group** |

> **Pourquoi `p90` ?** La **moyenne ment**. 95 requêtes à 50 ms et 5 requêtes à 10 s donnent une moyenne de ~550 ms « acceptable » — alors que **5 utilisateurs** ont attendu 10 secondes. Le **p90** dit : « 10 % des requêtes dépassent 2 s ». C'est ça, la vraie expérience utilisateur.
>
> **Ce que `TargetResponseTime` inclut :** le temps entre l'arrivée de la requête à l'ALB et la réception de la réponse de la cible.
> **Ce qu'il n'inclut pas :** le temps réseau **client → ALB**, ni le rendu dans le navigateur.

#### 3.4 `asg_cpu` — « le groupe chauffe »

| Champ | Valeur | Pourquoi |
|---|---|---|
| métrique | `CPUUtilization` | CPU **moyen** du groupe |
| `namespace` | `AWS/EC2` | ⚠️ pas un namespace « ASG » |
| dimension | **`AutoScalingGroupName`** | agrège **toutes** les instances du groupe |
| `statistic` | `Average` | une moyenne a du sens pour un taux |
| seuil | `80 %` en 2 min | marge avant saturation |

> ⚠️ **Le piège à ne pas confondre : cette alarme n'est PAS le scaling.**
>
> | Objet | Rôle | Seuil |
> |---|---|---|
> | `aws_cloudwatch_metric_alarm.asg_cpu` (ici) | **prévenir un humain** | **80 %** |
> | `aws_autoscaling_policy.cpu` (`compute.tf`) | **ajouter des machines** | **60 %** |
>
> Le scaling est un **Target Tracking** : AWS crée **ses propres alarmes internes** et agit. Notre alarme à 80 % est une **notification**, pas une action.
>
> **Les deux seuils sont volontairement différents :** on scale à 60 % (**avant** la douleur), on alerte à 80 % (**si le scaling n'a pas suffi**). Un seul chiffre pour les deux serait une erreur de conception.

---

### 4. Les choix de champs qui font la différence

#### `evaluation_periods` vs `datapoints_to_alarm`

| Champ | Sens |
|---|---|
| `evaluation_periods` | nombre de fenêtres **évaluées** |
| `datapoints_to_alarm` | nombre de fenêtres qui doivent être **en breach** parmi elles |

> Nous n'utilisons **pas** `datapoints_to_alarm` : le défaut est alors `evaluation_periods`, donc **toutes** les fenêtres doivent être en breach. C'est le réglage le plus strict — et le plus lisible.
>
> **Variante utile :** `evaluation_periods = 5` + `datapoints_to_alarm = 3` = « 3 minutes en breach sur les 5 dernières ». Plus tolérant au bruit, sans perdre en réactivité.

#### `treat_missing_data` : le réglage le plus sournois

| Valeur | Si aucune donnée |
|---|---|
| **`notBreaching`** ✅ | considéré comme **OK** — l'alarme reste au calme |
| `breaching` | considéré comme **en panne** — l'alarme sonne |
| `ignore` | l'alarme **garde son état** précédent |
| `missing` | état `INSUFFICIENT_DATA` |

> **Pourquoi `notBreaching` ici ?** Parce que **l'absence de données n'est pas une panne** dans notre cas : la nuit, sans trafic, `HTTPCode_ELB_5XX_Count` ne publie rien. Avec `breaching`, on serait réveillé **toutes les nuits**.
>
> ⚠️ **Le risque assumé :** une instance **morte** cesse aussi de publier. `notBreaching` peut donc **masquer** une panne totale. Le filet de sécurité, c'est **`unhealthy_hosts`** : cette métrique-là est publiée par l'ALB, pas par l'instance — elle continue d'exister même si toutes les instances sont mortes.
>
> **C'est un raisonnement à exposer au jury :** *« Le choix de `notBreaching` n'est sûr que parce qu'une autre alarme couvre le cas où plus rien ne publie. »*

#### `alarm_actions = aws_sns_topic.alerts[*].arn` : le *splat*

```hcl
alarm_actions = aws_sns_topic.alerts[*].arn
```

| Situation | Résultat |
|---|---|
| `alarm_email = "x@y.fr"` | `["arn:aws:sns:..."]` → l'alarme **notifie** |
| `alarm_email = ""` (défaut) | `[]` → l'alarme **existe mais ne notifie personne** |

> **Pourquoi pas `aws_sns_topic.alerts[0].arn` ?** Parce que si `count = 0`, l'index `[0]` **n'existe pas** → `terraform plan` échoue avec *« index out of range »*.
> Le **`[*]`** (splat) dit : « prends tous les éléments, **ou une liste vide** s'il n'y en a aucun ». C'est **la** syntaxe pour référencer une ressource à `count` optionnel.
>
> **Conséquence honnête :** par défaut, les 4 alarmes sont **muettes**. Elles restent visibles en rouge dans la console et sur le dashboard — mais personne ne reçoit d'e-mail. Il faut renseigner `alarm_email`.

---

### 5. SNS : le haut-parleur et son piège

```hcl
resource "aws_sns_topic" "alerts" {
  count = var.alarm_email != "" ? 1 : 0
  name  = "${local.name_prefix}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts[0].arn
  protocol  = "email"
  endpoint  = var.alarm_email
}
```

> **SNS** (*Simple Notification Service*) = un **haut-parleur** : on publie **un** message, il le diffuse à **tous** les abonnés (e-mail, SMS, Lambda, SQS, webhook…).

⚠️ **Le piège n°1 de tout le projet : l'abonnement e-mail doit être CONFIRMÉ.**

```
1. terraform apply
2. AWS envoie un e-mail « AWS Notification - Subscription Confirmation »
3. tant que personne ne clique sur « Confirm subscription » :
      → l'abonnement reste "PendingConfirmation"
      → AUCUNE alerte n'arrive
4. après ~3 jours sans confirmation : l'abonnement est SUPPRIMÉ par AWS
```

> **C'est la cause n°1 des « mes alarmes ne marchent pas ».** La démo à faire devant le jury : **provoquer** une alarme et **montrer l'e-mail**.

⚠️ **Deuxième limite : l'e-mail n'est pas un canal d'astreinte.** Pas de garantie de livraison, pas d'escalade, pas d'accusé de réception, et il atterrit dans les spams. En production : **SNS → Lambda → PagerDuty / Slack / Opsgenie**.

> **Et il manque `ok_actions`.** On est prévenu quand **ça tombe**, jamais quand **ça revient**. Une ligne à ajouter :
> `ok_actions = aws_sns_topic.alerts[*].arn`.
> **Sans elle, on ne sait pas si l'incident est terminé** — sauf en regardant la console.

---

### 6. Le dashboard

```hcl
resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = "${local.name_prefix}-dashboard"
  dashboard_body = jsonencode({ widgets = [ ... ] })
}
```

> **`jsonencode`** transforme un objet HCL en **chaîne JSON** — parce que l'API AWS attend du JSON, pas du HCL. Terraform ne valide **pas** la structure : une faute de frappe n'apparaît **que** dans la console.

#### La grille

| Propriété | Sens |
|---|---|
| `x`, `y` | position, en **colonnes** (0-23) et **rangées** |
| `width`, `height` | taille, en unités de grille |
| `type = "metric"` | un graphique de métriques |

```
x=0  ┌────────── 12 ──────────┐ x=12 ┌────────── 12 ──────────┐
y=0  │ ALB : requêtes + 5XX   │      │ ALB : saines/malsaines │
y=6  │ ASG : CPU moyenne      │      │ EFS : IO et latence    │
     └────────────────────────┘      └────────────────────────┘
```

> La grille fait **24 colonnes** : deux widgets de `width = 12` occupent toute la largeur. C'est un **`2 × 2`**.

#### Le format d'une métrique

```hcl
["AWS/ApplicationELB", "RequestCount", "LoadBalancer", aws_lb.this.arn_suffix, { stat = "Sum" }]
  └── namespace ────┘  └─ métrique ─┘  └─ dimension ─┘  └── valeur ──┘  └ options ┘
```

| Élément | Rôle |
|---|---|
| `AWS/ApplicationELB` | le namespace |
| `RequestCount` | la métrique |
| `LoadBalancer` + ARN | **la dimension** (toujours par paires nom/valeur) |
| `{ stat = "Sum" }` | l'agrégation ; sans ça, `Average` par défaut |

> **Les 4 panneaux répondent à 4 questions :**
> 1. **Combien de trafic, combien d'erreurs ?** → `RequestCount` + `HTTPCode_ELB_5XX_Count`
> 2. **Combien de machines saines ?** → `HealthyHostCount` + `UnhealthyHostCount`
> 3. **Le groupe sature-t-il ?** → `CPUUtilization`
> 4. **Le stockage partagé suit-il ?** → `TotalIOBytes` + **`PercentIOLimit`**

> **`PercentIOLimit`** est la métrique la plus intéressante : elle mesure le **pourcentage des crédits d'I/O consommés**. À 100 %, EFS **étrangle** et toutes les instances ralentissent **en même temps** — c'est le point de défaillance partagé du projet.

> **Ce dashboard ne prévient de rien.** Il est **passif** : il faut le regarder. Les alarmes sont actives, le dashboard est **narratif** — c'est un outil de **soutenance**, pas d'astreinte.

---

### 7. Le choix de **ne pas** avoir de Flow Logs

> Le fichier contient volontairement un **commentaire** à la place du code :
> c'est une **absence décidée**, pas un oubli.

```hcl
# -----------------------------------------------------------------------------
# VPC Flow Logs : volontairement absents de ce projet.
# Coût ≈ 0,50 $/Go ingéré pour un flux de métadonnées très bavard, sans alarme
# associée : le rapport valeur/prix est le plus mauvais du projet.
# -----------------------------------------------------------------------------
```

#### Ce qu'un Flow Log est

Un **journal produit par le VPC** : pour **chaque flux réseau**, une ligne.

| Enregistré | Exemple |
|---|---|
| IP source / destination | `10.0.1.15` → `10.0.2.44` |
| ports source / destination | `51234` → `2049` |
| protocole | `6` (TCP) |
| paquets / octets | `12` / `1440` |
| action | **`ACCEPT`** ou **`REJECT`** |
| `log-status` | `OK`, `NODATA`, `SKIPDATA` |

> ⚠️ **Aucun contenu.** Ni URL, ni en-tête HTTP, ni corps de requête, ni mot de passe. C'est un **carnet de portier** : il note **qui est entré**, pas **ce qu'il a dit**.
>
> **Il ne capture pas non plus** le trafic vers `169.254.169.254` (IMDS), le DNS Amazon, ni le DHCP. Donc « ALL » **≠** « absolument tout ».

#### Pourquoi les avoir exclus

| Argument | Détail |
|---|---|
| **Coût au volume** | ≈ **0,50 $/Go ingéré**, plus le stockage. C'est le **seul** poste de `monitoring.tf` réellement facturé à l'usage. |
| **Volume imprévisible** | un VPC actif produit **des gigaoctets par jour** ; la facture dépend du trafic, donc **elle n'est pas maîtrisable à l'avance**. |
| **Aucune alarme associée** | on paierait pour **stocker** des lignes que personne ne lit. Sans requête Logs Insights, la valeur est nulle. |
| **Cinq ressources de plomberie** | log group + rôle + policy + data source + flow log, pour **zéro** fonctionnalité visible en démo. |

> **La règle qui a guidé le choix :** *un composant qui coûte de l'argent sans rien prouver ni alerter n'a pas sa place dans un projet de démonstration.*
>
> **À l'inverse**, les 4 alarmes et le dashboard ne coûtent **rien** et **produisent la preuve**. C'est toute la différence.

#### Ce qu'on perd, honnêtement

| Perdu | Impact |
|---|---|
| Prouver **empiriquement** qu'un Security Group bloque | on le prouve autrement : `curl` refusé, `nmap` filtré, ou console VPC |
| **Diagnostic** fin d'un flux (qui parle à qui, quel port) | les logs applicatifs et les métriques ALB couvrent l'essentiel |
| Détection de **scan de ports** | c'est un sujet **sécurité**, pas haute disponibilité |

> **La réponse au jury, si la question tombe :**
> *« Les Flow Logs coûtent 0,50 $/Go ingéré, sans alarme associée et sans fonctionnalité visible dans le projet. J'ai préféré investir dans des alarmes gratuites qui prouvent la haute disponibilité. Si le besoin était un audit réseau, je les activerais avec `traffic_type = "REJECT"` — le moins volumineux et le plus utile en sécurité — et une rétention courte. »*
>
> **C'est une réponse de concepteur** : on ne dit pas « je n'ai pas eu le temps », on dit **« voici le calcul et voici la condition qui me ferait changer d'avis »**.

#### Si un jour il fallait les activer

La forme correcte, en 5 ressources : `aws_cloudwatch_log_group` (avec `retention_in_days`), `aws_iam_role` + `aws_iam_role_policy` (droit d'écrire dans les logs), `aws_flow_log`. Le service `vpc-flow-logs.amazonaws.com` **assume** le rôle — même logique que l'OAC : un service externe, une autorisation **explicite**, une confiance **nominative**.

> **Le piège à connaître** : `traffic_type = "ALL"` est le plus cher. `REJECT` seul suffit à détecter un scan de port, avec un volume **dix fois moindre**.

---

### 8. Les liens avec les autres fichiers

| Ce fichier utilise… | …défini dans |
|---|---|
| `local.name_prefix`, `local.common_tags` | `locals.tf` |
| `var.alarm_email` | `variables.tf` |
| `aws_lb.this.arn_suffix`, `aws_lb_target_group.app.arn_suffix` | `alb.tf` |
| `aws_autoscaling_group.app.name` | `compute.tf` |
| `aws_efs_file_system.this.id` | `efs.tf` |

| Ce fichier est utilisé par… | Comment |
|---|---|
| `outputs.tf` (l. 81-83) | l'**URL** du dashboard, prête à cliquer |
| `compute.tf` (l. 29-31) | `CloudWatchAgentServerPolicy` autorise l'agent à publier |
| `user_data` (l. 76-105) | l'**agent** publie mémoire et disque |

> **Le point le plus important, et le plus piégeux : l'agent CloudWatch remplit un namespace qui n'est surveillé par personne.**
>
> Le template publie `mem_used_percent` et `used_percent` de `/` et `/mnt/efs` dans le namespace **`webapp-ha/dev`**. **Aucune alarme de ce fichier ne lit ce namespace.**
>
> | Ce qu'on collecte | Ce qui l'alerte |
> |---|---|
> | CPU (natif) | ✅ `asg_cpu` |
> | erreurs, latence, cibles | ✅ les 3 alarmes ALB |
> | **mémoire** | ❌ **rien** |
> | **disque `/` et `/mnt/efs`** | ❌ **rien** |
> | métriques custom | ❌ absent du dashboard |

> **Collecter n'est pas surveiller.** C'est une distinction que peu d'étudiants font — et une **excellente réponse** à *« quelles sont les limites de votre supervision ? »*.
>
> **L'amélioration la plus rentable du projet :** une alarme sur `used_percent` de **`/mnt/efs`** à 80 %. C'est le seul composant **partagé** : s'il se remplit, **toutes** les instances tombent **en même temps**.

---

### 9. Les limites à assumer

| Limite | Conséquence | Solution en prod |
|---|---|---|
| **Aucun `ok_actions`** | pas de notification de **retour à la normale** | ajouter `ok_actions` |
| **Pas d'alarme `Target_5XX`** | un bug applicatif (500) passe **inaperçu** | second `aws_cloudwatch_metric_alarm` |
| **Pas d'alarme mémoire / disque** | saturation invisible | alarmes sur le namespace custom |
| **E-mail non confirmé** | **aucune** alerte reçue | confirmer, ou SNS → Lambda → Slack |
| **Surveillance basique** (`monitoring { enabled = false }`) | métriques **instance** à **5 min**, pas 1 min | passer à `true` (~3,50 $/instance-mois) |
| **Aucune remédiation automatique** | l'humain est le seul recours | **EventBridge + SSM Automation** |
| **Dashboard passif** | il faut le regarder | — (c'est son rôle) |
| **Pas de Flow Logs** | pas d'audit réseau (IP, ports, `REJECT`) | activer, en `REJECT` seulement |

> **La plus importante est `ok_actions`** : une supervision qui ne dit jamais « c'est réparé » oblige à **vérifier à la main** après chaque incident. C'est la première ligne qu'un jury technique remarque.

> ⚠️ **Le détail technique à connaître sur `period = 60` :** l'ALB publie **nativement** à la minute, donc `alb_5xx` et `target_response_time` sont précis. Mais l'alarme **CPU de l'ASG** agrège des métriques **EC2**, et l'instance est en **surveillance basique** (`enabled = false`) → données à **5 minutes**. L'alarme fonctionne, mais avec du **retard** et des **trous** que `notBreaching` masque. Le corriger = activer la surveillance détaillée.

---

### 10. Coûts

| Poste | Tarif | Notre cas |
|---|---|---|
| Alarmes CloudWatch | **10 gratuites**, puis 0,10 $/alarme-mois | **4** → **0 $** |
| Dashboard | **3 gratuits**, puis 3 $/dashboard-mois | **1** → **0 $** |
| Métriques `AWS/*` (ALB, EC2, EFS) | gratuites (5 min) | **0 $** |
| Surveillance détaillée EC2 | ~3,50 $/instance-mois | **désactivée** → 0 $ |
| SNS e-mail | ~2 $ / 100 000 notifications | négligeable |
| **Métriques custom de l'agent** (mémoire, disque) | 10 gratuites, puis 0,30 $/métrique-mois | **0 à 0,60 $** |
| **Flow Logs** | **~0,50 $/Go ingéré** | **non utilisés** → 0 $ |

> **Ce fichier coûte ~0 $.** Le seul poste réellement variable serait les Flow Logs — c'est précisément pour ça qu'ils ont été retirés du code.

> **L'ironie à connaître :** l'agent publie **3 métriques par instance** (`mem_used_percent`, disque `/` et `/mnt/efs`). À **4 instances** = **12 métriques** → **2 au-delà des 10 gratuites** → **0,60 $/mois** pour des métriques **qu'aucune alarme ne lit**. Soit on ajoute l'alarme `/mnt/efs` (le 0,60 $ sert enfin), soit on retire le bloc du template.

---

### 11. Questions pièges

| Question | Réponse |
|---|---|
| « Comment savez-vous que votre HA fonctionne ? » | `UnhealthyHostCount > 0` + le dashboard saines/malsaines + `scripts/test-failover.ps1`. |
| « Différence entre `ELB_5XX` et `Target_5XX` ? » | L'un vient de l'**ALB**, l'autre de l'**application**. On surveille le premier, pas le second — **assumé**. |
| « Pourquoi `p90` et pas la moyenne ? » | La moyenne **cache** la queue de distribution : 5 utilisateurs à 10 s disparaissent dans 95 requêtes rapides. |
| « Pourquoi le CPU à 80 % et le scaling à 60 % ? » | On scale **avant** la douleur, on alerte **si le scaling n'a pas suffi**. |
| « Pourquoi `notBreaching` ? » | Pas de trafic ≠ panne. Et `unhealthy_hosts` couvre le cas où tout meurt. |
| « Qui reçoit les alertes ? » | Le topic SNS — **à condition d'avoir confirmé l'e-mail**. |
| « Pourquoi pas de VPC Flow Logs ? » | **0,50 $/Go ingéré**, volume imprévisible, et **aucune alarme** associée : payé sans rien prouver. |
| « Un Flow Log montrerait-il le contenu d'une requête ? » | **Non** : IP, ports, octets, `ACCEPT`/`REJECT`. Jamais l'URL ni le corps. |
| « Et si l'alarme sonne à 3 h du matin ? » | Rien : **pas de remédiation automatique**. En prod : EventBridge → SSM Automation. |
| « Votre dashboard est-il une alerte ? » | **Non**, il est **passif**. Les alarmes sont actives, le dashboard raconte. |

---

### 12. Phrases pour le jury

> « La supervision répond à trois besoins distincts : mesurer, alerter, raconter. Les métriques mesurent, les alarmes alertent via SNS, le dashboard raconte. »

> « L'alarme critique est `UnhealthyHostCount` : elle est publiée par l'ALB, donc elle continue de fonctionner même si toutes les instances sont mortes. C'est elle qui matérialise la haute disponibilité. »

> « On distingue les erreurs générées par l'ALB de celles générées par l'application. On surveille les premières ; surveiller les secondes est la première amélioration que je ferais. »

> « La latence est surveillée en p90 et non en moyenne, parce que la moyenne masque la queue de distribution : quelques utilisateurs très lents disparaissent dans une majorité rapide. »

> « `treat_missing_data = notBreaching` évite les fausses alertes nocturnes, mais il n'est sûr que parce qu'une autre alarme — `UnhealthyHostCount` — couvre le cas où plus rien ne publie. »

> « Les VPC Flow Logs sont volontairement absents : facturés 0,50 $ par gigaoctet ingéré, avec un volume qui dépend du trafic — donc une facture non maîtrisable — et sans aucune alarme associée. Ils documentent le réseau, ils ne prouvent pas la haute disponibilité. La condition qui me ferait changer d'avis : un besoin d'audit réseau, et je les activerais en `traffic_type = "REJECT"` avec une rétention courte. »

> « L'agent CloudWatch publie la mémoire et le remplissage disque dans un namespace custom, mais aucune alarme ne les lit : c'est une limite assumée. L'amélioration prioritaire serait une alarme sur `/mnt/efs`, le seul composant partagé par toutes les instances. »

---

### 13. Récapitulatif en une image

> **La métrique** = un **capteur** sur le tableau de bord.
> **L'alarme** = le **seuil** réglé sur le capteur.
> **`evaluation_periods`** = « il faut que ça dure **N minutes** ».
> **SNS** = le **haut-parleur** — à condition d'avoir **confirmé** qu'on veut l'écouter.
> **Le dashboard** = le **tableau de bord** : il ne klaxonne pas, il montre.
> **Les Flow Logs** = le **carnet du portier** : utile, mais **payé au gigaoctet** — donc laissé de côté.

---

## Reste à analyser — feuille de route

### Déjà traité en profondeur

| Fichier | Statut |
|---|---|
| `network.tf` | ✅ terrain, subnets, NAT, routes, endpoint S3 |
| `security-groups.tf` | ✅ 5 SG, matrice des flux, `lifecycle`, `count` |
| `compute.tf` | ✅ IAM, AMI, Launch Template, ASG, scaling |
| `alb.tf` | ✅ target group, health checks, listeners 80/443, `dynamic`, TLS |
| `efs.tf` | ✅ NFS partagé, access point, mount targets, chiffrement |
| `s3-cloudfront.tf` | ✅ bucket privé 4 verrous, OAC, SigV4, cycle de vie |
| `monitoring.tf` | ✅ 4 alarmes, SNS, dashboard, `notBreaching`, sans Flow Logs |

### Concepts déjà couverts (à formaliser fichier par fichier)

| Fichier | Ce qui est déjà acquis |
|---|---|
| `variables.tf` | `az_count`, `single_nat_gateway`, `admin_cidr`, `key_name`, validations |
| `locals.tf` | `name_prefix`, `common_tags`, `azs`, `nat_gateway_count` |
| `providers.tf` | `default_tags` |
| `bastion.tf` | subnet public, IP publique, SSM |
| `eic.tf` | endpoint, `count` conditionnel |

### Fichiers de fond restants (1)

| # | Fichier | Contenu à expliquer | Priorité |
|---|---|---|---|
| 1 | `user_data/app-bootstrap.sh.tpl` | bootstrap Ubuntu, Docker, EFS, nginx, agents | **1** |

### Fichiers courts restants (4)

| # | Fichier | Contenu |
|---|---|---|
| 2 | `ecr.tf` | dépôt d'images Docker, scan des vulnérabilités |
| 3 | `outputs.tf` | ce que Terraform rend à l'utilisateur |
| 4 | `bastion.tf` | à compléter (rôle IAM, user data) |
| 5 | `versions.tf` + `main.tf` | versions, providers, data sources |

### Fichiers de configuration (2)

| # | Fichier | Contenu |
|---|---|---|
| 6 | `terraform.tfvars.example` | les valeurs à personnaliser |
| 7 | `backend.tf.example` | state distant (S3 + verrouillage) |

> **Bilan : 7 fichiers traités en profondeur, 8 fichiers restants (7 sujets) — dont 1 de fond.**
> Il reste **1 séance de fond** (`user_data`) puis **1 séance groupée** pour les fichiers courts.

### Ordre conseillé

```
user_data  →  les 7 fichiers courts
(le démarrage)      (en une séance)
```

> On suit le **cycle de vie d'une requête** : la machine est créée → elle reçoit le trafic → elle partage des fichiers → elle sert des assets → elle est surveillée.
