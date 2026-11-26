# ---------------------------------------------------------------- Cosmos DB (NoSQL, serverless)

resource "azurerm_cosmosdb_account" "main" {
  name                = local.names.cosmos
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  offer_type          = "Standard"
  kind                = "GlobalDocumentDB"

  # Entra ID (RBAC) only — no account keys.
  local_authentication_enabled  = false
  public_network_access_enabled = true
  minimal_tls_version           = "Tls12"

  capabilities {
    name = "EnableServerless"
  }

  consistency_policy {
    consistency_level = "Session"
  }

  geo_location {
    location          = azurerm_resource_group.main.location
    failover_priority = 0
  }

  tags = local.tags
}

resource "azurerm_cosmosdb_sql_database" "main" {
  name                = "roadtrip"
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.main.name
}

locals {
  # default_ttl = -1 on every container: TTL enabled, nothing expires unless a document sets its own
  # `ttl` (refresh tokens in `users`, ephemeral trip docs, cache entries).
  cosmos_containers = {
    users = { pk = "/id", ttl = -1 }
    trips = { pk = "/tripId", ttl = -1 }
    cache = { pk = "/key", ttl = -1 }
  }
}

resource "azurerm_cosmosdb_sql_container" "main" {
  for_each = local.cosmos_containers

  name                  = each.key
  resource_group_name   = azurerm_resource_group.main.name
  account_name          = azurerm_cosmosdb_account.main.name
  database_name         = azurerm_cosmosdb_sql_database.main.name
  partition_key_paths   = [each.value.pk]
  partition_key_version = 2
  default_ttl           = each.value.ttl

  indexing_policy {
    indexing_mode = "consistent"

    # (Cosmos always adds the /"_etag"/? exclusion itself; declaring it causes a perpetual diff.)
    included_path {
      path = "/*"
    }

    spatial_index {
      path = "/location/?"
    }

    spatial_index {
      path = "/point/?"
    }
  }
}

# ---------------------------------------------------------------- Storage (queue + uploads)

resource "azurerm_storage_account" "main" {
  name                     = local.names.storage
  location                 = azurerm_resource_group.main.location
  resource_group_name      = azurerm_resource_group.main.name
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = "LRS"

  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = false # Entra ID only
  default_to_oauth_authentication = true

  tags = local.tags
}

# Both created through the ARM management plane (storage_account_id), so no data-plane keys are needed.
resource "azurerm_storage_queue" "tasks" {
  name               = "tasks"
  storage_account_id = azurerm_storage_account.main.id
}

resource "azurerm_storage_container" "uploads" {
  name                  = "uploads"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"
}
