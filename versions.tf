terraform {
  required_version = ">= 1.2.0"

  required_providers {
    datadog = {
      source  = "DataDog/datadog"
      version = "~> 4.30"
    }

    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.13"
    }

    time = {
      source  = "hashicorp/time"
      version = ">= 0.9"
    }
  }
}
