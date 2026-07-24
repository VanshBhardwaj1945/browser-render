variable "region" {
  type    = string
  default = "us-east-1"
}

variable "project" {
  type    = string
  default = "render-service"
}

# shared-secret for the internal phase; lives in terraform.tfvars (gitignored)
# and gets mirrored into the CF worker as a secret binding on the tracker side
variable "render_secret" {
  type      = string
  sensitive = true
}

# repo allowed to assume the CI deploy role via GitHub OIDC
variable "github_repo" {
  type    = string
  default = "VanshBhardwaj1945/browser-render" # OIDC trust is scoped to THIS repo's main branch
}

variable "log_retention_days" {
  type    = number
  default = 14 # keep CloudWatch storage ~free
}
