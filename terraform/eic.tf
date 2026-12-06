# -----------------------------------------------------------------------------
# EC2 Instance Connect Endpoint
# Permet un SSH vers les instances privées sans IP publique, sans bastion
# et sans clé persistante : AWS CLI génère une clé éphémère et l'envoie via IAM.
# -----------------------------------------------------------------------------
resource "aws_ec2_instance_connect_endpoint" "this" {
  count = var.enable_eic_endpoint ? 1 : 0

  subnet_id          = aws_subnet.private[0].id
  security_group_ids = [aws_security_group.eic[0].id]
  preserve_client_ip = false

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eic"
  })
}
