variable "region" {
  description = "AWS region"
  type        = string
  default     = "ap-south-1"
}

variable "project_name" {
  description = "Prefix used for naming resources"
  type        = string
  default     = "myapp"
}

variable "key_name" {
  description = "Name of an existing EC2 key pair (created via AWS CLI) in the same region"
  type        = string
}

variable "instance_type" {
  type    = string
  default = "t3.medium"
}

variable "root_volume_size" {
  description = "Root EBS volume size in GB"
  type        = number
  default     = 100
}

variable "ssh_cidr" {
  description = "CIDR allowed to SSH. Restrict this to your own IP, e.g. 203.0.113.10/32"
  type        = string
  default     = "0.0.0.0/0"
}

variable "app_port" {
  description = "Port your app listens on at the EC2 (CloudFront connects here over HTTP)"
  type        = number
  default     = 80
}

variable "ec2_path_pattern" {
  description = "CloudFront path pattern routed to the EC2 origin (S3 is the default behavior)"
  type        = string
  default     = "/api/*"
}

variable "eip_allocation_id" {
  description = "Allocation ID of your existing Elastic IP (eipalloc-xxxx) from the console"
  type        = string
}

variable "backend_images_bucket_name" {
  description = "Name of the S3 bucket for backend images (must be globally unique)"
  type        = string
  default     = "s3-backend-images"
}

variable "allowed_cidr" {
  description = "CIDR allowed on all ports. 0.0.0.0/0 = open to the whole internet; use your IP/32 to restrict"
  type        = string
  default     = "0.0.0.0/0"
}
