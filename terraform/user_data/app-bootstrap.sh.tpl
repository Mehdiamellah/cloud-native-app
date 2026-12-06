#!/bin/bash
set -euxo pipefail

exec > >(tee /var/log/user-data.log | logger -t user-data -s 2>/dev/console) 2>&1

export DEBIAN_FRONTEND=noninteractive

echo "=== Bootstrap Ubuntu ${project_name}-${environment} ==="

# -----------------------------------------------------------------------------
# Paquets de base
# -----------------------------------------------------------------------------
apt-get update -y
apt-get install -y nginx docker.io jq curl unzip ca-certificates nfs-common stunnel4 ec2-instance-connect

# Client EFS officiel (pas de paquet apt dédié sur Ubuntu)
if ! command -v mount.efs >/dev/null 2>&1; then
  curl -fsSL "https://amazon-efs-utils.aws.com/efs-utils-installer.sh" -o /tmp/efs-utils-installer.sh
  sh /tmp/efs-utils-installer.sh --install
fi

# AWS CLI v2 (si absent de l'image)
if ! command -v aws >/dev/null 2>&1; then
  curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip
  unzip -q /tmp/awscliv2.zip -d /tmp
  /tmp/aws/install
fi

# Agent SSM (non préinstallé sur Ubuntu)
if ! command -v amazon-ssm-agent >/dev/null 2>&1; then
  curl -fsSL "https://s3.amazonaws.com/ec2-downloads-windows/SSMAgent/latest/debian_amd64/amazon-ssm-agent.deb" \
    -o /tmp/amazon-ssm-agent.deb
  dpkg -i /tmp/amazon-ssm-agent.deb || apt-get install -f -y
fi
systemctl enable --now amazon-ssm-agent

# CloudWatch Agent (dépôt officiel AWS pour Ubuntu)
if ! command -v amazon-cloudwatch-agent-ctl >/dev/null 2>&1; then
  curl -fsSL "https://s3.amazonaws.com/amazoncloudwatch-agent/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb" \
    -o /tmp/amazon-cloudwatch-agent.deb
  dpkg -i -E /tmp/amazon-cloudwatch-agent.deb || apt-get install -f -y
fi

# -----------------------------------------------------------------------------
# EFS : montage via point d'accès, avec retry le temps que les mount targets
# soient disponibles.
# -----------------------------------------------------------------------------
mkdir -p /mnt/efs

for attempt in $(seq 1 30); do
  if mount -t efs -o tls,accesspoint=${efs_access_point_id} ${efs_id}:/ /mnt/efs; then
    echo "EFS monté (tentative $attempt)"
    break
  fi
  echo "EFS non disponible, nouvelle tentative $attempt/30..."
  sleep 10
done

mountpoint -q /mnt/efs || {
  echo "ERREUR : impossible de monter EFS"
  exit 1
}

grep -q "${efs_id}" /etc/fstab || \
  echo "${efs_id}:/ /mnt/efs efs _netdev,tls,accesspoint=${efs_access_point_id},nofail 0 0" >> /etc/fstab

mkdir -p /mnt/efs/uploads /mnt/efs/data

# -----------------------------------------------------------------------------
# Docker
# -----------------------------------------------------------------------------
systemctl enable --now docker
usermod -aG docker ubuntu || true

# -----------------------------------------------------------------------------
# CloudWatch Agent
# -----------------------------------------------------------------------------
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

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/config.json

# -----------------------------------------------------------------------------
# Métadonnées de l'instance (IMDSv2)
# -----------------------------------------------------------------------------
TOKEN=$(curl -sX PUT "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/meta-data/instance-id)
AZ=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/meta-data/placement/availability-zone)

# -----------------------------------------------------------------------------
# Nginx
# -----------------------------------------------------------------------------
rm -f /etc/nginx/sites-enabled/default /etc/nginx/conf.d/default.conf
sed -i 's/ default_server//g' /etc/nginx/nginx.conf || true

%{ if app_image != "" ~}
# -----------------------------------------------------------------------------
# Application conteneurisée
# -----------------------------------------------------------------------------
aws ecr get-login-password --region ${aws_region} 2>/dev/null | \
  docker login --username AWS --password-stdin ${ecr_registry} || true

docker pull ${app_image}

docker rm -f app || true

docker run -d \
  --name app \
  --restart unless-stopped \
  -p 127.0.0.1:${app_host_port}:${app_container_port} \
  -v /mnt/efs:/data \
%{ for key, value in app_env ~}
  -e "${key}=${value}" \
%{ endfor ~}
  ${app_image}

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
        proxy_pass http://127.0.0.1:${app_host_port};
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

%{ else ~}
# -----------------------------------------------------------------------------
# Page de démonstration (aucune image applicative fournie)
# -----------------------------------------------------------------------------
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
%{ endif ~}

nginx -t
systemctl enable --now nginx
systemctl restart nginx

echo "=== Bootstrap terminé sur $INSTANCE_ID ($AZ) ==="
