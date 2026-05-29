# Branding assets

The app name ("Clanker9000") is set via `APP_TITLE` and works with no files here.
To override the **logo and favicons**, drop files in this folder, then enable the
matching mounts in `compose/docker-compose.yml` (the commented `volumes` under the
`librechat` service) and redeploy.

Expected filenames (match LibreChat's asset names):

- `logo.svg`
- `favicon-32x32.png`
- `favicon-16x16.png`
- `apple-touch-icon-180x180.png`

After adding files:

1. `terraform apply` (re-uploads `branding/` to the assets bucket), then
2. re-run the VM startup so it pulls them and restarts:
   `gcloud compute ssh clanker9000 --zone <zone> --project <project> --tunnel-through-iap --command 'sudo google_metadata_script_runner startup'`

These files are not secret and are committed to the repo.
