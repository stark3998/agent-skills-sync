# ---------------------------------------------------------------- Key Vault (RBAC mode)

resource "azurerm_key_vault" "main" {
  name                = local.names.kv
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tenant_id           = var.tenant_id
  sku_name            = "standard"

  rbac_authorization_enabled    = true
  soft_delete_retention_days    = 7
  purge_protection_enabled      = false
  public_network_access_enabled = true

  tags = local.tags
}

locals {
  # Kebab-case Key Vault secret name -> env var read by app.config.Settings (UPPER_SNAKE).
  kv_secret_names = [
    "session-secret",
    "jwt-secret",
    "google-client-id",
    "google-client-secret",
    "google-ios-client-id",
    "google-maps-server-key",
    "google-maps-browser-key",
    "vapid-public-key",
    "vapid-private-key",
    "telegram-bot-token",
    "telegram-webhook-secret",
    "apns-key-p8",
    "apns-key-id",
    "apns-team-id",
    "tomtom-key",
    "aeroapi-key",
    "nps-key",
    "ticketmaster-key",
    "cotrip-key",
    "tripcheck-key",
    "wsdot-key",
    "udot-key",
    "idaho511-key",
    "ga511-key",
    "fl511-key",
    "tdot-key",
    "owner-email",
  ]

  kv_secret_env = { for s in local.kv_secret_names : s => upper(replace(s, "-", "_")) }
}

# Secret ENTRIES only. Real values are written out-of-band by scripts/set-secrets.ps1;
# Terraform never overwrites them (ignore_changes on value).
resource "azurerm_key_vault_secret" "app" {
  for_each = toset(local.kv_secret_names)

  name         = each.value
  value        = "unset"
  key_vault_id = azurerm_key_vault.main.id
  content_type = "text/plain"

  lifecycle {
    ignore_changes = [value, content_type, tags]
  }

  depends_on = [time_sleep.rbac_propagation]
}
