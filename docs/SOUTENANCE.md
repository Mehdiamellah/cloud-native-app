# Guide de soutenance

## 1. Objectif

Présenter en **15–20 minutes** une architecture web haute disponibilité sur AWS, démontrer
la résilience en direct et répondre aux questions du jury.

---

## 2. Plan de présentation suggéré

| Durée | Section | Contenu |
|---|---|---|
| 2 min | Contexte | Sujet 2, objectifs, contraintes |
| 3 min | Architecture | Schéma, VPC Multi-AZ, ALB, sous-réseaux |
| 3 min | Stockage | S3 + CloudFront + OAC, EFS partagé |
| 3 min | Calcul & élasticité | ASG, Launch Template, Ubuntu 24.04, scaling policies |
| 2 min | Sécurité | SGs, IAM, chiffrement, SSM |
| 3 min | Démo live | Accès ALB, test failover, EFS, S3 |
| 2 min | Bilan | Limites, améliorations, coûts |
| 2 min | Questions | Q/R |

---

## 3. Démo live : scénario pas à pas

### Étape 1 — Montrer l'URL et la page

```powershell
cd C:\Users\thund\Desktop\projet-cloud\terraform
$url = terraform output -raw app_url
Start-Process $url
```

Rafraîchir plusieurs fois : l'ID d'instance et l'AZ changent → **preuve du load balancing Multi-AZ**.

### Étape 2 — Montrer l'ASG et les cibles saines

```powershell
$asg = terraform output -raw autoscaling_group_name
aws autoscaling describe-auto-scaling-groups `
  --auto-scaling-group-names $asg `
  --query "AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]" `
  --output table
```

### Étape 3 — Tuer une instance et montrer le remplacement

```powershell
.\scripts\test-failover.ps1
```

Pendant le remplacement, continuer à rafraîchir l'URL : **le service reste disponible**.

### Étape 4 — Montrer EFS partagé

Via SSM sur l'instance 1 :

```bash
echo "preuve EFS $(date)" | sudo tee /mnt/efs/uploads/demo.txt
```

Via SSM sur l'instance 2 :

```bash
cat /mnt/efs/uploads/demo.txt
```

### Étape 5 — Montrer S3 + CloudFront

```powershell
$bucket = terraform output -raw s3_bucket_name
$cf = terraform output -raw cloudfront_domain_name
"demo cloudfront" | Set-Content .\demo.txt
aws s3 cp .\demo.txt "s3://$bucket/demo.txt"
Start-Process "https://$cf/demo.txt"
```

Montrer que l'URL S3 directe est refusée (bucket privé) alors que CloudFront fonctionne.

### Étape 6 — Montrer CloudWatch

```powershell
terraform output -raw cloudwatch_dashboard_url
```

Métriques ALB, cibles saines, CPU ASG, EFS.

### Étape 7 — Montrer le code Terraform

- `terraform/network.tf` : VPC, subnets, NAT, endpoint S3.
- `terraform/alb.tf` : ALB, target group, listeners.
- `terraform/compute.tf` : launch template, ASG, scaling policies.
- `terraform/efs.tf` : EFS + access point + mount targets.
- `terraform/s3-cloudfront.tf` : bucket privé, OAC, distribution.

---

## 4. Preuves à capturer (pour le rapport)

- [ ] `terraform output` complet
- [ ] Schéma d'architecture
- [ ] Page web avec deux IDs d'instance / AZ différentes
- [ ] `describe-auto-scaling-groups` avant/après failover
- [ ] Cibles ALB `healthy`
- [ ] Fichier EFS lu depuis deux instances
- [ ] Objet S3 + URL CloudFront
- [ ] Bucket S3 privé (403 en direct)
- [ ] Dashboard CloudWatch
- [ ] `terraform plan` / `apply` réussis
- [ ] `terraform destroy` réussi (preuve de propreté)

---

## 5. Questions / réponses anticipées

### Pourquoi un VPC Multi-AZ ?

Pour qu'une panne d'une zone de disponibilité AWS n'entraîne pas l'indisponibilité du service.
L'ALB, l'ASG et EFS sont répartis sur au moins deux AZ.

### Pourquoi l'ALB plutôt qu'un NLB ?

L'ALB comprend HTTP/HTTPS, les health checks applicatifs, le routage par chemin/hôte et
l'intégration native avec les Target Groups. Un NLB serait adapté à du TCP/TLS brut ou
à des besoins de très faible latence.

### Pourquoi les instances en sous-réseau privé ?

Pour ne pas exposer les serveurs à Internet. Seuls l'ALB et le bastion sont publics.
Les instances sortent via NAT pour les mises à jour et les appels AWS.

### Pourquoi EFS en plus de S3 ?

S3 est un stockage objet, idéal pour les assets statiques et les médias.
EFS est un système de fichiers POSIX partagé, nécessaire pour les uploads, les fichiers
temporaires ou une base conteneurisée. Les deux répondent à des besoins différents.

### Comment fonctionne le scaling ?

Deux politiques Target Tracking :

- CPU moyenne > 60 % → ajout d'instances ;
- requêtes ALB par cible > 1 000 → ajout d'instances.

L'ASG reste entre `min_size` et `max_size`.

### Que se passe-t-il si une instance tombe ?

L'ALB la retire du Target Group après échec des health checks. L'ASG la remplace.
Le service continue sur les autres instances.

### Que se passe-t-il si une AZ tombe ?

L'ALB bascule vers les nœuds des autres AZ. L'ASG recrée des instances.
EFS reste accessible via les mount targets des AZ survivantes.

### Comment les instances accèdent-elles à S3 sans clé ?

Grâce au rôle IAM d'instance (`aws_iam_instance_profile`) et à une policy limitée au bucket
du projet. Aucun secret n'est stocké sur la machine.

### Pourquoi CloudFront + OAC ?

CloudFront apporte le cache et le TLS. OAC permet à CloudFront de lire un bucket **privé**
sans rendre le bucket public. C'est la méthode recommandée par AWS.

### Comment est gérée la sécurité ?

- Sous-réseaux privés pour le calcul ;
- Security Groups en référencement croisé ;
- IAM least privilege ;
- IMDSv2 obligatoire ;
- chiffrement EBS/EFS/S3 ;
- SSH fermé par défaut, accès SSM ;
- bucket S3 public bloqué.

### Pourquoi Ubuntu 24.04 LTS ?

Image LTS supportée jusqu'en 2029, très répandue, compatible Docker/nginx/EFS, et familière
pour la démonstration. L'AMI est sélectionnée automatiquement via `data.aws_ami.ubuntu`
(propriétaire Canonical `099720109477`), donc toujours la dernière version disponible.

### Comment sont gérées les clés SSH ?

Terraform **ne génère pas** de clé privée : elle serait stockée dans le `terraform.tfstate`.
Par défaut, `key_name = ""` et le port 22 est fermé ; l'accès se fait par **SSM Session Manager**.

Pour activer SSH :

1. `.\scripts\create-keypair.ps1` génère une clé `ed25519` locale ;
2. seule la clé **publique** est importée dans AWS (`aws ec2 import-key-pair`) ;
3. renseigner `key_name` et `admin_cidr` dans `terraform.tfvars` ;
4. `terraform apply` ouvre le port 22 uniquement depuis l'IP administrateur.

L'utilisateur Ubuntu est `ubuntu` (et non `ec2-user`).

### Peut-on se connecter en SSH sans gérer de clé ?

Oui, avec **EC2 Instance Connect Endpoint** :

- l'endpoint est déployé dans le VPC (`enable_eic_endpoint = true`) ;
- l'accès est contrôlé par IAM ;
- l'AWS CLI génère une paire de clés éphémère, valable le temps de la session ;
- aucun fichier `.pem` n'est stocké.

```powershell
aws ec2-instance-connect ssh `
  --instance-id <INSTANCE_ID> `
  --os-user ubuntu `
  --connection-type eice
```

C'est la solution recommandée si le jury exige une démonstration SSH sans gestion de clé.

### Pourquoi ne pas avoir mis de RDS ?

Le sujet ne l'exige pas et l'application est fournie séparément. Une évolution naturelle
est d'ajouter RDS Multi-AZ ou Aurora. Une base conteneurisée sur plusieurs instances ASG
n'est pas une architecture HA valide.

### Comment déployer une nouvelle version de l'application ?

1. Construire et pousser les images `frontend` et `backend` vers ECR, avec un tag = SHA du commit.
2. Mettre à jour `frontend_image` et `backend_image` (le tag, jamais `latest`).
3. `terraform apply` : le Launch Template est mis à jour (`latest_version`).
4. L'ASG applique `instance_refresh` en rolling update, sans coupure.

### Quel est le coût ?

Environ **100–130 $/mois** avec 2 NAT Gateways, ou **50–60 $/mois** avec un NAT unique
et sans bastion. Voir `docs/COUTS.md`. `terraform destroy` supprime tout.

### Quelles sont les limites ?

Mono-région, pas de WAF, pas de RDS, pas de Route 53, state local par défaut.
Ces points sont documentés dans `docs/ARCHITECTURE.md` et constituent des axes d'amélioration.

---

## 6. Points à ne pas rater

- Vérifier **le bon compte AWS** avant la démo (`aws sts get-caller-identity`).
- Déployer **la veille**, pas 10 minutes avant.
- Capturer les screenshots **avant** le failover et **après**.
- Avoir un plan B : captures d'écran si le réseau ou AWS pose problème.
- Ne pas oublier de **détruire** après la soutenance (ou de prévenir le jury du coût).
- Savoir expliquer **pourquoi** chaque choix, pas seulement **quoi**.
