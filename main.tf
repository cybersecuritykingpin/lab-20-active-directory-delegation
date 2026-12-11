terraform {
  required_version = ">= 1.7.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "azurerm" {
  features {}

  subscription_id = var.subscription_id
}

resource "random_id" "lab" {
  byte_length = 3
}

resource "random_password" "bootstrap" {
  length      = 24
  min_lower   = 1
  min_upper   = 1
  min_numeric = 1
  min_special = 1
}

resource "random_password" "domain_admin" {
  length           = 24
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "_"
}

resource "random_password" "dsrm" {
  length           = 24
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "_"
}

resource "azurerm_resource_group" "lab" {
  name     = "secondinstance-lab20-${random_id.lab.hex}"
  location = var.location
  tags     = { project = "second-instance-lab-20" }
}

resource "azurerm_virtual_network" "lab" {
  name                = "lab20-vnet"
  address_space       = ["10.20.0.0/16"]
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
}

resource "azurerm_subnet" "lab" {
  name                            = "domain-services"
  resource_group_name             = azurerm_resource_group.lab.name
  virtual_network_name            = azurerm_virtual_network.lab.name
  address_prefixes                = ["10.20.0.0/24"]
  default_outbound_access_enabled = false
}

resource "azurerm_public_ip" "dc" {
  name                = "lab20-dc-ip"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_network_security_group" "dc" {
  name                = "lab20-dc-nsg"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name

  security_rule {
    name                       = "RDPFromLearner"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3389"
    source_address_prefix      = var.allowed_rdp_cidr
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "DenyOtherInbound"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_network_interface" "dc" {
  name                = "lab20-dc-nic"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name

  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.lab.id
    private_ip_address_allocation = "Static"
    private_ip_address            = "10.20.0.4"
    public_ip_address_id          = azurerm_public_ip.dc.id
  }
}

resource "azurerm_network_interface_security_group_association" "dc" {
  network_interface_id      = azurerm_network_interface.dc.id
  network_security_group_id = azurerm_network_security_group.dc.id
}

resource "azurerm_windows_virtual_machine" "dc" {
  name                = "lab20-dc"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  size                = var.vm_size
  admin_username      = "labbootstrap"
  admin_password      = random_password.bootstrap.result
  network_interface_ids = [
    azurerm_network_interface.dc.id
  ]

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = "2022-datacenter-g2"
    version   = "latest"
  }

  depends_on = [azurerm_network_interface_security_group_association.dc]
}

resource "azurerm_virtual_machine_run_command" "initialize_forest" {
  name               = "initialize-forest"
  location           = azurerm_windows_virtual_machine.dc.location
  virtual_machine_id = azurerm_windows_virtual_machine.dc.id

  source {
    script = file("${path.module}/scripts/Initialize-Forest.ps1")
  }

  protected_parameter {
    name  = "DomainAdministratorPassword"
    value = random_password.domain_admin.result
  }

  protected_parameter {
    name  = "RestoreModePassword"
    value = random_password.dsrm.result
  }

  parameter {
    name  = "VerifierBase64"
    value = filebase64("${path.module}/scripts/Test-OrganizationalUnits.ps1")
  }
}

output "resource_group_name" {
  description = "Resource group that contains this deployment."
  value       = azurerm_resource_group.lab.name
}

output "rdp_address" {
  description = "Public IPv4 address for Remote Desktop."
  value       = azurerm_public_ip.dc.ip_address
}

output "vm_id" {
  description = "VM resource ID used to restart the domain controller after deployment."
  value       = azurerm_windows_virtual_machine.dc.id
}

output "domain_admin_password" {
  description = "Generated password for the built-in lab domain administrator."
  value       = random_password.domain_admin.result
  sensitive   = true
}

output "bootstrap_username" {
  description = "Local Windows account for initial setup before forest promotion."
  value       = azurerm_windows_virtual_machine.dc.admin_username
}

output "bootstrap_password" {
  description = "Generated password for initial Windows setup. Keep access local."
  value       = random_password.bootstrap.result
  sensitive   = true
}
