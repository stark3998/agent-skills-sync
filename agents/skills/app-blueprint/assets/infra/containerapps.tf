# ---------------------------------------------------------------- Container Apps environment

resource "azurerm_container_app_environment" "main" {
  name                       = local.names.cae
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  logs_destination           = "log-analytics"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }

  # First-time environment provisioning in eastus2 has been observed to take > 30 min (azurerm default).
  timeouts {
    create = "90m"
    update = "60m"
  }

  tags = local.tags
}

locals {
  # An app's FQDN is always <app-name>.<environment default domain>. Computing it here avoids the
  # app -> BASE_URL -> app circular dependency (a `check` below asserts it matches reality).
  web_fqdn = "${local.names.web}.${azurerm_container_app_environment.main.default_domain}"
  base_url = var.custom_base_url != "" ? trimsuffix(var.custom_base_url, "/") : "https://${local.web_fqdn}"

  # Plain (non-secret) settings; names match app.config.Settings (pydantic reads UPPER_SNAKE).
  app_env = {
    ENV                                   = "azure"
    BASE_URL                              = local.base_url
    STORAGE_MODE                          = "cosmos"
    COSMOS_ENDPOINT                       = azurerm_cosmosdb_account.main.endpoint
    COSMOS_DATABASE                       = azurerm_cosmosdb_sql_database.main.name
    QUEUE_MODE                            = "azure"
    QUEUE_NAME                            = azurerm_storage_queue.tasks.name
    STORAGE_ACCOUNT_URL                   = azurerm_storage_account.main.primary_blob_endpoint
    BLOB_CONTAINER                        = azurerm_storage_container.uploads.name
    REALTIME_MODE                         = "webpubsub"
    WEBPUBSUB_ENDPOINT                    = "https://${azurerm_web_pubsub.main.hostname}"
    WEBPUBSUB_HUB                         = "trip"
    AZURE_CLIENT_ID                       = azurerm_user_assigned_identity.app.client_id
    FOUNDRY_PROJECT_ENDPOINT              = var.foundry_project_endpoint
    FOUNDRY_MODEL                         = var.foundry_model
    ACS_ENDPOINT                          = local.acs_endpoint
    ACS_EMAIL_SENDER                      = local.acs_email_sender
    APPLICATIONINSIGHTS_CONNECTION_STRING = azurerm_application_insights.main.connection_string
    VAPID_SUBJECT                         = "mailto:${var.owner_email}"
    NWS_USER_AGENT                        = "RoadTripCopilot/1.0 (${var.owner_email})"
    APNS_BUNDLE_ID                        = var.apns_bundle_id
    APNS_USE_SANDBOX                      = tostring(var.apns_use_sandbox)
  }

  enable_probes = var.app_port == 8000
}

# ---------------------------------------------------------------- web app

resource "azurerm_container_app" "web" {
  name                         = local.names.web
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.app.id
  }

  # Every secret is a Key Vault reference resolved with the UAMI (no secret values in Terraform/ACA config).
  dynamic "secret" {
    for_each = azurerm_key_vault_secret.app
    content {
      name                = secret.key
      key_vault_secret_id = secret.value.versionless_id
      identity            = azurerm_user_assigned_identity.app.id
    }
  }

  ingress {
    external_enabled = true
    target_port      = var.app_port
    transport        = "auto"

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas    = var.web_min_replicas
    max_replicas    = var.web_max_replicas
    revision_suffix = var.revision_suffix

    container {
      name   = "web"
      image  = var.app_image
      cpu    = 0.5
      memory = "1Gi"

      dynamic "env" {
        for_each = local.app_env
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.kv_secret_env
        content {
          name        = env.value
          secret_name = env.key
        }
      }

      dynamic "liveness_probe" {
        for_each = local.enable_probes ? [1] : []
        content {
          transport               = "HTTP"
          port                    = var.app_port
          path                    = "/healthz"
          initial_delay           = 10
          interval_seconds        = 30
          failure_count_threshold = 3
        }
      }

      dynamic "readiness_probe" {
        for_each = local.enable_probes ? [1] : []
        content {
          transport               = "HTTP"
          port                    = var.app_port
          path                    = "/healthz"
          initial_delay           = 5
          interval_seconds        = 10
          failure_count_threshold = 3
        }
      }
    }
  }

  tags = local.tags

  depends_on = [time_sleep.rbac_propagation]
}

check "web_fqdn_matches" {
  assert {
    condition     = azurerm_container_app.web.ingress[0].fqdn == local.web_fqdn
    error_message = "Computed BASE_URL fqdn (${local.web_fqdn}) differs from the app's real fqdn (${azurerm_container_app.web.ingress[0].fqdn})."
  }
}

# ---------------------------------------------------------------- jobs (only with the real image)

locals {
  jobs = var.deploy_jobs ? {
    scheduler = {
      name    = local.names.scheduler
      command = ["python", "-m", "app.jobs.scheduler"]
      timeout = 600
      trigger = "schedule"
    }
    worker = {
      name    = local.names.worker
      command = ["python", "-m", "app.jobs.worker"]
      # Worker receives for up to 1500 s, then drains in-flight tasks (10 min handler timeout).
      timeout = 2400
      trigger = "event"
    }
  } : {}
}

resource "azurerm_container_app_job" "main" {
  for_each = local.jobs

  name                         = each.value.name
  location                     = azurerm_resource_group.main.location
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = each.value.timeout
  replica_retry_limit          = 1

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.app.id
  }

  dynamic "secret" {
    for_each = azurerm_key_vault_secret.app
    content {
      name                = secret.key
      key_vault_secret_id = secret.value.versionless_id
      identity            = azurerm_user_assigned_identity.app.id
    }
  }

  dynamic "schedule_trigger_config" {
    for_each = each.value.trigger == "schedule" ? [1] : []
    content {
      cron_expression          = "*/5 * * * *"
      parallelism              = 1
      replica_completion_count = 1
    }
  }

  dynamic "event_trigger_config" {
    for_each = each.value.trigger == "event" ? [1] : []
    content {
      parallelism              = 1
      replica_completion_count = 1

      scale {
        min_executions              = 0
        max_executions              = 5
        polling_interval_in_seconds = 15

        # KEDA azure-queue scaler authenticated with the UAMI (no connection string).
        rules {
          name             = "tasks-queue"
          custom_rule_type = "azure-queue"
          identity_id      = azurerm_user_assigned_identity.app.id
          metadata = {
            accountName = azurerm_storage_account.main.name
            queueName   = azurerm_storage_queue.tasks.name
            queueLength = "5"
          }
        }
      }
    }
  }

  template {
    container {
      name    = each.key
      image   = var.app_image
      command = each.value.command
      cpu     = 0.5
      memory  = "1Gi"

      dynamic "env" {
        for_each = local.app_env
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.kv_secret_env
        content {
          name        = env.value
          secret_name = env.key
        }
      }
    }
  }

  tags = local.tags

  depends_on = [time_sleep.rbac_propagation]
}
