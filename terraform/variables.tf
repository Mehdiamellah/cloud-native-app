variable "aws_region" {
  description = "Région AWS où déployer l'infrastructure."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Nom court du projet, utilisé comme préfixe de nommage."
  type        = string
  default     = "webapp-ha"

  validation {
    condition     = can(regex("^[a-z0-9-]{3,20}$", var.project_name))
    error_message = "project_name doit contenir entre 3 et 20 caractères (minuscules, chiffres, tirets)."
  }
}

variable "environment" {
  description = "Environnement de déploiement."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment doit être dev, staging ou prod."
  }
}

variable "vpc_cidr" {
  description = "Bloc CIDR du VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Nombre de zones de disponibilité utilisées (2 ou 3)."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count doit valoir 2 ou 3."
  }
}

variable "public_subnet_cidrs" {
  description = "CIDR des sous-réseaux publics (un par AZ)."
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
}

variable "private_subnet_cidrs" {
  description = "CIDR des sous-réseaux privés (un par AZ)."
  type        = list(string)
  default     = ["10.0.11.0/24", "10.0.12.0/24", "10.0.13.0/24"]
}

variable "single_nat_gateway" {
  description = "Utiliser un seul NAT Gateway (économie) au lieu d'un par AZ (haute disponibilité)."
  type        = bool
  default     = false
}

variable "enable_bastion" {
  description = "Bastion SSH optionnel. false par defaut : l'acces d'exploitation passe par SSM Session Manager, sans port 22 ni cle."
  type        = bool
  default     = false
}

variable "enable_eic_endpoint" {
  description = "EC2 Instance Connect Endpoint : SSH sans cle. Non utilise par defaut (cout ≈ 0,10 $/h par endpoint)."
  type        = bool
  default     = false
}

variable "admin_cidr" {
  description = "CIDR autorise en SSH sur le bastion. Ignore si enable_bastion = false (cas par defaut : SSM)."
  type        = string
  default     = ""

  validation {
    condition     = var.admin_cidr == "" || can(cidrhost(var.admin_cidr, 0))
    error_message = "admin_cidr doit être un CIDR valide, par exemple 203.0.113.10/32."
  }
}

variable "key_name" {
  description = "Paire de cles EC2 existante, utilisee seulement par le bastion optionnel. Vide = aucun SSH."
  type        = string
  default     = ""
}

variable "instance_type" {
  description = "Type d'instance EC2 pour les serveurs web."
  type        = string
  default     = "t3.micro"
}

variable "asg_min_size" {
  description = "Taille minimale de l'Auto Scaling Group."
  type        = number
  default     = 2
}

variable "asg_desired_capacity" {
  description = "Capacité désirée de l'Auto Scaling Group."
  type        = number
  default     = 2
}

variable "asg_max_size" {
  description = "Taille maximale de l'Auto Scaling Group."
  type        = number
  default     = 4
}

variable "web_port" {
  description = "Port HTTP exposé par nginx sur les instances et ciblé par l'ALB."
  type        = number
  default     = 80
}

variable "frontend_host_port" {
  description = "Port loopback de l'hôte sur lequel le conteneur frontend est publié (nginx de l'hôte fait le proxy)."
  type        = number
  default     = 8080
}

variable "frontend_image" {
  description = "Image Docker du frontend, qui écoute sur le port 80. Vide = page de démonstration statique, sans conteneur."
  type        = string
  default     = ""
}

variable "backend_image" {
  description = "Image Docker du backend, qui écoute sur le port 3000. Vide = aucun conteneur backend démarré."
  type        = string
  default     = ""
}

variable "backend_env" {
  description = "Variables d'environnement non sensibles du conteneur backend (NODE_ENV, PORT...). Elles finissent dans le user_data et dans le state : les secrets (DATABASE_URL, JWT_SECRET) sont lus dans SSM au demarrage, pas ici."
  type        = map(string)
  default     = {}
}

variable "health_check_path" {
  description = "Chemin de health check de l'ALB. Doit prouver l'application, pas seulement le serveur web."
  type        = string
  default     = "/health"
}

variable "certificate_arn" {
  description = "ARN du certificat ACM pour activer HTTPS sur l'ALB. Vide = HTTP uniquement."
  type        = string
  default     = ""
}

variable "enable_cloudfront" {
  description = "Créer une distribution CloudFront devant le bucket S3."
  type        = bool
  default     = true
}

variable "cloudfront_price_class" {
  description = "Classe de prix CloudFront."
  type        = string
  default     = "PriceClass_100"
}

variable "s3_cors_allowed_origins" {
  description = "Origines autorisées pour les uploads navigateur vers S3."
  type        = list(string)
  default     = ["*"]
}

variable "s3_force_destroy" {
  description = "Autoriser la suppression du bucket S3 même s'il contient des objets (pratique pour un lab)."
  type        = bool
  default     = true
}

variable "enable_ecr" {
  description = "Créer un dépôt ECR pour l'image de l'application."
  type        = bool
  default     = true
}

variable "enable_efs_backup" {
  description = "Activer les sauvegardes automatiques EFS (AWS Backup)."
  type        = bool
  default     = false
}

variable "enable_deletion_protection" {
  description = "Protection contre la suppression de l'ALB."
  type        = bool
  default     = false
}

variable "alarm_email" {
  description = "Adresse e-mail pour les alertes CloudWatch (vide = pas de SNS)."
  type        = string
  default     = ""
}

variable "tags" {
  description = "Tags supplémentaires à appliquer aux ressources."
  type        = map(string)
  default     = {}
}
