# ---------------------------------------------------------
# 1. EC2 (t3.medium, 100 GB) + Security Group + Elastic IP
#    Key pair is created beforehand with AWS CLI (var.key_name)
# ---------------------------------------------------------
data "aws_vpc" "default" {
  default = true
}

# Latest Ubuntu 26.04 LTS (official Canonical AMI via SSM parameter)
data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/26.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

# AWS managed prefix list of CloudFront origin-facing IPs
data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_security_group" "ec2" {
  name        = "${var.project_name}-ec2-sg"
  description = "All inbound ports open"
  vpc_id      = data.aws_vpc.default.id

  # All ports open (TCP/UDP/ICMP) only from var.allowed_cidr (set this to your IP/32)
  ingress {
    description = "All traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.allowed_cidr]
  }

  # CloudFront -> EC2 on app_port only
  ingress {
    description     = "CloudFront origin-facing"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    prefix_list_ids = [data.aws_ec2_managed_prefix_list.cloudfront.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_instance" "this" {
  ami                    = data.aws_ssm_parameter.ubuntu.value
  instance_type          = var.instance_type
  key_name               = var.key_name
  vpc_security_group_ids = [aws_security_group.ec2.id]

  root_block_device {
    volume_size           = var.root_volume_size
    volume_type           = "gp3"
    delete_on_termination = true
    encrypted             = true
  }

  tags = {
    Name = "${var.project_name}-ec2"
  }
}

# Existing Elastic IP (already allocated in the console) - looked up by allocation ID
data "aws_eip" "existing" {
  id = var.eip_allocation_id
}

resource "aws_eip_association" "this" {
  instance_id   = aws_instance.this.id
  allocation_id = data.aws_eip.existing.id
}

# ---------------------------------------------------------
# 3. S3 bucket (private, served only through CloudFront OAC)
# ---------------------------------------------------------
resource "random_id" "suffix" {
  byte_length = 4
}

resource "aws_s3_bucket" "this" {
  bucket = "${var.project_name}-assets-${random_id.suffix.hex}"
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------------------------------------------------------
# 4. CloudFront (S3 origin + EC2 origin + behaviors)
# ---------------------------------------------------------
resource "aws_cloudfront_origin_access_control" "s3" {
  name                              = "${var.project_name}-s3-oac"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# AWS managed policies
locals {
  cache_policy_optimized   = "658327ea-f89d-4fab-a63d-7e88639e58f6" # CachingOptimized
  cache_policy_disabled    = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" # CachingDisabled
  origin_req_all_no_host   = "b689b0a8-53d0-40ab-baf2-68738e2966ac" # AllViewerExceptHostHeader
  origin_req_cors_s3       = "88a5eaf4-2fd4-4709-b370-b4c650ea3fcf" # Managed-CORS-S3Origin
  s3_origin_id             = "s3-origin"
  ec2_origin_id            = "ec2-origin"
}

# Custom cache policy: like CachingOptimized, but the Origin header is part of the
# cache key so CORS headers from S3 are cached correctly per origin.
resource "aws_cloudfront_cache_policy" "s3_cors" {
  name        = "${var.project_name}-s3-cors-cache"
  comment     = "Caching for S3 static files with Origin in the cache key"
  default_ttl = 86400
  max_ttl     = 31536000
  min_ttl     = 1

  parameters_in_cache_key_and_forwarded_to_origin {
    enable_accept_encoding_gzip   = true
    enable_accept_encoding_brotli = true

    cookies_config {
      cookie_behavior = "none"
    }
    query_strings_config {
      query_string_behavior = "none"
    }
    headers_config {
      header_behavior = "whitelist"
      headers {
        items = ["Origin"]
      }
    }
  }
}

resource "aws_cloudfront_distribution" "this" {
  enabled         = true
  comment         = "${var.project_name} distribution"
  is_ipv6_enabled = true
  price_class     = "PriceClass_All"

  # Origin 1: S3
  origin {
    origin_id                = local.s3_origin_id
    domain_name              = aws_s3_bucket.this.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.s3.id
  }

  # Origin 2: EC2 (CloudFront needs a DNS name, so we use the Elastic IP's public DNS)
  origin {
    origin_id   = local.ec2_origin_id
    domain_name = data.aws_eip.existing.public_dns

    custom_origin_config {
      http_port              = var.app_port
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # Default behavior -> S3 (static files, cached)
  default_cache_behavior {
    target_origin_id         = local.s3_origin_id
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD", "OPTIONS"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = aws_cloudfront_cache_policy.s3_cors.id
    origin_request_policy_id = local.origin_req_cors_s3 # forwards Origin + CORS request headers to S3
    compress                 = true
  }

  # Ordered behavior -> EC2 for /api/* (dynamic, no caching)
  ordered_cache_behavior {
    path_pattern             = var.ec2_path_pattern
    target_origin_id         = local.ec2_origin_id
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = local.cache_policy_disabled
    origin_request_policy_id = local.origin_req_all_no_host
    compress                 = true
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

# ---------------------------------------------------------
# 5. Second S3 bucket for backend images (private, no CloudFront)
# ---------------------------------------------------------
resource "aws_s3_bucket" "backend_images" {
  bucket = var.backend_images_bucket_name
}

resource "aws_s3_bucket_public_access_block" "backend_images" {
  bucket                  = aws_s3_bucket.backend_images.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Allow only this CloudFront distribution to read the bucket
data "aws_iam_policy_document" "s3_cf" {
  statement {
    sid       = "AllowCloudFrontRead"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.this.arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.this.arn]
    }
  }
}

# CORS for the S3 bucket (allows the CloudFront domain)
resource "aws_s3_bucket_cors_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  cors_rule {
    allowed_headers = ["*"]
    allowed_methods = ["GET", "HEAD"]
    allowed_origins = ["https://${aws_cloudfront_distribution.this.domain_name}"]
    expose_headers  = []
    max_age_seconds = 3000
  }
}

resource "aws_s3_bucket_policy" "this" {
  bucket     = aws_s3_bucket.this.id
  policy     = data.aws_iam_policy_document.s3_cf.json
  depends_on = [aws_s3_bucket_public_access_block.this]
}
