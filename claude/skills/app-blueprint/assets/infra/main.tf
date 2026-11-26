data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  sfx = random_string.suffix.result

  tags = {
    project = "roadtrip-copilot"
    owner   = "jatmadan"
  }

  # Names (global uniqueness via random suffix where required).
  names = {
    law       = "${var.prefix}-law"
    appi      = "${var.prefix}-appi"
    acr       = "${var.prefix}acr${local.sfx}"
    uami      = "${var.prefix}-uami"
    cosmos    = "${var.prefix}-cosmos-${local.sfx}"
    storage   = "${var.prefix}st${local.sfx}"
    webpubsub = "${var.prefix}-wps-${local.sfx}"
    acs       = "${var.prefix}-acs-${local.sfx}"
    email     = "${var.prefix}-email-${local.sfx}"
    kv        = "${var.prefix}-kv-${local.sfx}"
    cae       = "${var.prefix}-cae"
    web       = "${var.prefix}-web"
    scheduler = "${var.prefix}-scheduler"
    worker    = "${var.prefix}-worker"
  }

  deployer_object_id  = data.azurerm_client_config.current.object_id
  developer_object_id = var.developer_object_id != "" ? var.developer_object_id : local.deployer_object_id
}

resource "azurerm_resource_group" "main" {
  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}

# ---------------------------------------------------------------- observability

resource "azurerm_log_analytics_workspace" "main" {
  name                = local.names.law
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 1
  tags                = local.tags
}

resource "azurerm_application_insights" "main" {
  name                = local.names.appi
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
  tags                = local.tags
}

# ---------------------------------------------------------------- registry

resource "azurerm_container_registry" "main" {
  name                = local.names.acr
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.tags
}

# ---------------------------------------------------------------- identity used by every workload

resource "azurerm_user_assigned_identity" "app" {
  name                = local.names.uami
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}
