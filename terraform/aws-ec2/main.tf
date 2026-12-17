terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "ap-south-1"
}

variable "ami_id" {
  type = string
}

variable "subnet_id" {
  type = string
}

variable "vm_name" {
  type    = string
  default = "semaphore-demo-vm"
}

variable "instance_type" {
  type    = string
  default = "t3.micro"

  validation {
    condition = contains(
      ["t3.micro", "t3.small", "t3.medium"],
      var.instance_type
    )
    error_message = "Select an approved instance type."
  }
}

data "aws_subnet" "demo" {
  id = var.subnet_id
}

resource "aws_security_group" "demo" {
  name_prefix = "semaphore-demo-"
  description = "Isolated Semaphore demo VM"
  vpc_id      = data.aws_subnet.demo.vpc_id

  ingress = []
  egress  = []

  tags = {
    Name    = "semaphore-demo-sg"
    Purpose = "Semaphore-Demo"
  }
}

resource "aws_instance" "demo" {
  ami                         = var.ami_id
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [aws_security_group.demo.id]
  associate_public_ip_address = false

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted             = true
    delete_on_termination = true
  }

  metadata_options {
    http_tokens = "required"
  }

  credit_specification {
    cpu_credits = "standard"
  }

  tags = {
    Name      = var.vm_name
    ManagedBy = "Semaphore UI"
    Purpose   = "Semaphore-Demo"
  }
}

output "instance_id" {
  value = aws_instance.demo.id
}

output "private_ip" {
  value = aws_instance.demo.private_ip
}

output "instance_type" {
  value = aws_instance.demo.instance_type
}
