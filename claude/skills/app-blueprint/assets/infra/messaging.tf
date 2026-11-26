# ---------------------------------------------------------------- Azure Web PubSub (realtime)

resource "azurerm_web_pubsub" "main" {
  name                = local.names.webpubsub
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = var.webpubsub_sku
  capacity            = 1

  local_auth_enabled            = false # Entra ID only
  aad_auth_enabled              = true
  public_network_access_enabled = true

  tags = local.tags
}

# ---------------------------------------------------------------- Azure Communication Services (email)

resource "azurerm_communication_service" "main" {
  name                = local.names.acs
  resource_group_name = azurerm_resource_group.main.name
  data_location       = "United States"
  tags                = local.tags
}

resource "azurerm_email_communication_service" "main" {
  name                = local.names.email
  resource_group_name = azurerm_resource_group.main.name
  data_location       = "United States"
  tags                = local.tags
}

resource "azurerm_email_communication_service_domain" "managed" {
  name              = "AzureManagedDomain" # required name for Azure-managed domains
  email_service_id  = azurerm_email_communication_service.main.id
  domain_management = "AzureManaged"
  tags              = local.tags
}

resource "azurerm_communication_service_email_domain_association" "main" {
  communication_service_id = azurerm_communication_service.main.id
  email_service_domain_id  = azurerm_email_communication_service_domain.managed.id
}

locals {
  acs_endpoint     = "https://${azurerm_communication_service.main.hostname}"
  acs_email_sender = "DoNotReply@${azurerm_email_communication_service_domain.managed.mail_from_sender_domain}"
}
