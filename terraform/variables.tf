variable "project_id" {
  type        = string
  description = "ID of your EXISTING GCP project (you created veltha-chat-prod). Confirm the exact ID with: gcloud projects list"
}

variable "region" {
  type        = string
  description = "GCP region for the VM and disks."
  default     = "us-central1"
}

variable "zone" {
  type        = string
  description = "GCP zone for the VM."
  default     = "us-central1-a"
}

variable "machine_type" {
  type        = string
  description = "VM machine type. e2-small (2GB) is sized for ~2 users with SearXNG. Bump to e2-medium if it feels tight."
  default     = "e2-small"
}

variable "boot_disk_size_gb" {
  type        = number
  description = "Boot disk size in GB."
  default     = 20
}

variable "data_disk_size_gb" {
  type        = number
  description = "Persistent data disk size in GB. Holds Mongo/Meili/SearXNG volumes AND the bind-mounted containerd image store (see scripts/startup.sh step 4). Survives VM re-creation."
  default     = 50
}

variable "domain" {
  type        = string
  description = "Public hostname for the app. Caddy gets a TLS cert for this and it must be the Google OAuth redirect host."
  default     = "chat.veltha.ai"
}

variable "allowed_email_domain" {
  type        = string
  description = "Only Google accounts on this domain may sign in / register."
  default     = "veltha.ai"
}

variable "app_title" {
  type        = string
  description = "Display name shown in the UI header and browser tab."
  default     = "Clanker9000"
}

variable "iap_ssh_source_range" {
  type        = string
  description = "Source range allowed to reach SSH. Locked to Google's IAP TCP-forwarding range so SSH is only reachable via `gcloud compute ssh --tunnel-through-iap`."
  default     = "35.235.240.0/20"
}
