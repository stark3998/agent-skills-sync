# Least-privilege RBAC. Everything the app does in Azure goes through the single UAMI;
# the developer gets matching data-plane roles so local dev works with `az login`.

locals {
  role_def_prefix = "/subscriptions/${var.subscription_id}/providers/Microsoft.Authorization/roleDefinitions"

  uami_roles = {
    acr_pull = {
      scope = azurerm_container_registry.main.id
      role  = "AcrPull"
    }
    kv_secrets_user = {
      scope = azurerm_key_vault.main.id
      role  = "Key Vault Secrets User"
    }
    queue_data = {
      scope = azurerm_storage_account.main.id
      role  = "Storage Queue Data Contributor"
    }
    blob_data = {
      scope = azurerm_storage_account.main.id
      role  = "Storage Blob Data Contributor"
    }
    webpubsub_owner = {
      scope = azurerm_web_pubsub.main.id
      role  = "Web PubSub Service Owner"
    }
    acs_email = {
      # Lets the app send email via ACS with managed identity (no connection string).
      scope = azurerm_communication_service.main.id
      role  = "Communication and Email Service Owner"
    }
  }

  # Role GUIDs (display names change: "Azure AI User" is now shown as "Foundry User").
  foundry_roles = {
    azure_ai_user              = "53ca6127-db72-4b80-b1b0-d745d6d5456d"
    cognitive_services_oai_usr = "5e0bd9bd-7b93-4f28-af87-19fc36ad61bd"
  }

  developer_roles = {
    queue_data = {
      scope = azurerm_storage_account.main.id
      role  = "Storage Queue Data Contributor"
    }
    blob_data = {
      scope = azurerm_storage_account.main.id
      role  = "Storage Blob Data Contributor"
    }
    webpubsub_owner = {
      scope = azurerm_web_pubsub.main.id
      role  = "Web PubSub Service Owner"
    }
  }

  cosmos_data_contributor = "${azurerm_cosmosdb_account.main.id}/sqlRoleDefinitions/00000000-0000-0000-0000-000000000002"
}

# ---------------------------------------------------------------- UAMI

resource "azurerm_role_assignment" "uami" {
  for_each = local.uami_roles

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.app.principal_id
  principal_type       = "ServicePrincipal"
}

# Only role assignments are added to the existing Foundry account in dapa-ai — nothing else there is managed.
resource "azurerm_role_assignment" "uami_foundry" {
  for_each = local.foundry_roles

  scope              = var.foundry_account_id
  role_definition_id = "${local.role_def_prefix}/${each.value}"
  principal_id       = azurerm_user_assigned_identity.app.principal_id
  principal_type     = "ServicePrincipal"
}

resource "azurerm_cosmosdb_sql_role_assignment" "uami" {
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.main.name
  role_definition_id  = local.cosmos_data_contributor
  principal_id        = azurerm_user_assigned_identity.app.principal_id
  scope               = azurerm_cosmosdb_account.main.id
}

# ---------------------------------------------------------------- deployer (identity running Terraform)

# The identity running Terraform needs Key Vault Secrets Officer to create/refresh the secret entries.
#  - Local apply (deployer == developer): granted by `developer_kv_officer` below.
#  - CI apply (GitHub OIDC service principal): granted OUT-OF-BAND by scripts/bootstrap-github-oidc.ps1,
#    because Terraform needs it to refresh the secrets before it could ever create it itself.
# Terraform therefore never manages a separate deployer assignment, so switching between local and
# CI applies does not churn (delete/re-create) Key Vault role assignments.
moved {
  from = azurerm_role_assignment.deployer_kv_officer
  to   = azurerm_role_assignment.developer_kv_officer
}

# ---------------------------------------------------------------- developer (local dev via az login)

resource "azurerm_role_assignment" "developer" {
  for_each = local.developer_roles

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = local.developer_object_id
  principal_type       = var.developer_principal_type
}

resource "azurerm_role_assignment" "developer_kv_officer" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = local.developer_object_id
  principal_type       = var.developer_principal_type
}

resource "azurerm_cosmosdb_sql_role_assignment" "developer" {
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_cosmosdb_account.main.name
  role_definition_id  = local.cosmos_data_contributor
  principal_id        = local.developer_object_id
  scope               = azurerm_cosmosdb_account.main.id
}

# Entra RBAC is eventually consistent; give new assignments time to propagate before
# Key Vault secret writes and Container App creation (KV references + ACR pull are validated).
resource "time_sleep" "rbac_propagation" {
  create_duration = "90s"

  triggers = {
    uami = join(",", [for k, v in azurerm_role_assignment.uami : v.id])
    # Key kept as "deployer" (pre-`moved` name) so the trigger value is unchanged and the sleep isn't replaced.
    deployer  = azurerm_role_assignment.developer_kv_officer.id
    developer = join(",", [for k, v in azurerm_role_assignment.developer : v.id])
  }
}
