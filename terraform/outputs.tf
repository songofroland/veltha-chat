output "static_ip" {
  description = "Reserved external IP. Create a DNS A record: <domain> -> this IP."
  value       = google_compute_address.ip.address
}

output "dns_record_needed" {
  description = "The DNS A record you must create for TLS + OAuth to work."
  value       = "${var.domain}  A  ${google_compute_address.ip.address}"
}

output "ssh_command" {
  description = "SSH in via IAP (no public port 22)."
  value       = "gcloud compute ssh clanker9000 --zone ${var.zone} --project ${var.project_id} --tunnel-through-iap"
}

output "assets_bucket" {
  description = "Private bucket holding compose assets + branding."
  value       = google_storage_bucket.assets.name
}

output "set_oauth_client_id_cmd" {
  description = "Run this to store your Google OAuth client ID."
  value       = "printf %s 'YOUR_CLIENT_ID' | gcloud secrets versions add ${local.secret_prefix}oauth-client-id --data-file=- --project ${var.project_id}"
}

output "set_oauth_client_secret_cmd" {
  value       = "printf %s 'YOUR_CLIENT_SECRET' | gcloud secrets versions add ${local.secret_prefix}oauth-client-secret --data-file=- --project ${var.project_id}"
  description = "Run this to store your Google OAuth client secret."
  sensitive   = true
}

output "set_firecrawl_key_cmd" {
  value       = "printf %s 'YOUR_FIRECRAWL_KEY' | gcloud secrets versions add ${local.secret_prefix}firecrawl-api-key --data-file=- --project ${var.project_id}"
  description = "Run this to store your Firecrawl-cloud API key."
  sensitive   = true
}

output "rerun_startup_cmd" {
  description = "After populating OAuth/Firecrawl secrets, re-run the startup script to pick them up (or reboot the VM)."
  value       = "gcloud compute ssh clanker9000 --zone ${var.zone} --project ${var.project_id} --tunnel-through-iap --command 'sudo google_metadata_script_runner startup'"
}
