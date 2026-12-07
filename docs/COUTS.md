# Estimation des coûts

> Estimations **indicatives** en **us-east-1**, tarifs on-demand, pour **730 heures/mois**.
> Les prix AWS évoluent : vérifier le [calculateur AWS](https://calculator.aws/).

---

## 1. Scénario par défaut (2 AZ, 2 instances, 2 NAT, bastion)

| Ressource | Quantité | Prix unitaire indicatif | Coût mensuel |
|---|---|---|---|
| EC2 `t3.micro` (app) | 2 | ~0,0104 $/h | ~15 $ |
| EC2 `t3.micro` (bastion) | 1 | ~0,0104 $/h | ~8 $ |
| EBS gp3 (app) | 2 × 20 Go | ~0,08 $/Go-mois | ~3 $ |
| EBS gp3 (bastion) | 8 Go | ~0,08 $/Go-mois | ~1 $ |
| ALB | 1 | ~0,0225 $/h + LCU | ~20–25 $ |
| NAT Gateway | 2 | ~0,045 $/h | ~66 $ |
| NAT data processing | variable | ~0,045 $/Go | ~2–5 $ |
| EFS (standard) | ~1 Go | ~0,30 $/Go-mois | ~1 $ |
| S3 (standard) | ~1 Go | ~0,023 $/Go-mois | ~1 $ |
| CloudFront | < 1 To | free tier / ~0,085 $/Go | ~0–2 $ |
| CloudWatch (4 alarmes + 1 dashboard) | — | — | **~0 $** (offre gratuite) |
| Métriques custom de l'agent (mémoire, disque) | ~6–12 | 0,30 $/métrique-mois au-delà de 10 | **0–0,60 $** |
| ECR | < 1 Go | ~0,10 $/Go-mois | ~1 $ |
| SNS | e-mails | quasi gratuit | ~0 $ |
| **Total estimé** | | | **~120–135 $/mois** |

---

## 2. Scénario économique (1 AZ, 1 instance, 1 NAT, pas de bastion)

| Ressource | Coût mensuel |
|---|---|
| EC2 `t3.micro` × 1 | ~8 $ |
| EBS 20 Go | ~2 $ |
| ALB | ~20–25 $ |
| NAT Gateway × 1 | ~33 $ |
| EFS + S3 + CloudFront | ~3 $ |
| CloudWatch | **~0 $** |
| **Total estimé** | **~70–75 $/mois** |

> Le NAT Gateway et l'ALB constituent l'essentiel du coût fixe.
> Pour une démo courte, déployer puis détruire le jour même.

---

## 3. Free Tier (12 premiers mois)

Le compte AWS peut couvrir une partie des coûts :

- **EC2** : 750 h/mois de `t2.micro` ou `t3.micro` (selon l'offre).
- **EBS** : 30 Go gp2/gp3.
- **S3** : 5 Go de stockage standard.
- **CloudFront** : 1 To de transfert sortant + 10 M requêtes/mois.
- **CloudWatch** : 10 alarmes, 10 métriques custom, 3 dashboards, métriques `AWS/*` gratuites.
- **ECR** : 500 Mo de stockage privé.

> **Ce qui n'est pas gratuit :** les **métriques custom** au-delà de 10 (`0,30 $/métrique-mois`) et l'**ingestion de logs** (`0,50 $/Go`). C'est pour cette raison que le projet **n'utilise pas** de VPC Flow Logs.

Attention : le **NAT Gateway**, l'**ALB** et les **EIP** ne sont pas couverts par le Free Tier.

---

## 4. Postes de coût détaillés

### NAT Gateway

- Facturé à l'heure (~0,045 $/h) **et** au Go traité (~0,045 $/Go).
- Deux NAT = ~66 $/mois rien qu'en heures.
- Alternative : `single_nat_gateway = true` divise ce poste par deux.
- Le **VPC Gateway Endpoint S3** évite de faire passer le trafic S3 par le NAT (gratuit).

### Application Load Balancer

- ~0,0225 $/h + LCU (LCU = unités de capacité).
- Pour un trafic de démo, ~20–25 $/mois.
- Un NLB serait moins cher mais moins adapté au HTTP applicatif.

### EFS

- ~0,30 $/Go-mois en Standard.
- Le cycle de vie vers Infrequent Access après 30 jours réduit le coût des données froides.
- Le débit `elastic` évite de provisionner à l'avance.

### S3

- ~0,023 $/Go-mois en Standard.
- Cycle de vie vers `STANDARD_IA` après 30 jours.
- Versioning : penser à la rétention des versions non courantes.

### CloudFront

- Free tier 1 To/mois la première année.
- Ensuite ~0,085 $/Go pour l'Amérique du Nord/Europe.
- `PriceClass_100` limite la diffusion aux zones les moins chères.

---

## 5. Optimisations

| Action | Économie |
|---|---|
| `single_nat_gateway = true` | ~33 $/mois |
| `enable_bastion = false` | ~8 $/mois |
| `asg_desired_capacity = 1` / `az_count = 2` | ~8 $/mois |
| `enable_cloudfront = false` | quelques $/mois (si peu de trafic) |
| `enable_ecr = false` (image Docker Hub) | ~1 $/mois |
| Détruire après la démo | 100 % |
| Utiliser des Spot Instances dans l'ASG | jusqu'à -70 % sur le calcul |

> Les optimisations ne doivent pas compromettre la démonstration de **haute disponibilité** :
> garder au moins 2 AZ et 2 instances pour la soutenance.

---

## 6. Rappel important

```powershell
cd C:\Users\thund\Desktop\projet-cloud\terraform
terraform destroy
```

Vérifier ensuite dans la console AWS :

- instances EC2 terminées ;
- NAT Gateways supprimés ;
- Elastic IPs libérées ;
- ALB supprimé ;
- bucket S3 supprimé ;
- distribution CloudFront désactivée/supprimée.

Un NAT Gateway ou une EIP oubliée continue de facturer.
