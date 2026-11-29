variable "environment" {
  description = "Environment name (dev, sit, uat, prod)"
  type        = string
  default     = "sit"
}

variable "location" {
  description = "Azure region for Resource Group, Key Vault, and SQL"
  type        = string
  default     = "eastus"
}

variable "app_location" {
  description = "Azure region for Container Apps Environment"
  type        = string
  default     = "eastus"
}

variable "existing_cae_name" {
  description = "Optional existing Container App Environment name to reuse (for Free Trial 1-CAE limit)"
  type        = string
  default     = ""
}

variable "existing_cae_rg" {
  description = "Resource group of the existing Container App Environment"
  type        = string
  default     = ""
}

variable "sql_location" {
  description = "Azure region for Azure SQL Server (eastus is often restricted on Free Trial)"
  type        = string
  default     = "centralus"
}

variable "runner_ip" {
  description = "Optional CIDR IP of the CI/CD runner for JIT Key Vault firewall access"
  type        = string
  default     = ""
}

variable "resource_group_name" {
  description = "Resource group name"
  type        = string
  default     = "rg-budget-sit"
}

variable "backend_image" {
  description = "Container image for .NET backend API"
  type        = string
  default     = "ghcr.io/heyritikk/budget-backend:latest"
}

variable "frontend_image" {
  description = "Container image for Angular frontend web"
  type        = string
  default     = "ghcr.io/heyritikk/budget-frontend:latest"
}
