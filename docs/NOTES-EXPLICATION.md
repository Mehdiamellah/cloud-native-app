# Notes de compréhension — Projet « Web Application Haute Disponibilité »

> Document de travail issu des échanges de conception.
> Objectif : pouvoir **expliquer chaque choix** du projet à un binôme, à un professeur ou à un jury,
> avec des mots simples et des images mentales.
>
> À lire dans l'ordre, ou à utiliser comme aide-mémoire avant une soutenance.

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
15. [Reste à analyser — feuille de route](#reste-à-analyser--feuille-de-route)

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
| `log_retention_days = 7` | quelques $ | aucun |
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

## Reste à analyser — feuille de route

### Déjà traité en profondeur

| Fichier | Statut |
|---|---|
| `network.tf` | ✅ terrain, subnets, NAT, routes, endpoint S3 |
| `security-groups.tf` | ✅ 5 SG, matrice des flux, `lifecycle`, `count` |
| `compute.tf` | ✅ IAM, AMI, Launch Template, ASG, scaling |

### Concepts déjà couverts (à formaliser fichier par fichier)

| Fichier | Ce qui est déjà acquis |
|---|---|
| `variables.tf` | `az_count`, `single_nat_gateway`, `admin_cidr`, `key_name`, validations |
| `locals.tf` | `name_prefix`, `common_tags`, `azs`, `nat_gateway_count` |
| `providers.tf` | `default_tags` |
| `bastion.tf` | subnet public, IP publique, SSM |
| `eic.tf` | endpoint, `count` conditionnel |
| `alb.tf` | 2 subnets publics, `internal = false` |

### Fichiers de fond restants (5)

| # | Fichier | Contenu à expliquer | Priorité |
|---|---|---|---|
| 1 | `alb.tf` (fin) | listeners, target group, health checks, redirection HTTPS | **1** |
| 2 | `efs.tf` | stockage partagé, mount targets, sécurité | 2 |
| 3 | `s3-cloudfront.tf` | bucket privé, OAC, distribution, cache | 3 |
| 4 | `monitoring.tf` | alarmes CloudWatch, SNS, Flow Logs, dashboard | 4 |
| 5 | `user_data/app-bootstrap.sh.tpl` | bootstrap Ubuntu, Docker, EFS, nginx, agents | 5 |

### Fichiers courts restants (4)

| # | Fichier | Contenu |
|---|---|---|
| 7 | `ecr.tf` | dépôt d'images Docker, scan des vulnérabilités |
| 8 | `outputs.tf` | ce que Terraform rend à l'utilisateur |
| 9 | `bastion.tf` | à compléter (rôle IAM, user data) |
| 10 | `versions.tf` + `main.tf` | versions, providers, data sources |

### Fichiers de configuration (2)

| # | Fichier | Contenu |
|---|---|---|
| 11 | `terraform.tfvars.example` | les valeurs à personnaliser |
| 12 | `backend.tf.example` | state distant (S3 + verrouillage) |

> **Bilan : 3 fichiers traités en profondeur, 11 restants — dont 5 de fond.**
> À raison d'un fichier par échange, il reste environ **5 séances** pour couvrir l'essentiel.

### Ordre conseillé

```
alb.tf  →  efs.tf  →  s3-cloudfront.tf  →  monitoring.tf  →  user_data
(l'entrée) (le partage)   (le CDN)          (la surveillance)   (le démarrage)
```

> On suit le **cycle de vie d'une requête** : la machine est créée → elle reçoit le trafic → elle partage des fichiers → elle sert des assets → elle est surveillée.
