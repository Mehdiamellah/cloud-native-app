# Rapport de projet — Web Application Haute Disponibilité

> **À compléter** : nom des étudiants, groupe, date, encadrant, établissement.

---

## Page de garde

- **Titre** : Déploiement d'une application web haute disponibilité sur AWS avec Terraform
- **Module** : Cloud Computing — 5ᵉ année
- **Sujet** : n°2 — Web Application Haute Disponibilité
- **Groupe** : …
- **Étudiants** : …
- **Encadrant** : …
- **Date** : …
- **Dépôt / dossier** : `projet-cloud`

---

## 1. Introduction

### 1.1 Contexte

Présenter le besoin : une application web doit rester disponible malgré la panne d'une instance
ou d'une zone de disponibilité, tout en supportant la montée en charge et en protégeant les accès.

### 1.2 Objectifs

- Déployer un VPC Multi-AZ avec isolation réseau.
- Exposer l'application via un Application Load Balancer.
- Stocker les assets sur S3 + CloudFront et les fichiers partagés sur EFS.
- Piloter les instances EC2 avec un Auto Scaling Group.
- Automatiser l'ensemble avec Terraform.
- Mettre en place l'observabilité et la sécurité.

### 1.3 Périmètre

- Infrastructure AWS uniquement (l'application est fournie séparément et conteneurisée).
- Mono-région `us-east-1`.
- Pas de RDS, pas de WAF, pas de Route 53 dans cette version.

---

## 2. Étude théorique

### 2.1 Haute disponibilité

Définir : disponibilité, tolérance aux pannes, RTO/RPO, redondance, Multi-AZ, health checks.

### 2.2 Élasticité

Expliquer l'Auto Scaling, le Target Tracking, les métriques CPU et requêtes.

### 2.3 Séparation réseau

Expliquer les sous-réseaux publics/privés, le NAT, les Security Groups, le principe du moindre privilège.

### 2.4 Stockage

Comparer S3 (objet, durable, global) et EFS (POSIX, partagé, multi-AZ).
Expliquer CloudFront et OAC.

### 2.5 Infrastructure as Code

Intérêt de Terraform : reproductibilité, versionnement, revue, destruction contrôlée.

---

## 3. Architecture et conception

### 3.1 Schéma

Insérer le diagramme de `docs/ARCHITECTURE.md` (Mermaid ou capture).

### 3.2 Plan d'adressage

Reprendre le tableau : VPC `10.0.0.0/16`, subnets publics `10.0.1.0/24` et `10.0.2.0/24`,
subnets privés `10.0.11.0/24` et `10.0.12.0/24`.

### 3.3 Choix techniques

- EC2 + ASG plutôt qu'ECS Fargate : justification.
- ALB plutôt que NLB : justification.
- S3 + CloudFront + OAC : justification.
- EFS pour le partage POSIX : justification.
- Un NAT par AZ : justification haute disponibilité.

### 3.4 Matrice des flux

| Source | Destination | Port | Justification |
|---|---|---|---|
| Internet | ALB | 80/443 | Accès utilisateur |
| ALB | EC2 app | 80 | Reverse proxy nginx |
| EC2 app | EFS | 2049 | Stockage partagé |
| EC2 app | S3 | 443 | Assets |
| EC2 app | Internet | 443 | Paquets, ECR, SSM |
| Admin | Bastion / SSM | 22 / SSM | Exploitation |

---

## 4. Installation et configuration

### 4.1 Prérequis

Terraform, AWS CLI, credentials, région.

### 4.2 Configuration

Extrait de `terraform.tfvars` utilisé (sans secrets).

### 4.3 Déploiement

Commandes `terraform init`, `validate`, `plan`, `apply`.

### 4.4 Personnalisation

- `frontend_image` / `backend_image` pour l'application conteneurisée.
- `certificate_arn` pour HTTPS.
- `alarm_email` pour les alertes.
- `admin_cidr` pour SSH.

---

## 5. Réalisation technique

### 5.1 Réseau

Décrire `network.tf` : VPC, subnets, IGW, NAT, routes, endpoint S3.

### 5.2 Sécurité

Décrire `security-groups.tf`, les rôles IAM, IMDSv2, chiffrement.

### 5.3 Calcul

Décrire `compute.tf` : Launch Template, user_data, ASG, scaling policies.

### 5.4 Stockage

Décrire `efs.tf` et `s3-cloudfront.tf` : EFS access point, bucket privé, OAC, lifecycle.

### 5.5 Observabilité

Décrire `monitoring.tf` : 4 alarmes, dashboard, SNS. Justifier l'absence de Flow Logs (coût au Go ingéré).

---

## 6. Tests et résultats

### 6.1 Test de disponibilité

- URL de l'ALB : …
- Capture de la page avec deux IDs d'instance / AZ.
- Résultat : …

### 6.2 Test de failover

- Instance terminée : …
- Temps de remplacement : …
- État final de l'ASG : …
- Capture `describe-auto-scaling-groups`.

### 6.3 Test EFS

- Fichier écrit sur l'instance 1 : …
- Lecture sur l'instance 2 : …
- Conclusion : …

### 6.4 Test S3 + CloudFront

- Objet uploadé : …
- URL CloudFront : …
- Accès direct S3 : `403` attendu.
- Conclusion : …

### 6.5 Test de charge (optionnel)

- Outil : `ab`, `hey`, `k6` ou `locust`.
- Résultat : nombre d'instances avant/après, CPU.

### 6.6 Captures d'écran

Insérer les captures listées dans `docs/SOUTENANCE.md`.

---

## 7. Sécurité et bonnes pratiques

- Isolation réseau.
- IAM least privilege.
- Pas de secret dans le code.
- Chiffrement EBS/EFS/S3.
- IMDSv2.
- Bucket privé + OAC.
- SSH fermé par défaut.
- Journalisation.

---

## 8. Coûts

Reprendre `docs/COUTS.md` : scénario par défaut, scénario économique, optimisations.

---

## 9. Difficultés rencontrées

- …

## 10. Perspectives

- RDS Multi-AZ, WAF, Route 53, CI/CD, tests automatisés, multi-région.

## 11. Conclusion

Bilan : architecture résiliente, scalable et sécurisée, entièrement automatisée.
Compétences acquises : Terraform, VPC, ALB, ASG, EFS, S3, CloudFront, IAM, CloudWatch.

---

## Annexes

- A. Extrait des fichiers Terraform.
- B. Sorties `terraform output`.
- C. Captures d'écran.
- D. Commandes de démonstration.
- E. Bibliographie / documentation AWS.
