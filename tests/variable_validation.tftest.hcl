mock_provider "azurerm" {
  mock_data "azurerm_kubernetes_cluster" {
    defaults = {
      location        = "eastus"
      fqdn            = "test-cluster.eastus.azmk8s.io"
      oidc_issuer_url = "https://accounts.google.com"
      network_profile = [{
        pod_cidr           = "10.244.0.0/16"
        service_cidr       = "10.0.0.0/16"
        dns_service_ip     = "10.0.0.10"
        docker_bridge_cidr = "172.17.0.1/16"
        load_balancer_sku  = "standard"
        network_plugin     = "azure"
        network_policy     = "azure"
        outbound_type      = "loadBalancer"
      }]
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/test-cluster-castai-identity"
      principal_id = "66666666-6666-6666-6666-666666666666"
      client_id    = "77777777-7777-7777-7777-777777777777"
    }
  }

  mock_resource "azurerm_federated_identity_credential" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/test-cluster-castai-identity/federatedIdentityCredentials/castai-federation"
    }
  }
}

mock_provider "azuread" {
  mock_data "azuread_client_config" {
    defaults = {
      object_id = "00000000-0000-0000-0000-000000000000"
    }
  }

  mock_resource "azuread_application" {
    defaults = {
      client_id = "22222222-2222-2222-2222-222222222222"
      id        = "/applications/22222222-2222-2222-2222-222222222222"
      object_id = "33333333-3333-3333-3333-333333333333"
    }
  }

  mock_resource "azuread_application_password" {
    defaults = {
      id    = "/applications/22222222-2222-2222-2222-222222222222/passwords/44444444-4444-4444-4444-444444444444"
      value = "mock-password-value"
    }
  }

  mock_resource "azuread_service_principal" {
    defaults = {
      id        = "/servicePrincipals/55555555-5555-5555-5555-555555555555"
      object_id = "55555555-5555-5555-5555-555555555555"
    }
  }
}

mock_provider "castai" {
  mock_resource "castai_aks_cluster" {
    defaults = {
      id = "88888888-8888-8888-8888-888888888888"
    }
  }

  mock_resource "castai_node_configuration" {
    defaults = {
      id = "99999999-9999-9999-9999-999999999999"
    }
  }

  mock_data "castai_impersonation_service_account" {
    defaults = {
      id = "system:serviceaccount:castai-agent:castai-agent"
    }
  }
}

mock_provider "helm" {}
mock_provider "null" {}

variables {
  aks_cluster_name           = "test-cluster"
  aks_cluster_region         = "eastus"
  subscription_id            = "00000000-0000-0000-0000-000000000000"
  tenant_id                  = "11111111-1111-1111-1111-111111111111"
  resource_group             = "test-rg"
  node_resource_group        = "test-node-rg"
  castai_api_token           = "test-token-12345"
  default_node_configuration = "default"
  node_configurations = {
    default = {
      name    = "default"
      subnets = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test-rg/providers/Microsoft.Network/virtualNetworks/test-vnet/subnets/test-subnet"]
    }
  }
}

run "default_authentication_method_is_workload_identity" {
  command = plan

  assert {
    condition     = var.authentication_method == "workload_identity"
    error_message = "Default authentication_method should be 'workload_identity'"
  }
}

run "invalid_authentication_method" {
  command = plan

  variables {
    authentication_method = "invalid_method"
  }

  expect_failures = [
    var.authentication_method,
  ]
}

run "valid_client_secret_authentication_method" {
  command = plan

  variables {
    authentication_method = "client_secret"
  }

  assert {
    condition     = var.authentication_method == "client_secret"
    error_message = "Should accept 'client_secret' as valid authentication_method"
  }
}

run "valid_workload_identity_authentication_method" {
  command = plan

  variables {
    authentication_method = "workload_identity"
  }

  assert {
    condition     = var.authentication_method == "workload_identity"
    error_message = "Should accept 'workload_identity' as valid authentication_method"
  }
}

run "default_authentication_method_migration_is_none" {
  command = plan

  assert {
    condition     = var.authentication_method_migration == "none"
    error_message = "Default migration should be 'none'"
  }
}

run "valid_migration_value_none" {
  command = plan

  variables {
    authentication_method_migration = "none"
  }

  assert {
    condition     = contains(["prepare", "none", "keep-secret-auth"], var.authentication_method_migration)
    error_message = "Should accept 'none' as valid migration"
  }
}

run "valid_migration_value_keep_secret_auth" {
  command = plan

  variables {
    authentication_method_migration = "keep-secret-auth"
  }

  assert {
    condition     = var.authentication_method_migration == "keep-secret-auth"
    error_message = "Should accept 'keep-secret-auth' as valid migration"
  }
}

run "separate_autoscaler_policies_and_evictor_settings" {
  command = plan

  variables {
    autoscaler_settings = {
      enabled     = true
      scoped_mode = true
      unschedulable_pods = {
        enabled                           = true
        partial_template_matching_enabled = true
      }
      node_downscaler = {
        empty_nodes_enabled = true
        empty_nodes_delay   = "120s"
      }
    }
    evictor_settings = {
      enabled                                = true
      dry_run                                = true
      aggressive_mode                        = true
      scoped_mode                            = true
      cycle_interval                         = "5m"
      node_grace_period_minutes              = 10
      pod_eviction_failure_back_off_interval = "10s"
      ignore_pod_disruption_budgets          = true
      arm64_supported                        = true
      drain_timeout                          = "10m"
      drain_rollback_timeout                 = "5m"
      emit_node_related_pod_events           = true
      force_disable_karpenter_mode           = true
      force_disable_live_migration           = true
      force_disable_pod_mutations            = true
      force_disable_woop                     = true
      max_target_nodes_per_cycle             = 10
      min_target_nodes_per_cycle             = 1
      pricing_awareness_enabled              = true
      soft_tainting                          = true
      target_node_percentage                 = 50
      windows                                = true
      pricing_model = [{
        base_cpu_cost = "0.03"
        base_mem_cost = "0.004"
        spot_discount = "0.5"
      }]
    }
  }

  assert {
    condition     = castai_autoscaler_policies.castai_autoscaler_policies[0].scoped_mode == true
    error_message = "Autoscaler policies should use the V2 scoped_mode field"
  }

  assert {
    condition     = castai_autoscaler_policies.castai_autoscaler_policies[0].unschedulable_pods[0].partial_template_matching_enabled == true
    error_message = "Partial template matching should be nested under unschedulable_pods"
  }

  assert {
    condition     = castai_autoscaler_policies.castai_autoscaler_policies[0].node_downscaler[0].empty_nodes_delay == "120s"
    error_message = "Node downscaler should use the V2 empty_nodes_delay duration"
  }

  assert {
    condition     = castai_evictor.castai_evictor[0].enabled == true && castai_evictor.castai_evictor[0].dry_run == true
    error_message = "Evictor settings should be mapped independently from autoscaler policies"
  }

  assert {
    condition     = castai_evictor.castai_evictor[0].arm64_supported == true && castai_evictor.castai_evictor[0].soft_tainting == true && castai_evictor.castai_evictor[0].windows == true
    error_message = "Boolean evictor fields should be mapped"
  }

  assert {
    condition     = castai_evictor.castai_evictor[0].max_target_nodes_per_cycle == 10 && castai_evictor.castai_evictor[0].target_node_percentage == 50
    error_message = "Numeric evictor fields should be mapped"
  }

  assert {
    condition     = castai_evictor.castai_evictor[0].drain_timeout == "10m" && castai_evictor.castai_evictor[0].drain_rollback_timeout == "5m"
    error_message = "Duration evictor fields should be mapped"
  }

  assert {
    condition     = castai_evictor.castai_evictor[0].pricing_model[0].base_cpu_cost == "0.03" && castai_evictor.castai_evictor[0].pricing_model[0].spot_discount == "0.5"
    error_message = "pricing_model should be mapped"
  }

  assert {
    condition     = anytrue([for s in helm_release.castai_evictor[0].set : s.name == "evictorEnabled" && s.value == "true"])
    error_message = "Managed mode should pass evictorEnabled from evictor_settings.enabled"
  }

  assert {
    condition     = !anytrue([for s in helm_release.castai_evictor[0].set : s.name == "replicaCount"])
    error_message = "Enabled evictor should use the chart default replicaCount"
  }
}

run "null_autoscaler_and_evictor_settings" {
  command = plan

  assert {
    condition     = length(castai_autoscaler_policies.castai_autoscaler_policies) == 0
    error_message = "Null autoscaler settings should not create a policies resource"
  }

  assert {
    condition     = length(castai_evictor.castai_evictor) == 0
    error_message = "Null evictor settings should not create an evictor resource"
  }

  assert {
    condition     = anytrue([for s in helm_release.castai_evictor[0].set : s.name == "evictorEnabled" && s.value == "false"])
    error_message = "Null evictor settings should pass evictorEnabled=false"
  }

  assert {
    condition     = anytrue([for s in helm_release.castai_evictor[0].set : s.name == "replicaCount" && s.value == "0"])
    error_message = "Unset evictor settings should set replicaCount=0"
  }
}

run "explicitly_disabled_evictor" {
  command = plan

  variables {
    evictor_settings = {
      enabled = false
    }
  }

  assert {
    condition     = castai_evictor.castai_evictor[0].enabled == false
    error_message = "Explicit false should create a disabled evictor policy"
  }

  assert {
    condition     = anytrue([for s in helm_release.castai_evictor[0].set : s.name == "evictorEnabled" && s.value == "false"])
    error_message = "Explicit false should pass evictorEnabled=false"
  }

  assert {
    condition     = anytrue([for s in helm_release.castai_evictor[0].set : s.name == "replicaCount" && s.value == "0"])
    error_message = "Disabled evictor should set replicaCount=0"
  }
}

run "policy_settings_without_optional_nested_blocks" {
  command = plan

  variables {
    autoscaler_settings = {
      enabled = true
    }
  }

  assert {
    condition     = length(castai_autoscaler_policies.castai_autoscaler_policies[0].unschedulable_pods) == 0
    error_message = "Unset unschedulable_pods should not emit a default block"
  }

  assert {
    condition     = length(castai_autoscaler_policies.castai_autoscaler_policies[0].cluster_limits) == 0
    error_message = "Unset cluster_limits should not emit a default block"
  }

  assert {
    condition     = length(castai_autoscaler_policies.castai_autoscaler_policies[0].node_downscaler) == 0
    error_message = "Unset node_downscaler should not emit a default block"
  }

  assert {
    condition     = length(castai_evictor.castai_evictor) == 0
    error_message = "Evictor should remain independent and unset"
  }
}

run "scaling_policy_scope_passthrough" {
  command = plan

  variables {
    workload_scaling_policies = {
      scoped = {
        scope = { preset = "SCOPE_PRESET_INSTANCE_TYPE" }
      }
    }
  }

  assert {
    condition     = castai_workload_scaling_policy.this["scoped"].scope[0].preset == "SCOPE_PRESET_INSTANCE_TYPE"
    error_message = "scope preset was not passed through to the scaling policy"
  }
}

run "skip_default_node_configuration_when_disabled" {
  command = plan

  variables {
    node_configurations             = {}
    default_node_configuration      = ""
    default_node_configuration_name = ""
    set_default_node_configuration  = false
  }

  assert {
    condition     = length(castai_node_configuration_default.this) == 0
    error_message = "Default node configuration should be skipped when set_default_node_configuration is false"
  }

  assert {
    condition     = length(castai_node_configuration.this) == 0
    error_message = "Node configurations should not be created when node_configurations is empty"
  }
}

run "default_node_configuration_by_name" {
  command = apply

  variables {
    node_configurations = {
      custom = {
        name    = "custom"
        subnets = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/test-rg/providers/Microsoft.Network/virtualNetworks/test-vnet/subnets/test-subnet"]
      }
    }
    default_node_configuration      = ""
    default_node_configuration_name = "custom"
  }

  assert {
    condition     = length(castai_node_configuration_default.this) == 1
    error_message = "Default node configuration should be created when a default is configured"
  }

  assert {
    condition     = castai_node_configuration_default.this[0].configuration_id == "99999999-9999-9999-9999-999999999999"
    error_message = "Default node configuration should reference the named node configuration"
  }
}

run "default_node_configuration_by_id" {
  command = plan

  variables {
    node_configurations             = {}
    default_node_configuration      = "99999999-9999-9999-9999-999999999999"
    default_node_configuration_name = ""
  }

  assert {
    condition     = length(castai_node_configuration_default.this) == 1
    error_message = "Default node configuration should be created when an ID is configured"
  }

  assert {
    condition     = castai_node_configuration_default.this[0].configuration_id == "99999999-9999-9999-9999-999999999999"
    error_message = "Default node configuration should reference the configured node configuration ID"
  }
}

run "disabled_default_node_configuration_rejects_configured_default" {
  command = plan

  variables {
    node_configurations            = {}
    default_node_configuration     = "99999999-9999-9999-9999-999999999999"
    set_default_node_configuration = false
  }

  expect_failures = [
    var.set_default_node_configuration,
  ]
}

run "default_node_configuration_name_must_match_node_configuration" {
  command = plan

  variables {
    node_configurations             = {}
    default_node_configuration      = ""
    default_node_configuration_name = "missing"
  }

  expect_failures = [
    var.default_node_configuration_name,
  ]
}
