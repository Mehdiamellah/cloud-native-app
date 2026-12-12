# Intégration de l'application conteneurisée

Le dossier `app/` est volontairement vide : il est destiné à recevoir **votre application**.
L'infrastructure Terraform est déjà prête à l'exécuter dans Docker sur les instances EC2 privées.

---

## 1. Contrat attendu

Votre conteneur doit :

| Contrainte | Valeur |
|---|---|
| Écouter sur | frontend `0.0.0.0:80`, backend `0.0.0.0:3000` |
| Exposer un health check | `GET /health` → `200` (ou adapter `health_check_path`) |
| Écrire les fichiers persistants | `/data` (monté sur EFS) |
| Ne pas stocker d'état local | Le disque de l'instance est éphémère |
| Être sans état | Plusieurs réplicas tournent en parallèle |

---

## 2. Exemple de Dockerfile

```dockerfile
FROM node:20-alpine

WORKDIR /app
COPY package*.json ./
RUN npm ci --omit=dev
COPY . .

ENV PORT=80
EXPOSE 80

CMD ["node", "server.js"]
```

L'application doit écouter sur `0.0.0.0` et non `127.0.0.1`, sinon nginx ne pourra pas
la joindre depuis l'hôte.

---

## 3. Construire et pousser vers ECR

```powershell
cd C:\Users\thund\Desktop\projet-cloud\terraform
$repos    = terraform output -json ecr_repository_urls | ConvertFrom-Json
$registry = ($repos.frontend -split '/')[0]

aws ecr get-login-password --region us-east-1 |
  docker login --username AWS --password-stdin $registry

$sha = (git rev-parse --short HEAD)

docker build -t "$($repos.frontend):sha-$sha" ..\app\frontend
docker push "$($repos.frontend):sha-$sha"

docker build -t "$($repos.backend):sha-$sha" ..\app\backend
docker push "$($repos.backend):sha-$sha"
```

---

## 4. Configurer Terraform

Dans `terraform/terraform.tfvars` :

```hcl
frontend_image     = "<ecr>/<prefix>/frontend:sha-abc1234"
backend_image      = "<ecr>/<prefix>/backend:sha-abc1234"
frontend_host_port = 8080
backend_env = {
  NODE_ENV = "production"
}
```

> Le backend reçoit `-e` par `backend_env`. Aucun secret ici : voir §5.

Puis :

```powershell
terraform plan -out=tfplan
terraform apply tfplan
```

L'ASG effectue un **rolling update** via `instance_refresh`.

---

## 5. Variables d'environnement et secrets

- `backend_env` est injecté dans le `docker run` du backend via des arguments `-e`.
- Ces valeurs apparaissent dans le **user_data** et donc dans les métadonnées de l'instance.
- **Ne jamais y mettre de mot de passe, token ou clé.**
- Pour les secrets, utiliser :
  - **SSM Parameter Store** (le rôle d'instance peut lire `/${project_name}/${environment}/*`) ;
  - **AWS Secrets Manager** (ajouter la permission IAM correspondante) ;
  - un fichier `.env` récupéré au démarrage, jamais commité.

Exemple de récupération dans un script de démarrage :

```bash
aws ssm get-parameter --name "/webapp-ha/dev/db-password" \
  --with-decryption --query "Parameter.Value" --output text
```

---

## 6. Fichiers persistants

Le conteneur reçoit un volume :

```bash
-v /mnt/efs:/data
```

Utilisez `/data` pour :

- les uploads utilisateurs ;
- les fichiers générés ;
- les caches persistants ;
- éventuellement les données d'une base conteneurisée (déconseillé en multi-instances).

Pour les assets publics, préférez **S3 + CloudFront** : le rôle d'instance a déjà les droits
`GetObject`, `PutObject`, `DeleteObject` sur le bucket du projet.

---

## 7. Base de données

Le sujet n'impose pas de base managée. Trois options :

1. **RDS Multi-AZ** (recommandé pour la production) : ajouter un module Terraform RDS.
2. **Base conteneurisée sur une instance dédiée** (hors ASG) : monter EFS pour la persistance.
3. **Service externe** (Neon, Supabase, MongoDB Atlas, etc.).

> ⚠️ Une base conteneurisée sur **plusieurs** instances ASG n'est pas une architecture HA :
> chaque conteneur aurait sa propre copie des données. Utilisez une instance dédiée ou RDS.

---

## 8. Bonnes pratiques

- Image légère, taguée explicitement (`:1.0.0`, pas seulement `:latest`).
- Health check applicatif fiable.
- Logs sur `stdout`/`stderr` (récupérables via `docker logs`).
- Pas de secret dans l'image ni dans le dépôt Git.
- Scanner l'image (ECR scan on push est activé).
- Tester localement :

```powershell
docker build -t mon-app .
docker run --rm -p 8080:80 mon-app
Invoke-WebRequest http://localhost:8080
```
