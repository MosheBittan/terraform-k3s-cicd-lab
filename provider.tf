terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Stay on 5.x; 6.x currently breaks on S3 bucket tag reads
    }
  }
}

provider "aws" {
  region = "us-east-1"

  # skip_metadata_api_check    = true
  # skip_requesting_account_id = true
  # s3_use_path_style          = true
}
