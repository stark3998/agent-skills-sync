variable "subscription_id" {
  description = "Azure subscription to deploy into."
  type        = string
  default     = "c49edb83-3b90-4a88-9fed-6b622851c4a6"
}

variable "tenant_id" {
  description = "Entra ID tenant."
  type        = string
  default     = "c8a8cdf0-9270-446b-9930-3d017bf24220"
}

variable "location" {
  description = "Azure region for all resources."
  type        = string
  default     = "eastus2"
}

variable "resource_group_name" {
  type    = string
  default = "rg-roadtrip-copilot"
}

variable "prefix" {
  description = "Short name prefix for all resources."
  type        = string
  default     = "rtc"
}

variable "owner_email" {
  description = "Budget alert recipient."
  type        = string
  default     = "you@example.com"
}

variable "budget_amount" {
  description = "Monthly budget (USD) for the resource group."
  type        = number
  default     = 100
}

variable "budget_start_date" {
  description = "Budget start (first day of a month, RFC3339). Ignored after creation."
  type        = string
  default     = "2026-11-01T00:00:00Z"
}

# ---------------------------------------------------------------- identities

variable "developer_object_id" {
  description = <<-EOT
    Entra object id of the developer who needs data-plane access for local dev (az login).
    Empty = the identity running Terraform. Set explicitly when Terraform runs from CI
    (e.g. TF_VAR_developer_object_id) so the developer's grants are not replaced by the CI principal.
  EOT
  type        = string
  default     = ""
}

variable "developer_principal_type" {
  description = "Principal type of developer_object_id (User | ServicePrincipal | Group)."
  type        = string
  default     = "User"
}

# ---------------------------------------------------------------- Foundry (existing, NOT managed here)

variable "foundry_account_id" {
  description = "Existing Microsoft Foundry (AIServices) account. Only role assignments are added to it."
  type        = string
  default     = "/subscriptions/c49edb83-3b90-4a88-9fed-6b622851c4a6/resourceGroups/dapa-ai/providers/Microsoft.CognitiveServices/accounts/dapa"
}

variable "foundry_project_endpoint" {
  type    = string
  default = "https://dapa.services.ai.azure.com/api/projects/dapa"
}

variable "foundry_model" {
  type    = string
  default = "gpt-6.1-sol"
}

# ---------------------------------------------------------------- iOS push

variable "apns_bundle_id" {
  description = "iOS app bundle id (APNs topic + universal links)."
  type        = string
  default     = "com.jatmadan.roadtrip"
}

variable "apns_use_sandbox" {
  description = "Default APNs environment for tokens that don't declare one (TestFlight builds use production)."
  type        = bool
  default     = false
}

# ---------------------------------------------------------------- Web PubSub

variable "webpubsub_sku" {
  description = "Free_F1 (one per subscription) or Standard_S1 if the free slot is taken."
  type        = string
  default     = "Free_F1"

  validation {
    condition     = contains(["Free_F1", "Standard_S1", "Premium_P1"], var.webpubsub_sku)
    error_message = "webpubsub_sku must be Free_F1, Standard_S1 or Premium_P1."
  }
}

# ---------------------------------------------------------------- Container Apps

variable "app_image" {
  description = <<-EOT
    Container image for the web app and jobs. CI passes <acr>.azurecr.io/roadtrip-copilot:<git-sha>.
    The default is Microsoft's quickstart placeholder (only used for the very first apply).
  EOT
  type        = string
  default     = "mcr.microsoft.com/k8se/quickstart:latest"
}

variable "app_port" {
  description = "Container port. Placeholder image = 80; the real image (uvicorn) = 8000."
  type        = number
  default     = 80
}

variable "revision_suffix" {
  description = "Optional revision suffix (CI passes the short git SHA for traceability)."
  type        = string
  default     = null
}

variable "web_min_replicas" {
  description = "Minimum web replicas (0 = scale to zero, cheapest)."
  type        = number
  default     = 0
}

variable "web_max_replicas" {
  type    = number
  default = 3
}

variable "custom_base_url" {
  description = <<-EOT
    BASE_URL for links sent outside a request (notifications, the Telegram webhook), e.g. https://<custom domain>.
    CI passes the PUBLIC_BASE_URL repo variable. Empty = https://rtc-web.<env default domain>. Request-time links and
    redirects never use it: they follow the host the client used.
  EOT
  type        = string
  default     = ""

  validation {
    condition     = var.custom_base_url == "" || can(regex("^https://[A-Za-z0-9.-]+(:[0-9]+)?/?$", var.custom_base_url))
    error_message = "custom_base_url must be empty or https://<host>[:port] (no path)."
  }
}

variable "deploy_jobs" {
  description = "Create the scheduler/worker Container Apps Jobs (requires the real app image)."
  type        = bool
  default     = false
}
