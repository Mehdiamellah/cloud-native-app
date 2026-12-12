# Guide de déploiement

Ce guide décrit la procédure complète, de la configuration AWS jusqu'aux tests de résilience.

---

## 1. Préparer l'environnement

### 1.1 Vérifier Terraform et AWS CLI

```powershell
terraform version
aws --version
```

Terraform ≥ 1.5 et AWS CLI v2 sont requis.

### 1.2 Configurer les identifiants AWS

```powershell
aws configure
```

Renseigner :

- **AWS Access Key ID**
- **AWS Secret Access Key**
- **Default region name** : `us-east-1`
- **Default output format** : `json`

Vérifier le compte ciblé :

```powershell
aws sts get-caller-identity
```

> ⚠️ Vérifiez que vous êtes sur le bon compte avant `terraform apply` et surtout avant `terraform destroy`.

### 1.3 Se placer dans le dossier Terraform

```powershell
cd C:\Users\thund\Desktop\projet-cloud\terraform
```

---

## 2. Configurer le projet

```powershell
Copy-Item terraform.tfvars.example terraform.tfvars
notepad terraform.tfvars
```

### Configuration minimale pour la démo

```hcl
aws_region  = "us-east-1"
project_name = "webapp-ha"
environment  = "dev"

az_count            = 2
single_nat_gateway  = false

instance_type        = "t3.micro"
asg_min_size         = 2
asg_desired_capacity = 2
asg_max_size         = 4

enable_bastion = true
admin_cidr     = ""   # laisser vide = SSM uniquement
key_name       = ""

frontend_image = ""   # page de démonstration (aucun conteneur)
backend_image  = ""   # aucun backend tant qu'il n'y a pas de base de données

enable_cloudfront = true
enable_ecr        = true
```

### Options utiles

- **SSH** : renseigner `admin_cidr` avec votre IP publique (`https://checkip.amazonaws.com`) et
  `key_name` avec une paire de clés existante. Voir la section 9.0 pour générer la paire.
- **HTTPS** : fournir `certificate_arn` (certificat ACM validé dans `us-east-1`).
- **Alertes** : renseigner `alarm_email` puis confirmer l'e-mail SNS.
- **Économie** : `single_nat_gateway = true` et `enable_bastion = false`.

---

## 3. Initialiser et valider

```powershell
terraform init
terraform validate
terraform fmt -check -recursive
```

`terraform init` télécharge les providers AWS et Random et crée `.terraform.lock.hcl`.

---

## 4. Planifier

```powershell
terraform plan -out=tfplan
```

Le plan doit annoncer environ **70 ressources** avec la configuration par défaut.
Lire attentivement les ressources `destroy` ou `replace` si un état existe déjà.

---

## 5. Appliquer

```powershell
terraform apply tfplan
```

Durée indicative : **8 à 15 minutes** (CloudFront et EFS sont les plus lents).

### Récupérer les sorties

```powershell
terraform output
terraform output -raw app_url
terraform output -raw cloudfront_domain_name
terraform output -raw ssm_start_session_command
```

### Vérifier l'état de l'ASG

```powershell
$asg = terraform output -raw autoscaling_group_name
aws autoscaling describe-auto-scaling-groups `
  --auto-scaling-group-names $asg `
  --query "AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]" `
  --output table
```

Attendre que les deux instances soient `InService` et `Healthy`.

---

## 6. Tester l'application

### 6.1 Accès HTTP

```powershell
$url = terraform output -raw app_url
Invoke-WebRequest $url | Select-Object StatusCode
```

Ouvrir `$url` dans un navigateur. Avec la page de démonstration, l'ID d'instance et l'AZ
s'affichent.

### 6.2 Répartition de charge

```powershell
$url = terraform output -raw app_url
1..10 | ForEach-Object {
    $r = Invoke-WebRequest $url
    "$($r.StatusCode) - $($r.Content.Length) octets"
}
```

Pour visualiser l'instance et l'AZ :

```powershell
1..10 | ForEach-Object {
    (Invoke-WebRequest $url).Content |
        Select-String -Pattern "Instance|Zone de disponibilité"
}
```

Les valeurs doivent alterner entre les deux AZ.

### 6.3 Health check

```powershell
Invoke-WebRequest "$url/health" | Select-Object StatusCode, Content
```

### 6.4 Cibles ALB

```powershell
$tg = aws elbv2 describe-target-groups --query "TargetGroups[?contains(TargetGroupName, 'webapp-ha')].TargetGroupArn" --output text
aws elbv2 describe-target-health --target-group-arn $tg --output table
```

---

## 7. Tester la haute disponibilité

### 7.1 Remplacement d'instance

```powershell
cd C:\Users\thund\Desktop\projet-cloud
.\scripts\test-failover.ps1
```

Ou manuellement :

```powershell
$asg = terraform output -raw autoscaling_group_name
$id = aws autoscaling describe-auto-scaling-groups `
  --auto-scaling-group-names $asg `
  --query "AutoScalingGroups[0].Instances[0].InstanceId" `
  --output text

aws ec2 terminate-instances --instance-ids $id
```

Surveiller :

```powershell
aws autoscaling describe-auto-scaling-groups `
  --auto-scaling-group-names $asg `
  --query "AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]" `
  --output table
```

L'ASG doit relancer une instance et revenir à 2 `InService`.

### 7.2 Test de perte d'AZ (optionnel)

Terminer les instances d'une même AZ, puis vérifier :

- l'ALB continue de répondre ;
- l'ASG recrée des instances ;
- EFS reste accessible.

> Ne pas terminer toutes les instances simultanément : le service serait indisponible
> le temps du remplacement.

### 7.3 Test EFS partagé

1. Récupérer les IDs d'instances :

```powershell
aws autoscaling describe-auto-scaling-groups `
  --auto-scaling-group-names $asg `
  --query "AutoScalingGroups[0].Instances[].InstanceId" `
  --output text
```

2. Ouvrir une session SSM sur la première instance :

```powershell
aws ssm start-session --target <INSTANCE_ID_1> --region us-east-1
```

3. Écrire un fichier :

```bash
echo "écrit depuis $(hostname) le $(date)" | sudo tee /mnt/efs/uploads/test.txt
cat /mnt/efs/uploads/test.txt
```

4. Ouvrir une session sur la seconde instance et vérifier :

```bash
cat /mnt/efs/uploads/test.txt
```

Le contenu doit être identique : EFS est bien partagé.

### 7.4 Test S3 + CloudFront

```powershell
$bucket = terraform output -raw s3_bucket_name
$cf = terraform output -raw cloudfront_domain_name

# Upload d'un fichier de test
"hello cloudfront" | Set-Content .\test.txt
aws s3 cp .\test.txt "s3://$bucket/test.txt"

# Lecture via CloudFront (attendre ~1 min après l'upload)
Invoke-WebRequest "https://$cf/test.txt"
```

Le bucket reste privé : un accès direct à l'URL S3 doit renvoyer `403`.

---

## 8. Déployer son application conteneurisée

### 8.1 Construire et pousser l'image

Avec ECR :

```powershell
$repos = terraform output -json ecr_repository_urls | ConvertFrom-Json
$frontend = $repos.frontend
$backend  = $repos.backend
$registry = ($frontend -split '/')[0]

aws ecr get-login-password --region us-east-1 |
  docker login --username AWS --password-stdin $registry

$sha = (git rev-parse --short HEAD)
docker build -t "${frontend}:sha-$sha" .\app\frontend
docker push "${frontend}:sha-$sha"
docker build -t "${backend}:sha-$sha" .\app\backend
docker push "${backend}:sha-$sha"
```

> Deux dépôts ECR sont créés par Terraform (`enable_ecr = true`) : `frontend` et `backend`.
> Le tag est le SHA du commit, jamais `latest` : un tag immuable permet de savoir
> exactement ce qui tourne, et de revenir en arrière.

### 8.2 Configurer Terraform

Dans `terraform.tfvars` :

```hcl
frontend_image     = "185926004446.dkr.ecr.us-east-1.amazonaws.com/webapp-ha-dev/frontend:sha-abc1234"
backend_image      = "185926004446.dkr.ecr.us-east-1.amazonaws.com/webapp-ha-dev/backend:sha-abc1234"
frontend_host_port = 8080
backend_env = {
  NODE_ENV = "production"
}
health_check_path = "/health"
```

> Ne mettez **jamais** de secrets dans `backend_env` : ils seraient visibles dans le user_data.
> Utilisez SSM Parameter Store ou Secrets Manager.

### 8.3 Appliquer et vérifier le rolling update

```powershell
terraform plan -out=tfplan
terraform apply tfplan
```

Le Launch Template est mis à jour (`update_default_version = true`) et l'ASG applique
`instance_refresh` en rolling update. Suivre l'état :

```powershell
aws autoscaling describe-scaling-activities `
  --auto-scaling-group-name $asg `
  --max-items 10 `
  --output table
```

### 8.4 Contraintes de l'application

- Écouter sur `0.0.0.0` (frontend : 80, backend : 3000).
- Le backend est joignable uniquement depuis le réseau Docker `app-net`, sous le nom `backend`.
- Répondre 200 sur `GET /health` (le frontend doit au minimum servir sa page ;
  quand une base existera, pointer `health_check_path` sur `/api/health`).
- Écrire les fichiers persistants dans `/data` (monté sur EFS) ou dans S3.
- Écrire les fichiers persistants dans `/data` (monté sur EFS) ou dans S3.
- Ne pas stocker d'état local sur le disque de l'instance : il est éphémère.
- Si l'application a besoin d'une base : utiliser une instance dédiée, RDS, ou un service externe.
  Une base conteneurisée sur plusieurs instances ASG n'est **pas** une architecture HA valide.

---

## 9. Accès aux instances

### 9.0 Génération des clés SSH (optionnel)

**Par défaut, Terraform ne génère aucune clé et n'ouvre pas le port 22.**
L'accès se fait par **SSM Session Manager**. C'est volontaire : une clé privée générée par
Terraform serait stockée dans le `terraform.tfstate`, ce qui constitue un risque de sécurité.

Pour activer SSH :

1. Générer une paire de clés locale et importer **uniquement la clé publique** dans AWS :

```powershell
cd C:\Users\thund\Desktop\projet-cloud
.\scripts\create-keypair.ps1 -KeyName "webapp-ha-dev-key" -Region "us-east-1"
```

Le script :

- génère une clé `ed25519` dans `$HOME\.ssh\webapp-ha-dev-key` ;
- importe la clé **publique** dans EC2 (`aws ec2 import-key-pair`) ;
- ne transmet jamais la clé privée à AWS ni à Terraform.

2. Récupérer son IP publique :

```powershell
(Invoke-RestMethod https://checkip.amazonaws.com).Trim()
```

3. Renseigner `terraform.tfvars` :

```hcl
key_name   = "webapp-ha-dev-key"
admin_cidr = "<ton-ip-publique>/32"
```

4. Appliquer :

```powershell
terraform apply
```

Alternative manuelle :

```powershell
ssh-keygen -t ed25519 -f "$HOME\.ssh\webapp-ha-dev-key" -N '""'
aws ec2 import-key-pair --key-name webapp-ha-dev-key `
  --public-key-material "fileb://$HOME\.ssh\webapp-ha-dev-key.pub" `
  --region us-east-1
```

> Ne jamais committer la clé privée. Le `.gitignore` exclut `*.pem` et `*.key`, mais pas
> les clés ed25519 sans extension : vérifier avant un `git add`.

### 9.1 SSM Session Manager (recommandé)

```powershell
terraform output -raw ssm_start_session_command
# puis
aws ssm start-session --target <INSTANCE_ID> --region us-east-1
```

Fonctionne pour le bastion **et** pour les instances privées (rôle SSM attaché).

### 9.2 SSH via le bastion (optionnel)

Prérequis : `admin_cidr` renseigné, `key_name` fourni, clé privée locale.

```powershell
$bastion = terraform output -raw bastion_instance_id
aws ec2 describe-instances --instance-ids $bastion `
  --query "Reservations[0].Instances[0].PublicIpAddress" --output text
```

Puis, avec **ProxyJump** (la clé reste locale) :

```powershell
ssh -i "$HOME\.ssh\webapp-ha-dev-key" `
  -J ubuntu@<IP_PUBLIQUE_BASTION> `
  ubuntu@<IP_PRIVEE_INSTANCE>
```

Ou avec agent forwarding :

```powershell
ssh -A -i "$HOME\.ssh\webapp-ha-dev-key" ubuntu@<IP_PUBLIQUE_BASTION>
# puis, depuis le bastion :
ssh ubuntu@<IP_PRIVEE_INSTANCE>
```

> L'utilisateur par défaut d'Ubuntu est **`ubuntu`** (et non `ec2-user`).

### 9.3 Port forwarding SSM (sans bastion)

```powershell
aws ssm start-session `
  --target <INSTANCE_ID> `
  --document-name AWS-StartPortForwardingSession `
  --parameters '{"portNumber":["80"],"localPortNumber":["8080"]}'
```

Puis ouvrir `http://localhost:8080`.

### 9.4 SSH sans clé via EC2 Instance Connect Endpoint

Activer l'option dans `terraform.tfvars` :

```hcl
enable_eic_endpoint = true
```

Puis :

```powershell
terraform apply
```

L'endpoint est créé dans un sous-réseau privé, avec un Security Group autorisé à joindre
le port 22 des instances. Aucun fichier `.pem` n'est nécessaire.

**Prérequis** : AWS CLI v2 récente (la commande `ssh` nécessite une version ≥ 2.34).
La version 2.27.60 installée localement ne l'expose pas encore.

```powershell
aws --version
winget upgrade Amazon.AWSCLI
```

Connexion :

```powershell
aws ec2-instance-connect ssh `
  --instance-id <INSTANCE_ID> `
  --os-user ubuntu `
  --connection-type eice `
  --region us-east-1
```

Avec l'endpoint explicite :

```powershell
aws ec2-instance-connect ssh `
  --instance-id <INSTANCE_ID> `
  --os-user ubuntu `
  --connection-type eice `
  --eice-options "endpointId=$(terraform output -raw eic_endpoint_id)" `
  --region us-east-1
```

Fonctionnement :

- la CLI génère une paire de clés **éphémère** ;
- la clé publique est poussée à l'instance via l'API EC2 Instance Connect ;
- la clé privée n'est pas conservée après la session ;
- l'accès est contrôlé par IAM et journalisé dans CloudTrail ;
- aucun port 22 n'est exposé à Internet.

Alternative avec `open-tunnel` (nécessite une clé classique) :

```powershell
ssh -i "$HOME\.ssh\webapp-ha-dev-key" ubuntu@<INSTANCE_ID> `
  -o ProxyCommand="aws ec2-instance-connect open-tunnel --instance-id %h"
```

> `enable_eic_endpoint` est indépendant du bastion : on peut garder le bastion pour le sujet
> et utiliser EIC en parallèle, ou désactiver le bastion (`enable_bastion = false`).

---

## 10. Monitoring

```powershell
terraform output -raw cloudwatch_dashboard_url
```

Consulter :

- **ALB** : requêtes, 5XX, latence, cibles saines/malsaines ;
- **ASG** : CPU, nombre d'instances ;
- **EFS** : IO, limite IO ;
- **ECR** : taille des images.

Alarmes configurées :

- 5XX ALB > 10 ;
- cibles unhealthy > 0 ;
- latence p90 > 2 s ;
- CPU ASG > 80 %.

Si `alarm_email` est renseigné, confirmer l'abonnement SNS reçu par e-mail.

---

## 11. Détruire l'infrastructure

```powershell
cd C:\Users\thund\Desktop\projet-cloud\terraform
terraform destroy
```

Ou :

```powershell
.\scripts\destroy.ps1
```

> ⚠️ Vérifier le compte AWS avec `aws sts get-caller-identity` avant de détruire.
> Le bucket S3 est supprimé avec ses objets (`s3_force_destroy = true`).
> CloudFront peut prendre plusieurs minutes à se supprimer.

---

## 12. Dépannage

| Symptôme | Cause probable | Action |
|---|---|---|
| ALB renvoie `502 Bad Gateway` | nginx ne joint pas le conteneur, ou conteneur arrêté | SSM sur l'instance : `sudo docker ps -a`, `sudo journalctl -u nginx`, `sudo tail -100 /var/log/user-data.log` |
| Cible `unhealthy` | health check échoue | Vérifier `curl -v http://localhost/` sur l'instance, le port, le chemin |
| `user_data` échoue | package, EFS, image | `sudo cat /var/log/cloud-init-output.log` et `/var/log/user-data.log` |
| EFS non monté | mount target/SG | `mount | grep efs`, vérifier SG EFS 2049 depuis l'instance |
| CloudFront `403` | objet absent ou policy | Vérifier l'upload S3, attendre l'invalidation/cache, vérifier la bucket policy OAC |
| ASG ne scale pas | métriques absentes | Vérifier CloudWatch, les policies Target Tracking, les quotas |
| `terraform apply` échoue sur IAM | droits insuffisants | Utiliser un profil avec `IAMFullAccess` ou les permissions listées |
| `Error: creating ELB ... name` | nom déjà utilisé | Changer `project_name`/`environment` |
| `BucketAlreadyExists` | nom global déjà pris | Le suffixe aléatoire doit l'éviter ; relancer `terraform apply` |
| CloudFront très lent à créer | comportement normal | Attendre 10–15 min |
| `SSM start-session` échoue | agent/role/réseau | Vérifier le rôle IAM, le NAT, l'agent SSM |
| `docker pull` échoue | image/ECR login | Vérifier `frontend_image` / `backend_image`, les droits ECR, la région, le NAT |
| frontend `[emerg] host not found in upstream "backend"` | backend absent du réseau Docker | Démarrer `backend` (alias `backend`) **avant** `frontend` |
| backend en `Restarting` | `DATABASE_URL` absente | Prisma refuse de démarrer sans base : fournir une base, ou ne pas déployer le backend |

### Commandes de diagnostic utiles

```bash
# Sur une instance (via SSM)
sudo systemctl status nginx docker amazon-cloudwatch-agent
sudo docker ps -a
sudo docker logs app --tail 100
sudo tail -200 /var/log/user-data.log
sudo tail -200 /var/log/cloud-init-output.log
curl -v http://localhost/
df -h /mnt/efs
mount | grep efs
```

---

## 13. Nettoyage des ressources orphelines

En cas d'échec partiel :

```powershell
terraform state list
terraform state rm <resource>
```

Ou, plus sûr, corriger la cause puis relancer `terraform apply`.
Éviter `terraform destroy` partiel sans comprendre l'état.

---

## 14. Retour d'expérience — premier déploiement réel

> Déploiement effectué le 9 décembre 2026, compte AWS vierge (0 VPC, 0 instance),
> profil `default`, région `us-east-1`.

### 14.1 Ce que l'`apply` a produit

```
Apply complete! Resources: 70 added, 0 changed, 0 destroyed.
```

`terraform state list` renvoie **78 entrées** et non 70 : le state enregistre aussi
les **8 data sources** lues pendant le plan (`aws_ami.ubuntu`,
`aws_availability_zones.available`, `aws_caller_identity.current`, `aws_region.current`,
`aws_cloudfront_cache_policy.optimized`, deux `aws_iam_policy_document`, et
`aws_iam_policy_document.bastion_assume_role[0]`). Une data source est une
**lecture** d'un objet qui existait déjà ; elle n'a pas d'identifiant à détruire,
mais Terraform la mémorise pour savoir ce qu'il a consulté.

Sorties réellement obtenues (identifiant de compte masqué) :

| Sortie | Valeur |
|---|---|
| `app_url` / `alb_dns_name` | `http://webapp-ha-dev-alb-611023174.us-east-1.elb.amazonaws.com` |
| `cloudfront_domain_name` | `d1lfd0i9p9ypki.cloudfront.net` |
| `s3_bucket_name` | `webapp-ha-dev-assets-bcc587d8` |
| `efs_file_system_id` | `fs-0a25928fce3512d75` |
| `efs_access_point_id` | `fsap-0c7b5905f30baaac5` |
| `bastion_instance_id` | `i-0aadc7923b12b788b` |
| `launch_template_id` | `lt-09215b79168a53b18` |
| `ecr_repository_urls` | `frontend` et `backend` : `<compte>.dkr.ecr.us-east-1.amazonaws.com/webapp-ha-dev/<nom>` |
| `alerts_topic_arn` | `""` (aucun e-mail fourni → pas de topic SNS) |
| `eic_endpoint_id` | `""` (`enable_eic_endpoint = false`) |

Côté load balancer, les **2 cibles étaient `healthy`** :

```
i-0d3a7fce1164a47b9   port 80   healthy
i-066deaf8e173ccf9b   port 80   healthy
```

### 14.2 L'anomalie : « tout est vert, mais l'application n'est pas là »

`curl http://<alb>/` répondait **HTTP 200**, mais servait la page d'accueil
**par défaut de nginx** (« Welcome to nginx! »), et `curl http://<alb>/health`
répondait **HTTP 404**.

Autrement dit : l'infrastructure était intégralement créée, l'ALB distribuait
correctement le trafic sur les deux zones de disponibilité… et pourtant
**aucune des deux instances n'exécutait le `user_data`**.

**Pourquoi l'ALB ne l'a pas vu** : `health_check_path` vaut `"/"` par défaut
(`variables.tf`) et le `matcher` accepte `200-399`. La page par défaut de nginx
répond `200` sur `/`. Le health check validait donc une machine qui n'avait pas
l'application — un **faux positif** classique.

> **Leçon à retenir pour la soutenance** : un health check qui tape `/` ne prouve
> rien. Il faut une sonde dédiée (`/health`), servie par l'application et non par
> le serveur web par défaut. C'est le seul moyen de distinguer « la machine est
> vivante » de « l'application est prête ».

### 14.3 La cause racine, dans `/var/log/user-data.log`

```
+ command -v amazon-ssm-agent
+ curl -fsSL https://s3.amazonaws.com/ec2-downloads-windows/SSMAgent/latest/debian_amd64/amazon-ssm-agent.deb -o /tmp/amazon-ssm-agent.deb
+ dpkg -i /tmp/amazon-ssm-agent.deb
amazon-ssm-agent  3.3.4793.0  13349  latest/stable  aws-snap-publisher  classic
-> Amazon-ssm-agent is installed in this instance by snap, please use snap to update or uninstall.
dpkg: error processing archive /tmp/amazon-ssm-agent.deb (--install):
 new amazon-ssm-agent package pre-installation script subprocess returned error exit status 1
Failed to enable unit: Unit file amazon-ssm-agent.service does not exist.
```

Trois faits s'enchaînent :

1. **Sur Ubuntu 24.04, l'agent SSM est fourni en `snap`.** Le paquet `.deb`
   refuse donc de s'installer : son script de pré-installation détecte le snap
   et sort en erreur.
2. `command -v amazon-ssm-agent` avait renvoyé **faux** : la commande n'est pas
   dans le `PATH` à ce moment-là, donc le script a bien tenté l'installation
   `.deb` — qui a échoué.
3. `set -euxo pipefail` (ligne 2) **arrête le script à la première erreur non
   gérée**. La ligne suivante, `systemctl enable --now amazon-ssm-agent`, échoue
   aussi car l'unité systemd n'existe pas.

Résultat : le script meurt **ligne 35**, soit **avant** le montage EFS, Docker,
l'agent CloudWatch et — surtout — la configuration nginx (lignes 117 à 234).
D'où :

- `/etc/nginx/conf.d/` **vide** → pas de `app.conf`, pas de route `/health` ;
- `/etc/nginx/sites-enabled/default` **toujours présent** → c'est lui qui répond.

C'est aussi pour cela que la session SSM a pu être utilisée pour le diagnostic :
l'agent, lui, tournait — mais via le **snap** préinstallé par Canonical, pas via
le `.deb` du script.

### 14.4 Correctif

Le principe : **ne jamais laisser une étape optionnelle (agent de supervision,
CLI, outil de confort) faire échouer le script**, et **configurer l'application
d'abord**.

```bash
# Agent SSM : présent en snap sur Ubuntu 24.04, sinon .deb
if snap list amazon-ssm-agent >/dev/null 2>&1; then
  snap start amazon-ssm-agent || true
elif ! command -v amazon-ssm-agent >/dev/null 2>&1; then
  curl -fsSL "https://s3.amazonaws.com/ec2-downloads-windows/SSMAgent/latest/debian_amd64/amazon-ssm-agent.deb" \
    -o /tmp/amazon-ssm-agent.deb
  dpkg -i /tmp/amazon-ssm-agent.deb || true
fi
systemctl enable --now amazon-ssm-agent 2>/dev/null || true
```

Et, dans `variables.tf`, une sonde qui veut dire quelque chose :

```hcl
variable "health_check_path" {
  default = "/health"   # au lieu de "/"
}
```

Le même correctif s'applique au `user_data` du bastion (`bastion.tf`), qui
contient le même triplet `.deb` / `systemctl enable`.

### 14.5 Vérification après correctif

Sur une instance (via SSM) :

```bash
sudo tail -n 40 /var/log/user-data.log      # doit finir par « Bootstrap terminé »
sudo ls /etc/nginx/conf.d/                  # doit contenir app.conf
sudo ls /etc/nginx/sites-enabled/           # doit être vide
curl -s -o /dev/null -w '%{http_code}\n' http://localhost/health   # 200
```

Depuis le poste :

```powershell
curl.exe -s $(terraform output -raw app_url)/health          # healthy
curl.exe -s $(terraform output -raw app_url) | Select-String 'HAUTE DISPONIBILIT'
```

Et le test de répartition : deux appels successifs doivent renvoyer **deux ID
d'instance différents** (la page de démonstration les affiche).

### 14.6 Destruction

Une fois les preuves relevées :

```powershell
cd terraform
terraform destroy -auto-approve
```

À surveiller :

- **ECR** : une image poussée empêche la suppression du dépôt
  (`RepositoryNotEmptyException`) → `aws ecr delete-repository --force`
  ou `force_delete = true` dans `ecr.tf` ;
- **CloudFront** : la distribution met **10 à 15 minutes** à disparaître, c'est
  l'étape la plus lente — ne pas interrompre ;
- **S3** : le bucket contient un objet par défaut (`force_destroy = true` est
  nécessaire s'il y a des objets) ;
- **NAT gateway + EIP** : ce sont les seules ressources qui facturent à l'heure
  (~65 $/mois pour deux NAT) ; après destruction, vérifier qu'il ne reste
  aucune adresse IP élastique non associée.
