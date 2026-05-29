terraform {
  required_version = ">= 1.6.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }

  # Remote state in GCS, shared by the team.
  # The bucket is created once during bootstrap (see README "Bootstrap the
  # state bucket"), then pass it at init time:
  #   terraform init -backend-config="bucket=<your-tf-state-bucket>"
  backend "gcs" {
    prefix = "clanker9000/state"
  }
}
