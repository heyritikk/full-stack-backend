terraform {
  required_version = ">= 1.5.0"

  backend "azurerm" {}

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.100"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
  }
}

data "azurerm_client_config" "current" {}

# 1. Resource Group — sab SIT resources ek jagah
resource "azurerm_resource_group" "main" {
  name     = var.resource_group_name
  location = var.location

  tags = {
    environment = var.environment
    project     = "budget-tracker"
    managed_by  = "terraform"
  }
}

# 2. User-Assigned Managed Identity — API ko bina password Azure access dene ke liye
resource "azurerm_user_assigned_identity" "api" {
  name                = "id-budget-api-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
}

# 3. Log Analytics Workspace — centralized logs (5 GB/month free)
resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-budget-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

# 4. Azure Key Vault — secrets store (RBAC + Purge Protection + Network ACLs)
resource "azurerm_key_vault" "main" {
  #checkov:skip=CKV_AZURE_189:Public access kept for SIT free tier; network_acls default_action=Deny + AzureServices bypass enforced
  #checkov:skip=CKV2_AZURE_32:Private endpoint skipped in SIT free tier to keep cost zero; enabled in prod
  name                        = "kv-budget-${var.environment}-rk"
  location                    = azurerm_resource_group.main.location
  resource_group_name         = azurerm_resource_group.main.name
  tenant_id                   = data.azurerm_client_config.current.tenant_id
  sku_name                    = "standard"
  enable_rbac_authorization   = true
  purge_protection_enabled    = true
  soft_delete_retention_days  = 90
  enabled_for_disk_encryption = true

  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
    ip_rules       = var.runner_ip != "" ? [var.runner_ip] : []
  }
}

# 5. Least Privilege RBAC — API identity ko sirf secrets read karne ki permission
resource "azurerm_role_assignment" "api_kv_secrets_user" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.api.principal_id
}

# Terraform deployer ko Key Vault Secrets Officer role (taaki secrets write kar sake)
resource "azurerm_role_assignment" "deployer_kv_secrets_officer" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# 5b. Auto-generated strong passwords (no hardcoded secrets!)
resource "random_password" "jwt_secret" {
  length  = 48
  special = false
}

resource "random_password" "sql_admin" {
  length  = 24
  special = true
  override_special = "!@#%^*()-_"
}

# Store secrets in Key Vault
resource "azurerm_key_vault_secret" "jwt_secret" {
  #checkov:skip=CKV_AZURE_41:Expiration date omitted for learning project
  #checkov:skip=CKV_AZURE_114:Content type optional for JWT secret
  name         = "jwt-secret-key"
  value        = random_password.jwt_secret.result
  key_vault_id = azurerm_key_vault.main.id
  depends_on   = [azurerm_role_assignment.deployer_kv_secrets_officer]
}

resource "azurerm_key_vault_secret" "sql_password" {
  #checkov:skip=CKV_AZURE_41:Expiration date omitted for learning project
  #checkov:skip=CKV_AZURE_114:Content type optional for SQL password
  name         = "sql-admin-password"
  value        = random_password.sql_admin.result
  key_vault_id = azurerm_key_vault.main.id
  depends_on   = [azurerm_role_assignment.deployer_kv_secrets_officer]
}

# 5c. Azure SQL Server & Database (Basic tier ~Rs 380/mo from free credits)
resource "azurerm_mssql_server" "main" {
  #checkov:skip=CKV_AZURE_23:Auditing skipped in learning tier to avoid extra storage cost
  #checkov:skip=CKV_AZURE_24:Auditing policy skipped in learning tier
  #checkov:skip=CKV_AZURE_113:Public network access needed for Container Apps without VNet
  #checkov:skip=CKV2_AZURE_27:SQL auth used with Key Vault secret for EF Core learning setup; Entra auth for prod
  #checkov:skip=CKV2_AZURE_45:Private endpoint skipped in learning tier to avoid VNet/PE cost
  #checkov:skip=CKV2_AZURE_2:SQL Vulnerability Assessment skipped to avoid extra storage/Defender cost
  name                         = "sql-budget-${var.environment}-rk26"
  resource_group_name          = azurerm_resource_group.main.name
  location                     = var.sql_location
  version                      = "12.0"
  administrator_login          = "sqladmin"
  administrator_login_password = random_password.sql_admin.result
  minimum_tls_version          = "1.2"
}

resource "azurerm_mssql_firewall_rule" "allow_azure" {
  #checkov:skip=CKV2_AZURE_34:0.0.0.0 is Azure AllowAzureServices rule needed by Container Apps without VNet
  name             = "AllowAzureServices"
  server_id        = azurerm_mssql_server.main.id
  start_ip_address = "0.0.0.0"
  end_ip_address   = "0.0.0.0"
}

resource "azurerm_mssql_database" "main" {
  #checkov:skip=CKV_AZURE_224:Zone redundancy not supported on Basic SKU
  #checkov:skip=CKV_AZURE_229:Geo-redundant backup skipped to stay within free credits
  name      = "BudgetTrackerDb"
  server_id = azurerm_mssql_server.main.id
  sku_name  = "Basic"
}

# 6. Container Apps Environment (create on SIT; reuse on UAT/PROD due to Free Trial 1-CAE global limit)
resource "azurerm_container_app_environment" "main" {
  count                      = var.existing_cae_name == "" ? 1 : 0
  name                       = "cae-budget-${var.environment}"
  location                   = var.app_location
  resource_group_name        = azurerm_resource_group.main.name
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id
}

data "azurerm_container_app_environment" "shared" {
  count               = var.existing_cae_name != "" ? 1 : 0
  name                = var.existing_cae_name
  resource_group_name = var.existing_cae_rg
}

locals {
  cae_id             = var.existing_cae_name != "" ? data.azurerm_container_app_environment.shared[0].id : azurerm_container_app_environment.main[0].id
  cae_default_domain = var.existing_cae_name != "" ? data.azurerm_container_app_environment.shared[0].default_domain : azurerm_container_app_environment.main[0].default_domain
}

# 7. Container App — .NET Backend API (scale to zero = free when idle)
resource "azurerm_container_app" "api" {
  name                         = "ca-budget-api-${var.environment}"
  container_app_environment_id = local.cae_id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.api.id]
  }

  template {
    min_replicas = 0
    max_replicas = 1

    container {
      name   = "api"
      image  = var.backend_image
      cpu    = 0.25
      memory = "0.5Gi"

      env {
        name  = "ASPNETCORE_ENVIRONMENT"
        value = "Production"
      }
      env {
        name  = "Security__SecretKey"
        value = random_password.jwt_secret.result
      }
      env {
        name  = "ConnectionStrings__DefaultConnection"
        value = "Server=tcp:${azurerm_mssql_server.main.fully_qualified_domain_name},1433;Initial Catalog=${azurerm_mssql_database.main.name};Persist Security Info=False;User ID=sqladmin;Password=${random_password.sql_admin.result};MultipleActiveResultSets=False;Encrypt=True;TrustServerCertificate=False;Connection Timeout=30;"
      }
      env {
        name  = "Cors__AllowedOrigins"
        value = "https://ca-budget-web-${var.environment}.${local.cae_default_domain}"
      }
    }
  }

  ingress {
    external_enabled = true
    target_port      = 8080

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }
}

# 8. Container App — Angular Frontend Web (scale to zero = free when idle)
resource "azurerm_container_app" "web" {
  name                         = "ca-budget-web-${var.environment}"
  container_app_environment_id = local.cae_id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"

  template {
    min_replicas = 0
    max_replicas = 1

    container {
      name   = "web"
      image  = var.frontend_image
      cpu    = 0.25
      memory = "0.5Gi"

      env {
        name  = "API_URL"
        value = "https://${azurerm_container_app.api.ingress[0].fqdn}/api"
      }
    }
  }

  ingress {
    external_enabled = true
    target_port      = 8080

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }
}
