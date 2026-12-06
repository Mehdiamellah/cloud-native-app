# -----------------------------------------------------------------------------
# ALB : exposÃ© sur Internet (80 / 443)
# -----------------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name_prefix = "${local.name_prefix}-alb-"
  description = "ALB public - HTTP/HTTPS depuis Internet"
  vpc_id      = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-sg-alb"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group_rule" "alb_http_in" {
  type              = "ingress"
  from_port         = 80
  to_port           = 80
  protocol          = "tcp"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.alb.id
  description       = "HTTP public"
}

resource "aws_security_group_rule" "alb_https_in" {
  count = var.certificate_arn == "" ? 0 : 1

  type              = "ingress"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS public"
}

resource "aws_security_group_rule" "alb_to_app" {
  type                     = "egress"
  from_port                = var.web_port
  to_port                  = var.web_port
  protocol                 = "tcp"
  security_group_id        = aws_security_group.alb.id
  source_security_group_id = aws_security_group.app.id
  description              = "ALB vers nginx des instances applicatives"
}

# -----------------------------------------------------------------------------
# Instances applicatives : uniquement accessibles depuis l'ALB et le bastion
# -----------------------------------------------------------------------------
resource "aws_security_group" "app" {
  name_prefix = "${local.name_prefix}-app-"
  description = "Instances web privees - trafic ALB, SSH bastion, sorties"
  vpc_id      = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-sg-app"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group_rule" "app_from_alb" {
  type                     = "ingress"
  from_port                = var.web_port
  to_port                  = var.web_port
  protocol                 = "tcp"
  security_group_id        = aws_security_group.app.id
  source_security_group_id = aws_security_group.alb.id
  description              = "HTTP depuis ALB uniquement"
}

resource "aws_security_group_rule" "app_ssh_from_bastion" {
  count = var.enable_bastion ? 1 : 0

  type                     = "ingress"
  from_port                = 22
  to_port                  = 22
  protocol                 = "tcp"
  security_group_id        = aws_security_group.app.id
  source_security_group_id = aws_security_group.bastion[0].id
  description              = "SSH depuis le bastion"
}

resource "aws_security_group_rule" "app_egress_all" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.app.id
  description       = "Sorties - paquets, ECR, S3, CloudWatch, SSM"
}

# -----------------------------------------------------------------------------
# EFS : NFS (2049) uniquement depuis les instances applicatives
# -----------------------------------------------------------------------------
resource "aws_security_group" "efs" {
  name_prefix = "${local.name_prefix}-efs-"
  description = "EFS - NFS depuis les instances web"
  vpc_id      = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-sg-efs"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group_rule" "efs_nfs_from_app" {
  type                     = "ingress"
  from_port                = 2049
  to_port                  = 2049
  protocol                 = "tcp"
  security_group_id        = aws_security_group.efs.id
  source_security_group_id = aws_security_group.app.id
  description              = "NFS depuis les instances applicatives"
}

# -----------------------------------------------------------------------------
# Bastion : SSH restreint Ã  admin_cidr, sorties libres
# -----------------------------------------------------------------------------
resource "aws_security_group" "bastion" {
  count = var.enable_bastion ? 1 : 0

  name_prefix = "${local.name_prefix}-bastion-"
  description = "Bastion public - SSH restreint"
  vpc_id      = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-sg-bastion"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group_rule" "bastion_ssh_in" {
  count = var.enable_bastion && var.admin_cidr != "" ? 1 : 0

  type              = "ingress"
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = [var.admin_cidr]
  security_group_id = aws_security_group.bastion[0].id
  description       = "SSH depuis le CIDR administrateur"
}

resource "aws_security_group_rule" "bastion_egress_all" {
  count = var.enable_bastion ? 1 : 0

  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.bastion[0].id
  description       = "Sorties libres (SSM, mises a jour)"
}

# -----------------------------------------------------------------------------
# EC2 Instance Connect Endpoint : SSH sans clé persistante
# -----------------------------------------------------------------------------
resource "aws_security_group" "eic" {
  count = var.enable_eic_endpoint ? 1 : 0

  name_prefix = "${local.name_prefix}-eic-"
  description = "EC2 Instance Connect Endpoint"
  vpc_id      = aws_vpc.this.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-sg-eic"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group_rule" "eic_egress_ssh" {
  count = var.enable_eic_endpoint ? 1 : 0

  type                     = "egress"
  from_port                = 22
  to_port                  = 22
  protocol                 = "tcp"
  security_group_id        = aws_security_group.eic[0].id
  source_security_group_id = aws_security_group.app.id
  description              = "SSH vers les instances applicatives"
}

resource "aws_security_group_rule" "app_ssh_from_eic" {
  count = var.enable_eic_endpoint ? 1 : 0

  type                     = "ingress"
  from_port                = 22
  to_port                  = 22
  protocol                 = "tcp"
  security_group_id        = aws_security_group.app.id
  source_security_group_id = aws_security_group.eic[0].id
  description              = "SSH depuis EC2 Instance Connect Endpoint"
}

