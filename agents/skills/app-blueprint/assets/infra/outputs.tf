output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "app_fqdn" {
  value = azurerm_container_app.web.ingress[0].fqdn
}

output "app_url" {
  value = local.base_url
}

output "acr_name" {
  value = azurerm_container_registry.main.name
}

output "acr_login_server" {
  value = azurerm_container_registry.main.login_server
}

output "uami_id" {
  value = azurerm_user_assigned_identity.app.id
}

output "uami_client_id" {
  value = azurerm_user_assigned_identity.app.client_id
}

output "uami_principal_id" {
  value = azurerm_user_assigned_identity.app.principal_id
}

output "cosmos_endpoint" {
  value = azurerm_cosmosdb_account.main.endpoint
}

output "cosmos_account_name" {
  value = azurerm_cosmosdb_account.main.name
}

output "storage_account_name" {
  value = azurerm_storage_account.main.name
}

output "storage_blob_endpoint" {
  value = azurerm_storage_account.main.primary_blob_endpoint
}

output "storage_queue_endpoint" {
  value = azurerm_storage_account.main.primary_queue_endpoint
}

output "webpubsub_hostname" {
  value = azurerm_web_pubsub.main.hostname
}

output "webpubsub_endpoint" {
  value = "https://${azurerm_web_pubsub.main.hostname}"
}

output "key_vault_name" {
  value = azurerm_key_vault.main.name
}

output "key_vault_uri" {
  value = azurerm_key_vault.main.vault_uri
}

output "acs_endpoint" {
  value = local.acs_endpoint
}

output "acs_email_sender" {
  value = local.acs_email_sender
}

output "container_app_name" {
  value = azurerm_container_app.web.name
}

output "container_app_environment_name" {
  value = azurerm_container_app_environment.main.name
}

output "container_app_environment_default_domain" {
  value = azurerm_container_app_environment.main.default_domain
}

output "application_insights_name" {
  value = azurerm_application_insights.main.name
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.main.workspace_id
}

output "job_names" {
  value = [for j in azurerm_container_app_job.main : j.name]
}
