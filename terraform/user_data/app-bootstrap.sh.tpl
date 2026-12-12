#!/bin/bash
set -euxo pipefail

# Tout ce que le script affiche part dans /var/log/user-data.log et dans la console.
exec > >(tee /var/log/user-data.log | logger -t user-data -s 2>/dev/console) 2>&1

# En cas d'échec, on veut la ligne exacte, pas seulement le code de sortie.
trap 'echo "### ECHEC ligne $LINENO : $BASH_COMMAND"' ERR

export DEBIAN_FRONTEND=noninteractive

# cloud-init fournit un PATH minimal : /snap/bin n'y est pas.
# C'est ce qui a rendu l'agent SSM invisible et a cassé le premier déploiement.
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin"

echo "=== Bootstrap ${project_name}-${environment} ==="

step() { echo; echo "----- $* -----"; }
warn() { echo "ATTENTION: $*"; }
die() {
  echo "ERREUR FATALE: $*"
  exit 1
}

# -----------------------------------------------------------------------------
# 1. Paquets de base
#
# Deux commandes volontairement séparées :
#   - la première est critique : si elle échoue, l'instance ne sert à rien ;
#   - la seconde est optionnelle : un paquet absent des dépôts ne doit pas
#     tuer le script (c'est exactement l'erreur du 9 décembre).
# -----------------------------------------------------------------------------
step "Paquets de base"
apt-get update -y
apt-get install -y nginx docker.io jq curl unzip ca-certificates nfs-common stunnel4

apt-get install -y amazon-efs-utils || warn "amazon-efs-utils absent des dépôts apt"

# Repli si le paquet n'existe pas dans cette version d'Ubuntu.
# Le nom du binaire est vérifié juste après : c'est ça qui décide, pas le code retour.
if ! command -v mount.efs >/dev/null 2>&1; then
  warn "mount.efs absent, tentative via le script d'installation AWS"
  curl -fsSL "https://amazon-efs-utils.aws.com/efs-utils-installer.sh" -o /tmp/efs-utils.sh ||
    warn "téléchargement du client EFS impossible"
  if [ -s /tmp/efs-utils.sh ]; then
    sh /tmp/efs-utils.sh --install || warn "installation du client EFS échouée"
  fi
fi

# Sans client EFS, pas de stockage partagé : là, oui, on arrête tout.
command -v mount.efs >/dev/null 2>&1 || die "client EFS (mount.efs) introuvable"

# AWS CLI v2 : nécessaire pour ECR et SSM Parameter Store.
if ! command -v aws >/dev/null 2>&1; then
  curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip ||
    warn "téléchargement AWS CLI impossible"
  if [ -s /tmp/awscliv2.zip ]; then
    unzip -q /tmp/awscliv2.zip -d /tmp || warn "décompression AWS CLI échouée"
    /tmp/aws/install || warn "installation AWS CLI échouée"
  fi
fi

# -----------------------------------------------------------------------------
# 2. EFS : montage via point d'accès, avec retry le temps que les mount targets
#    soient joignables.
# -----------------------------------------------------------------------------
step "Montage EFS"
mkdir -p /mnt/efs

for attempt in $(seq 1 30); do
  if mount -t efs -o tls,accesspoint=${efs_access_point_id} ${efs_id}:/ /mnt/efs; then
    echo "EFS monté (tentative $attempt)"
    break
  fi
  echo "EFS non disponible, nouvelle tentative $attempt/30..."
  sleep 10
done

mountpoint -q /mnt/efs || die "impossible de monter EFS sur /mnt/efs"

grep -q "${efs_id}" /etc/fstab || \
  echo "${efs_id}:/ /mnt/efs efs _netdev,tls,accesspoint=${efs_access_point_id},nofail 0 0" >> /etc/fstab

mkdir -p /mnt/efs/uploads /mnt/efs/data

# -----------------------------------------------------------------------------
# 3. Docker
# -----------------------------------------------------------------------------
step "Docker"
systemctl enable --now docker
usermod -aG docker ubuntu || warn "usermod ubuntu dans le groupe docker impossible"

# -----------------------------------------------------------------------------
# 4. Agent SSM
#
# Règle : cette étape ne doit JAMAIS tuer le script.
# Elle est vérifiée à la fin par la présence réelle du processus, pas par un
# code retour. Sur Ubuntu 24.04 l'agent est livré en snap : systemctl ne le
# connaît pas, d'où les deux branches.
# -----------------------------------------------------------------------------
step "Agent SSM"
SSM_STATUS="absent"

if snap list amazon-ssm-agent >/dev/null 2>&1; then
  snap start amazon-ssm-agent >/dev/null 2>&1 || warn "snap start amazon-ssm-agent a échoué"
  SSM_STATUS="snap"
else
  if ! command -v amazon-ssm-agent >/dev/null 2>&1; then
    curl -fsSL "https://s3.amazonaws.com/ec2-downloads-windows/SSMAgent/latest/debian_amd64/amazon-ssm-agent.deb" \
      -o /tmp/amazon-ssm-agent.deb || warn "téléchargement de l'agent SSM impossible"
    if [ -s /tmp/amazon-ssm-agent.deb ]; then
      dpkg -i /tmp/amazon-ssm-agent.deb >/dev/null 2>&1 ||
        apt-get install -f -y >/dev/null 2>&1 ||
        warn "installation .deb de l'agent SSM refusée"
    fi
  fi
  if systemctl enable --now amazon-ssm-agent >/dev/null 2>&1; then
    SSM_STATUS="deb"
  fi
fi

sleep 5
if pgrep -f amazon-ssm-agent >/dev/null 2>&1; then
  SSM_STATUS="$SSM_STATUS (processus actif)"
else
  warn "agent SSM inactif : les sessions SSM ne fonctionneront pas"
  SSM_STATUS="$SSM_STATUS (processus inactif)"
fi
echo "SSM: $SSM_STATUS"

# -----------------------------------------------------------------------------
# 5. Agent CloudWatch
#
# Deuxième piège de la même famille que le SSM : le bloc écrivait un fichier
# dans /opt/aws/... même quand le paquet n'avait pas été installé. Ici, tout
# est conditionné par la présence réelle du binaire de contrôle.
# -----------------------------------------------------------------------------
step "Agent CloudWatch"
if ! command -v amazon-cloudwatch-agent-ctl >/dev/null 2>&1; then
  curl -fsSL "https://s3.amazonaws.com/amazoncloudwatch-agent/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb" \
    -o /tmp/amazon-cloudwatch-agent.deb || warn "téléchargement de l'agent CloudWatch impossible"
  if [ -s /tmp/amazon-cloudwatch-agent.deb ]; then
    dpkg -i -E /tmp/amazon-cloudwatch-agent.deb >/dev/null 2>&1 ||
      apt-get install -f -y >/dev/null 2>&1 ||
      warn "installation .deb de l'agent CloudWatch refusée"
  fi
fi

CW_CTL="/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl"
if [ -x "$CW_CTL" ]; then
  mkdir -p /opt/aws/amazon-cloudwatch-agent/etc
  cat > /opt/aws/amazon-cloudwatch-agent/etc/config.json <<'CWEOF'
{
  "agent": {
    "metrics_collection_interval": 60,
    "run_as_user": "root"
  },
  "metrics": {
    "namespace": "${project_name}/${environment}",
    "append_dimensions": {
      "InstanceId": "$${aws:InstanceId}",
      "AutoScalingGroupName": "$${aws:AutoScalingGroupName}"
    },
    "metrics_collected": {
      "mem": {
        "measurement": ["mem_used_percent"]
      },
      "disk": {
        "measurement": ["used_percent"],
        "resources": ["/", "/mnt/efs"]
      }
    }
  }
}
CWEOF
  "$CW_CTL" -a fetch-config -m ec2 -s \
    -c file:/opt/aws/amazon-cloudwatch-agent/etc/config.json ||
    warn "démarrage de l'agent CloudWatch échoué"
else
  warn "agent CloudWatch non installé : pas de métriques mémoire/disque"
fi

# -----------------------------------------------------------------------------
# 6. Métadonnées de l'instance (IMDSv2)
# -----------------------------------------------------------------------------
step "Métadonnées"
TOKEN=$(curl -sX PUT "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/meta-data/instance-id)
AZ=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/meta-data/placement/availability-zone)

# -----------------------------------------------------------------------------
# 7. Nginx : retirer le site par défaut d'Ubuntu
# -----------------------------------------------------------------------------
step "Nginx - nettoyage"
rm -f /etc/nginx/sites-enabled/default /etc/nginx/conf.d/default.conf
sed -i 's/ default_server//g' /etc/nginx/nginx.conf || true

%{ if frontend_image == "" ~}
# -----------------------------------------------------------------------------
# 8a. Aucune image fournie : page de démonstration statique
# -----------------------------------------------------------------------------
step "Page de démonstration"
cat > /var/www/html/index.html <<HTML
<!DOCTYPE html>
<html lang="fr">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Web App HA - ${project_name}</title>
  <style>
    body { font-family: system-ui, sans-serif; margin: 0; background: #0f172a; color: #e2e8f0; }
    .card { max-width: 780px; margin: 8vh auto; background: #1e293b; border-radius: 16px; padding: 32px; box-shadow: 0 20px 60px rgba(0,0,0,.4); }
    h1 { margin-top: 0; color: #38bdf8; }
    code { background: #0f172a; padding: 2px 6px; border-radius: 6px; }
    .badge { display: inline-block; background: #22c55e; color: #052e16; padding: 4px 10px; border-radius: 999px; font-weight: 700; }
    ul { line-height: 1.9; }
    .hint { margin-top: 24px; padding: 12px 16px; background: #0f172a; border-left: 4px solid #38bdf8; border-radius: 8px; }
  </style>
</head>
<body>
  <div class="card">
    <span class="badge">HAUTE DISPONIBILITÉ</span>
    <h1>${project_name} — ${environment}</h1>
    <p>Cette page est servie par une instance EC2 Ubuntu privée derrière un Application Load Balancer.</p>
    <ul>
      <li><strong>Instance :</strong> <code>$${INSTANCE_ID}</code></li>
      <li><strong>Zone de disponibilité :</strong> <code>$${AZ}</code></li>
      <li><strong>Région :</strong> <code>${aws_region}</code></li>
      <li><strong>EFS :</strong> <code>${efs_id}</code> monté sur <code>/mnt/efs</code></li>
      <li><strong>Bucket S3 :</strong> <code>${s3_bucket}</code></li>
      <li><strong>CloudFront :</strong> <code>${cloudfront_domain}</code></li>
    </ul>
    <div class="hint">
      Rafraîchissez plusieurs fois la page : l'ID d'instance et l'AZ doivent changer,
      ce qui prouve la répartition de charge Multi-AZ.
    </div>
  </div>
</body>
</html>
HTML

cat > /etc/nginx/conf.d/app.conf <<'NGINXEOF'
server {
    listen 80 default_server;
    server_name _;

    location = /health {
        access_log off;
        return 200 "healthy\n";
        add_header Content-Type text/plain;
    }

    location / {
        root /var/www/html;
        index index.html;
        try_files $uri $uri/ /index.html;
    }
}
NGINXEOF

%{ else ~}
# -----------------------------------------------------------------------------
# 8b. Application conteneurisée
#
# Point structurel à connaître : le nginx DU FRONTEND contient
#     proxy_pass http://backend:3000/;
# Nginx résout ce nom au chargement de sa configuration. Donc le conteneur
# backend doit exister AVANT le frontend, sur le même réseau Docker, avec
# l'alias "backend". Sinon le frontend refuse de démarrer :
#     [emerg] host not found in upstream "backend"
# -----------------------------------------------------------------------------
step "Réseau Docker"
docker network inspect app-net >/dev/null 2>&1 || docker network create app-net

step "Authentification ECR"
if aws ecr get-login-password --region ${aws_region} 2>/dev/null |
  docker login --username AWS --password-stdin ${ecr_registry} >/dev/null 2>&1; then
  echo "ECR: authentifié"
else
  warn "ECR: authentification impossible (image publique, ou IAM/nat à vérifier)"
fi

BACKEND_STATE="non demande"
%{ if backend_image != "" ~}
# -----------------------------------------------------------------------------
# 8b. Secrets applicatifs (SSM Parameter Store)
#
# Ce script ne contient aucune valeur sensible : seulement le NOM des deux
# parametres. L'instance les lit au demarrage avec son role IAM, qui autorise
# ssm:GetParameter sur /${project_name}/${environment}/*.
#
# Pourquoi un fichier et pas des -e :
#   -e "DATABASE_URL=..." met la valeur sur la ligne de commande du processus.
#   Le fichier evite ce passage par « ps ». A savoir pour rester honnete : Docker
#   enregistre l'environnement resolu dans la configuration du conteneur, donc
#   « docker inspect » affichera quand meme les valeurs. Le gain reel est
#   ailleurs : rien dans git, rien dans terraform.tfvars, rien dans le state,
#   rien dans le Launch Template.
#   /run est un tmpfs et le fichier est en 600 : il ne survit pas a l'arret de
#   l'instance.
#
# set +x : sans ça, le « set -x » du script ecrirait les valeurs en clair dans
# /var/log/user-data.log et dans la console.
# -----------------------------------------------------------------------------
step "Secrets SSM"
set +x
DB_PARAM="/${project_name}/${environment}/database-url"
JWT_PARAM="/${project_name}/${environment}/jwt-secret"

get_secret() {
  aws ssm get-parameter --name "$1" --with-decryption \
    --region ${aws_region} --query Parameter.Value --output text 2>/dev/null || true
}

DB_URL=$(get_secret "$DB_PARAM")
JWT_SECRET=$(get_secret "$JWT_PARAM")

[ -n "$DB_URL" ] || die "parametre SSM vide ou illisible : $DB_PARAM (role IAM ? nom ? region ?)"
[ -n "$JWT_SECRET" ] || die "parametre SSM vide ou illisible : $JWT_PARAM (role IAM ? nom ? region ?)"

install -d -m 700 /run/app
install -m 600 /dev/null /run/app/env
printf 'DATABASE_URL=%s\nJWT_SECRET=%s\n' "$DB_URL" "$JWT_SECRET" > /run/app/env
chmod 600 /run/app/env
set -x
echo "SSM: 2 valeurs chargees dans /run/app/env (600)"

step "Conteneur backend"
docker pull ${backend_image} || warn "pull de l'image backend impossible"
docker rm -f backend >/dev/null 2>&1 || true
docker run -d \
  --name backend \
  --restart unless-stopped \
  --network app-net \
  --network-alias backend \
  -v /mnt/efs:/data \
  --env-file /run/app/env \
%{ for key, value in backend_env ~}
  -e "${key}=${value}" \
%{ endfor ~}
  ${backend_image} || warn "démarrage du conteneur backend impossible"

# Le conteneur doit exister (pas forcément être sain) pour que le nom "backend"
# soit résolvable par le frontend.
sleep 3
BACKEND_STATE=$(docker inspect -f '{{.State.Status}}' backend 2>/dev/null || echo "absent")
echo "backend: $BACKEND_STATE"
if [ "$BACKEND_STATE" != "running" ]; then
  warn "backend non démarré — vérifier: docker logs backend"
  warn "cause la plus fréquente : DATABASE_URL absente (Prisma refuse de démarrer sans base)"
fi
%{ endif ~}

step "Conteneur frontend"
docker pull ${frontend_image} || die "pull de l'image frontend impossible"
docker rm -f frontend >/dev/null 2>&1 || true
docker run -d \
  --name frontend \
  --restart unless-stopped \
  --network app-net \
  -p 127.0.0.1:${frontend_host_port}:80 \
  ${frontend_image} || die "démarrage du conteneur frontend impossible"

sleep 3
FRONTEND_STATE=$(docker inspect -f '{{.State.Status}}' frontend 2>/dev/null || echo "absent")
[ "$FRONTEND_STATE" = "running" ] || die "conteneur frontend non démarré — vérifier: docker logs frontend"

# -----------------------------------------------------------------------------
# 9. Nginx de l'hôte : tout transmettre au conteneur frontend.
#
# /health est volontairement servi PAR LE CONTENEUR (proxy_pass vers "/").
# Une réponse 200 prouve donc : nginx de l'hôte -> conteneur -> nginx du conteneur.
# Ce n'est pas encore l'API : quand une base existera, on fera pointer
# health_check_path vers /api/health, qui traverse backend -> Postgres.
# -----------------------------------------------------------------------------
step "Nginx - configuration"
cat > /etc/nginx/conf.d/app.conf <<'NGINXEOF'
server {
    listen 80 default_server;
    server_name _;

    location = /health {
        access_log off;
        proxy_pass http://127.0.0.1:${frontend_host_port}/;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_connect_timeout 2s;
        proxy_read_timeout 5s;
    }

    location / {
        proxy_pass http://127.0.0.1:${frontend_host_port};
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_read_timeout 60s;
    }
}
NGINXEOF

%{ endif ~}

nginx -t
systemctl enable --now nginx
systemctl restart nginx

# -----------------------------------------------------------------------------
# 10. Vérification finale
#
# Sans cette section, « le script est passé » ne veut rien dire.
# C'est ce contrôle qui manquait le 9 décembre : l'instance était annoncée saine
# alors que nginx servait sa page par défaut.
# -----------------------------------------------------------------------------
step "Vérifications finales"
mountpoint -q /mnt/efs || die "EFS n'est plus monté"
echo "EFS: monté sur /mnt/efs"

docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}' || warn "docker ps a échoué"

HTTP_CODE="000"
for attempt in $(seq 1 10); do
  HTTP_CODE=$(curl -s -o /dev/null -w '%%{http_code}' --max-time 5 http://127.0.0.1/health || echo "000")
  if [ "$HTTP_CODE" = "200" ]; then
    break
  fi
  echo "health check: $HTTP_CODE (tentative $attempt/10)"
  sleep 3
done

if [ "$HTTP_CODE" != "200" ]; then
  die "l'application ne répond pas : GET http://127.0.0.1/health -> $HTTP_CODE"
fi
echo "health check: 200 OK"

echo
echo "=== Bootstrap terminé sur $INSTANCE_ID ($AZ) ==="
echo "SSM     : $SSM_STATUS"
echo "backend : $BACKEND_STATE"
echo "http    : $HTTP_CODE sur /health"
echo "log     : /var/log/user-data.log"
