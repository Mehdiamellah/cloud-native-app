output "aws_region" {
  description = "Région AWS déployée."
  value       = var.aws_region
}

output "vpc_id" {
  description = "ID du VPC."
  value       = aws_vpc.this.id
}

output "public_subnet_ids" {
  description = "IDs des sous-réseaux publics (ALB, NAT, bastion)."
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "IDs des sous-réseaux privés (instances applicatives, EFS)."
  value       = aws_subnet.private[*].id
}

output "alb_dns_name" {
  description = "Nom DNS public de l'Application Load Balancer."
  value       = aws_lb.this.dns_name
}

output "app_url" {
  description = "URL d'accès à l'application."
  value       = var.certificate_arn == "" ? "http://${aws_lb.this.dns_name}" : "https://${aws_lb.this.dns_name}"
}

output "cloudfront_domain_name" {
  description = "Nom de domaine CloudFront pour les assets S3."
  value       = try(aws_cloudfront_distribution.this[0].domain_name, "")
}

output "s3_bucket_name" {
  description = "Nom du bucket S3 des assets."
  value       = aws_s3_bucket.assets.bucket
}

output "efs_file_system_id" {
  description = "ID du système de fichiers EFS."
  value       = aws_efs_file_system.this.id
}

output "efs_access_point_id" {
  description = "ID du point d'accès EFS utilisé par l'application."
  value       = aws_efs_access_point.app.id
}

output "autoscaling_group_name" {
  description = "Nom de l'Auto Scaling Group."
  value       = aws_autoscaling_group.app.name
}

output "launch_template_id" {
  description = "ID du Launch Template."
  value       = aws_launch_template.app.id
}

output "bastion_instance_id" {
  description = "ID de l'instance bastion (vide si désactivé)."
  value       = try(aws_instance.bastion[0].id, "")
}

output "eic_endpoint_id" {
  description = "ID de l'EC2 Instance Connect Endpoint (vide si désactivé)."
  value       = try(aws_ec2_instance_connect_endpoint.this[0].id, "")
}

output "ssm_connect_command" {
  description = "Commande a lancer pour ouvrir une session SSM sur une instance de l'ASG (choix interactif)."
  value       = ".\\scripts\\ssm-connect.ps1"
}

output "ssm_start_session_command" {
  description = "Modele de commande SSM. Remplacer <INSTANCE_ID> par un ID d'instance de l'ASG."
  value       = "aws ssm start-session --target <INSTANCE_ID> --region ${var.aws_region}"
}

output "ecr_repository_urls" {
  description = "URL des dépôts ECR, indexées par nom : frontend, backend (vide si ECR désactivé)."
  value       = { for name, repo in aws_ecr_repository.app : name => repo.repository_url }
}

output "cloudwatch_dashboard_url" {
  description = "URL du dashboard CloudWatch."
  value       = "https://${var.aws_region}.console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards:name=${aws_cloudwatch_dashboard.this.dashboard_name}"
}

output "alerts_topic_arn" {
  description = "ARN du topic SNS d'alertes (vide si pas d'e-mail)."
  value       = try(aws_sns_topic.alerts[0].arn, "")
}
