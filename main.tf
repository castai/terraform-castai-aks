locals {
  configuration_id_regex_pattern = "[a-zA-Z0-9]{8}-[a-zA-Z0-9]{4}-[a-zA-Z0-9]{4}-[a-zA-Z0-9]{4}-[a-zA-Z0-9]{12}"
  has_http_proxy                 = length(var.no_proxy) > 0 || (var.http_proxy != null && var.http_proxy != "") || (var.https_proxy != null && var.https_proxy != "")
}

resource "castai_aks_cluster" "castai_cluster" {
  name = var.aks_cluster_name

  region          = var.aks_cluster_region
  subscription_id = var.subscription_id
  tenant_id       = var.tenant_id
  client_id       = var.authentication_method == "client_secret" ? azuread_application.castai[0].client_id : azurerm_user_assigned_identity.this[0].client_id
  client_secret   = var.authentication_method == "client_secret" ? azuread_application_password.castai[0].value : null
  federation_id   = var.authentication_method == "workload_identity" ? azurerm_user_assigned_identity.this[0].principal_id : null

  node_resource_group        = var.node_resource_group
  delete_nodes_on_disconnect = var.delete_nodes_on_disconnect

  dynamic "http_proxy_config" {
    for_each = local.has_http_proxy ? [true] : []

    content {
      http_proxy  = try(var.http_proxy, null)
      https_proxy = try(var.https_proxy, null)
      no_proxy    = try(var.no_proxy, [])
    }
  }

  dynamic "ca_cert_config" {
    for_each = length(var.ca_certs) > 0 ? [true] : []

    content {
      ca_certs = var.ca_certs
    }
  }

  # CastAI needs cloud permission to do some clean up
  # when disconnecting the cluster.
  # This ensures IAM configurations exist during disconnect.
  depends_on = [
    azurerm_role_definition.castai,
    azurerm_role_assignment.castai_resource_group,
    azurerm_role_assignment.castai_node_resource_group,
    azurerm_role_assignment.castai_additional_resource_groups,
    azuread_application.castai,
    azuread_application_password.castai,
    azuread_service_principal.castai,
    azurerm_user_assigned_identity.this,
    azurerm_federated_identity_credential.this
  ]
}

resource "castai_node_configuration" "this" {
  for_each = { for k, v in var.node_configurations : k => v }

  cluster_id = castai_aks_cluster.castai_cluster.id

  name              = try(each.value.name, each.key)
  disk_cpu_ratio    = try(each.value.disk_cpu_ratio, 0)
  drain_timeout_sec = try(each.value.drain_timeout_sec, 0)
  min_disk_size     = try(each.value.min_disk_size, 100)
  subnets           = try(each.value.subnets, null)
  ssh_public_key    = try(each.value.ssh_public_key, null)
  image             = try(each.value.image, null)
  tags              = try(each.value.tags, {})

  aks {
    max_pods_per_node = try(each.value.max_pods_per_node, 30)
    os_disk_type      = try(each.value.os_disk_type, null)
    aks_image_family  = try(each.value.aks_image_family, null)
    pod_subnet_id     = try(each.value.pod_subnet_id, null)
    dynamic "ephemeral_os_disk" {
      for_each = flatten([lookup(each.value, "aks_ephemeral_os_disk", [])])
      content {
        placement = try(ephemeral_os_disk.value.placement, null)
        cache     = try(ephemeral_os_disk.value.cache, null)
      }
    }
    dynamic "loadbalancers" {
      for_each = flatten([lookup(each.value, "loadbalancers", [])])

      content {
        id   = try(loadbalancers.value.id, null)
        name = try(loadbalancers.value.name, null)

        dynamic "ip_based_backend_pools" {
          for_each = flatten([lookup(loadbalancers.value, "ip_based_backend_pools", [])])

          content {
            name = try(ip_based_backend_pools.value.name, null)
          }
        }

        dynamic "nic_based_backend_pools" {
          for_each = flatten([lookup(loadbalancers.value, "nic_based_backend_pools", [])])

          content {
            name = try(nic_based_backend_pools.value.name, null)
          }
        }
      }
    }

    network_security_group      = try(each.value.network_security_group, null)
    application_security_groups = try(each.value.application_security_groups, null)
    dynamic "public_ip" {
      for_each = lookup(each.value, "public_ip", null) != null ? [each.value.public_ip] : []

      content {
        public_ip_prefix        = try(public_ip.value.public_ip_prefix, null)
        tags                    = try(public_ip.value.tags, {})
        idle_timeout_in_minutes = try(public_ip.value.idle_timeout_in_minutes, null)
      }
    }

  }
}

resource "castai_node_configuration_default" "this" {
  count = var.set_default_node_configuration ? 1 : 0

  cluster_id       = castai_aks_cluster.castai_cluster.id
  configuration_id = (var.default_node_configuration_name == null ? "" : var.default_node_configuration_name) != "" ? castai_node_configuration.this[(var.default_node_configuration_name == null ? "" : var.default_node_configuration_name)].id : length(regexall(local.configuration_id_regex_pattern, (var.default_node_configuration == null ? "" : var.default_node_configuration))) > 0 ? (var.default_node_configuration == null ? "" : var.default_node_configuration) : castai_node_configuration.this[(var.default_node_configuration == null ? "" : var.default_node_configuration)].id

  depends_on = [castai_node_configuration.this]
}

# State migration: castai_node_configuration_default became conditional (set_default_node_configuration).
# Setting set_default_node_configuration = false destroys any previously created default node configuration.
moved {
  from = castai_node_configuration_default.this
  to   = castai_node_configuration_default.this[0]
}

resource "castai_node_template" "this" {
  for_each = { for k, v in var.node_templates : k => v }

  cluster_id = castai_aks_cluster.castai_cluster.id

  name                         = try(each.value.name, each.key)
  is_default                   = try(each.value.is_default, false)
  is_enabled                   = try(each.value.is_enabled, null)
  configuration_id             = try(each.value.configuration_name, null) != null ? castai_node_configuration.this[each.value.configuration_name].id : can(each.value.configuration_id) ? length(regexall(local.configuration_id_regex_pattern, each.value.configuration_id)) > 0 ? each.value.configuration_id : castai_node_configuration.this[each.value.configuration_id].id : null
  should_taint                 = try(each.value.should_taint, true)
  clm_enabled                  = try(each.value.clm_enabled, false)
  clm_networking_mode          = try(each.value.clm_networking_mode, null)
  rebalancing_config_min_nodes = try(each.value.rebalancing_config_min_nodes, 0)

  custom_labels = try(each.value.custom_labels, {})

  dynamic "custom_taints" {
    for_each = flatten([lookup(each.value, "custom_taints", [])])

    content {
      key    = try(custom_taints.value.key, null)
      value  = try(custom_taints.value.value, null)
      effect = try(custom_taints.value.effect, null)
    }
  }

  edge_location_ids = try(each.value.edge_location_ids, null)

  dynamic "constraints" {
    for_each = [for constraints in flatten([lookup(each.value, "constraints", [])]) : constraints if constraints != null]

    content {
      compute_optimized                             = try(constraints.value.compute_optimized, null)
      storage_optimized                             = try(constraints.value.storage_optimized, null)
      compute_optimized_state                       = try(constraints.value.compute_optimized_state, "")
      storage_optimized_state                       = try(constraints.value.storage_optimized_state, "")
      spot                                          = try(constraints.value.spot, false)
      on_demand                                     = try(constraints.value.on_demand, null)
      use_spot_fallbacks                            = try(constraints.value.use_spot_fallbacks, false)
      fallback_restore_rate_seconds                 = try(constraints.value.fallback_restore_rate_seconds, null)
      enable_spot_diversity                         = try(constraints.value.enable_spot_diversity, false)
      spot_diversity_price_increase_limit_percent   = try(constraints.value.spot_diversity_price_increase_limit_percent, null)
      spot_reliability_enabled                      = try(constraints.value.spot_reliability_enabled, false)
      spot_reliability_price_increase_limit_percent = try(constraints.value.spot_reliability_price_increase_limit_percent, null)
      spot_interruption_predictions_enabled         = try(constraints.value.spot_interruption_predictions_enabled, false)
      spot_interruption_predictions_type            = try(constraints.value.spot_interruption_predictions_type, null)
      min_cpu                                       = try(constraints.value.min_cpu, null)
      max_cpu                                       = try(constraints.value.max_cpu, null)
      min_memory                                    = try(constraints.value.min_memory, null)
      max_memory                                    = try(constraints.value.max_memory, null)
      architectures                                 = try(constraints.value.architectures, ["amd64"])
      architecture_priority                         = try(constraints.value.architecture_priority, [])
      os                                            = try(constraints.value.os, ["linux"])
      azs                                           = try(constraints.value.azs, null)
      burstable_instances                           = try(constraints.value.burstable_instances, null)
      customer_specific                             = try(constraints.value.customer_specific, null)
      cpu_manufacturers                             = try(constraints.value.cpu_manufacturers, null)
      is_gpu_only                                   = try(constraints.value.is_gpu_only, false)

      dynamic "instance_families" {
        for_each = [for instance_families in flatten([lookup(constraints.value, "instance_families", [])]) : instance_families if instance_families != null]

        content {
          include = try(instance_families.value.include, [])
          exclude = try(instance_families.value.exclude, [])
        }
      }

      dynamic "custom_priority" {
        for_each = [for custom_priority in flatten([lookup(constraints.value, "custom_priority", [])]) : custom_priority if custom_priority != null]

        content {
          instance_families = try(custom_priority.value.instance_families, [])
          spot              = try(custom_priority.value.spot, false)
          on_demand         = try(custom_priority.value.on_demand, false)
        }
      }

      dynamic "gpu" {
        for_each = [for gpu in flatten([lookup(constraints.value, "gpu", [])]) : gpu if gpu != null]

        content {
          manufacturers = try(gpu.value.manufacturers, [])
          include_names = try(gpu.value.include_names, [])
          exclude_names = try(gpu.value.exclude_names, [])
          min_count     = try(gpu.value.min_count, null)
          max_count     = try(gpu.value.max_count, null)
        }
      }

      dynamic "resource_limits" {
        for_each = [for resource_limits in flatten([lookup(constraints.value, "resource_limits", [])]) : resource_limits if resource_limits != null]

        content {
          cpu_limit_enabled   = try(resource_limits.value.cpu_limit_enabled, false)
          cpu_limit_max_cores = try(resource_limits.value.cpu_limit_max_cores, 0)
        }
      }
    }
  }
  depends_on = [
    castai_autoscaler_policies.castai_autoscaler_policies,
    castai_evictor.castai_evictor,
  ]
}

resource "castai_workload_scaling_policy" "this" {
  for_each = { for k, v in var.workload_scaling_policies : k => v }

  name       = try(each.value.name, each.key)
  cluster_id = castai_aks_cluster.castai_cluster.id

  apply_type        = try(each.value.apply_type, "DEFERRED")
  management_option = try(each.value.management_option, "READ_ONLY")

  excluded_containers = try(each.value.excluded_containers, null)

  cpu {
    function = try(each.value.cpu.function, "QUANTILE")
    overhead = try(each.value.cpu.overhead, 0)
    # Deprecated apply_threshold conflicts with apply_threshold_strategy on older providers;
    # omit it when strategy is set so Dynamic/adaptive strategies can be configured.
    apply_threshold          = try(each.value.cpu.apply_threshold_strategy, null) != null ? null : try(each.value.cpu.apply_threshold, 0.1)
    args                     = try(each.value.cpu.args, ["0.8"])
    look_back_period_seconds = try(each.value.cpu.look_back_period_seconds, null)
    # Deprecated min/max conflict with the new constraints block; omit legacy
    # min/max when constraints are supplied so older providers do not fail.
    min = (
      try(each.value.cpu.constraints.min, null) != null ||
      try(each.value.cpu.constraints.max, null) != null
    ) ? null : try(each.value.cpu.min, null)
    max = (
      try(each.value.cpu.constraints.min, null) != null ||
      try(each.value.cpu.constraints.max, null) != null
    ) ? null : try(each.value.cpu.max, null)
    management_option = try(each.value.cpu.management_option, null)

    dynamic "apply_threshold_strategy" {
      for_each = try([each.value.cpu.apply_threshold_strategy], [])
      content {
        type        = try(apply_threshold_strategy.value.type, null)
        percentage  = try(apply_threshold_strategy.value.percentage, null)
        numerator   = try(apply_threshold_strategy.value.numerator, null)
        denominator = try(apply_threshold_strategy.value.denominator, null)
        exponent    = try(apply_threshold_strategy.value.exponent, null)
      }
    }

    dynamic "constraints" {
      for_each = (
        try(each.value.cpu.constraints.min, null) != null ||
        try(each.value.cpu.constraints.max, null) != null
      ) ? [each.value.cpu.constraints] : []
      content {
        dynamic "min" {
          for_each = try([constraints.value.min], [])
          content {
            constant               = try(min.value.constant, null)
            percentage_of_original = try(min.value.percentage_of_original, null)
          }
        }
        dynamic "max" {
          for_each = try([constraints.value.max], [])
          content {
            constant               = try(max.value.constant, null)
            percentage_of_original = try(max.value.percentage_of_original, null)
          }
        }
      }
    }

    dynamic "limit" {
      for_each = try([each.value.cpu.limit], [])
      content {
        type                   = try(limit.value.type, null)
        multiplier             = try(limit.value.multiplier, null)
        only_if_original_exist = try(limit.value.only_if_original_exist, null)
        only_if_original_lower = try(limit.value.only_if_original_lower, null)
      }
    }
  }

  memory {
    function = try(each.value.memory.function, "MAX")
    overhead = try(each.value.memory.overhead, 0.1)
    # Deprecated apply_threshold conflicts with apply_threshold_strategy on older providers;
    # omit it when strategy is set so Dynamic/adaptive strategies can be configured.
    apply_threshold          = try(each.value.memory.apply_threshold_strategy, null) != null ? null : try(each.value.memory.apply_threshold, 0.1)
    args                     = try(each.value.memory.args, null)
    look_back_period_seconds = try(each.value.memory.look_back_period_seconds, null)
    # Deprecated min/max conflict with the new constraints block; omit legacy
    # min/max when constraints are supplied so older providers do not fail.
    min = (
      try(each.value.memory.constraints.min, null) != null ||
      try(each.value.memory.constraints.max, null) != null
    ) ? null : try(each.value.memory.min, null)
    max = (
      try(each.value.memory.constraints.min, null) != null ||
      try(each.value.memory.constraints.max, null) != null
    ) ? null : try(each.value.memory.max, null)
    management_option = try(each.value.memory.management_option, null)

    dynamic "apply_threshold_strategy" {
      for_each = try([each.value.memory.apply_threshold_strategy], [])
      content {
        type        = try(apply_threshold_strategy.value.type, null)
        percentage  = try(apply_threshold_strategy.value.percentage, null)
        numerator   = try(apply_threshold_strategy.value.numerator, null)
        denominator = try(apply_threshold_strategy.value.denominator, null)
        exponent    = try(apply_threshold_strategy.value.exponent, null)
      }
    }

    dynamic "constraints" {
      for_each = (
        try(each.value.memory.constraints.min, null) != null ||
        try(each.value.memory.constraints.max, null) != null
      ) ? [each.value.memory.constraints] : []
      content {
        dynamic "min" {
          for_each = try([constraints.value.min], [])
          content {
            constant               = try(min.value.constant, null)
            percentage_of_original = try(min.value.percentage_of_original, null)
          }
        }
        dynamic "max" {
          for_each = try([constraints.value.max], [])
          content {
            constant               = try(max.value.constant, null)
            percentage_of_original = try(max.value.percentage_of_original, null)
          }
        }
      }
    }

    dynamic "limit" {
      for_each = try([each.value.memory.limit], [])
      content {
        type                   = try(limit.value.type, null)
        multiplier             = try(limit.value.multiplier, null)
        only_if_original_exist = try(limit.value.only_if_original_exist, null)
        only_if_original_lower = try(limit.value.only_if_original_lower, null)
      }
    }
  }

  dynamic "assignment_rules" {
    for_each = try([each.value.assignment_rules], [])
    content {
      dynamic "rules" {
        for_each = try(assignment_rules.value.rules, [])
        content {
          dynamic "namespace" {
            for_each = try([rules.value.namespace], [])
            content {
              names = try(namespace.value.names, null)
            }
          }

          dynamic "workload" {
            for_each = try([rules.value.workload], [])
            content {
              gvk = try(workload.value.gvk, null)

              dynamic "labels_expressions" {
                for_each = try(workload.value.labels_expressions, [])
                content {
                  key      = try(labels_expressions.value.key, null)
                  operator = try(labels_expressions.value.operator, null)
                  values   = try(labels_expressions.value.values, null)
                }
              }
            }
          }
        }
      }
    }
  }

  dynamic "confidence" {
    for_each = try([each.value.confidence], [])
    content {
      threshold = try(confidence.value.threshold, null)
    }
  }

  dynamic "startup" {
    for_each = try([each.value.startup], [])
    content {
      period_seconds = try(startup.value.period_seconds, null)

      dynamic "two_phase_recommendations" {
        for_each = try([startup.value.two_phase_recommendations], [])
        content {
          enabled = try(two_phase_recommendations.value.enabled, null)

          dynamic "requests_on_startup" {
            for_each = try([two_phase_recommendations.value.requests_on_startup], [])
            content {
              cpu_cores  = try(requests_on_startup.value.cpu_cores, null)
              memory_gib = try(requests_on_startup.value.memory_gib, null)
            }
          }
        }
      }
    }
  }

  dynamic "downscaling" {
    for_each = try([each.value.downscaling], [])
    content {
      apply_type = try(downscaling.value.apply_type, null)
    }
  }

  dynamic "memory_event" {
    for_each = try([each.value.memory_event], [])
    content {
      apply_type = try(memory_event.value.apply_type, null)
    }
  }

  dynamic "anti_affinity" {
    for_each = try([each.value.anti_affinity], [])
    content {
      consider_anti_affinity = try(anti_affinity.value.consider_anti_affinity, null)
    }
  }

  dynamic "predictive_scaling" {
    for_each = try([each.value.predictive_scaling], [])
    content {
      dynamic "cpu" {
        for_each = try([predictive_scaling.value.cpu], [])
        content {
          enabled = try(cpu.value.enabled, null)
        }
      }
    }
  }

  dynamic "rollout_behavior" {
    for_each = try([each.value.rollout_behavior], [])
    content {
      type              = try(rollout_behavior.value.type, null)
      prefer_one_by_one = try(rollout_behavior.value.prefer_one_by_one, null)
    }
  }

  dynamic "jvm" {
    for_each = try([each.value.jvm], [])
    content {
      auto_instrument = try(jvm.value.auto_instrument, null)

      dynamic "memory" {
        for_each = try([jvm.value.memory], [])
        content {
          optimization = try(memory.value.optimization, null)
        }
      }
    }
  }

  dynamic "anomaly_detection" {
    for_each = try([each.value.anomaly_detection], [])
    content {
      dynamic "cpu_pressure" {
        for_each = try([anomaly_detection.value.cpu_pressure], [])
        content {
          cpu_stall_threshold_percentage = try(cpu_pressure.value.cpu_stall_threshold_percentage, null)
          min_pressured_pod_percentage   = try(cpu_pressure.value.min_pressured_pod_percentage, null)
        }
      }
      dynamic "infinite_memory_scaling" {
        for_each = try([anomaly_detection.value.infinite_memory_scaling], [])
        content {
          enabled = try(infinite_memory_scaling.value.enabled, null)
        }
      }
    }
  }

  dynamic "hpa_converters" {
    for_each = try(each.value.hpa_converters, [])
    content {
      type = hpa_converters.value.type
    }
  }

  dynamic "scope" {
    for_each = try([each.value.scope], [])
    content {
      preset = scope.value.preset
    }
  }

  depends_on = [
    helm_release.castai_workload_autoscaler,
    helm_release.castai_workload_autoscaler_self_managed,
    helm_release.castai_umbrella_cast_managed,
    helm_release.castai_umbrella_self_managed,
  ]
}

resource "castai_workload_custom_metrics_data_source" "this" {
  for_each = { for k, v in var.workload_custom_metrics_data_sources : k => v }

  cluster_id = castai_aks_cluster.castai_cluster.id
  name       = try(each.value.name, each.key)

  prometheus {
    url     = each.value.prometheus.url
    timeout = try(each.value.prometheus.timeout, null)
    presets = try(each.value.prometheus.presets, null)

    dynamic "metric" {
      for_each = try(each.value.prometheus.metrics, [])
      content {
        name  = metric.value.name
        query = metric.value.query
      }
    }
  }

  depends_on = [
    helm_release.castai_workload_autoscaler,
    helm_release.castai_workload_autoscaler_self_managed,
    helm_release.castai_umbrella_cast_managed,
    helm_release.castai_umbrella_self_managed,
  ]
}

# Cast AI Umbrella Helm release where Cast AI can manage the version of
# the chart being installed without Terraform detecting a drift on the version
# (has `ignore_changes = [version]`).
resource "helm_release" "castai_umbrella_cast_managed" {
  count            = local.install_umbrella_chart && !var.self_managed ? 1 : 0
  name             = "castai"
  namespace        = "castai-agent"
  create_namespace = true
  repository       = var.castai_helm_repository
  chart            = "castai"
  version          = var.umbrella_version

  timeout = 600

  # Necessary during the migration from standalone charts to Umbrella.
  # Will be turned off in the next release.
  # TODO: mention in that release that it's necessary to migrate to the previous one first.
  take_ownership = true

  values        = local.umbrella_values
  set           = local.umbrella_set
  set_sensitive = local.umbrella_set_sensitive

  lifecycle {
    ignore_changes = [set, version]
  }

  # Dependency on castai_agent is necessary so when changing var.umbrella_enabled to true,
  # the standalone helm_releases will be deleted before installing the Umbrella chart.
  depends_on = [helm_release.castai_agent]
}

# Cast AI Umbrella Helm release where Cast AI where the version of the chart
# installed is managed by Terraform (does NOT have `ignore_changes = [version]`)
resource "helm_release" "castai_umbrella_self_managed" {
  count            = local.install_umbrella_chart && var.self_managed ? 1 : 0
  name             = "castai"
  namespace        = "castai-agent"
  create_namespace = true
  repository       = var.castai_helm_repository
  chart            = "castai"
  version          = var.umbrella_version

  timeout = 600

  # Necessary during the migration from standalone charts to Umbrella.
  # Will be turned off in the next release.
  # TODO: mention in that release that it's necessary to migrate to the previous one first.
  take_ownership = true

  values        = local.umbrella_values
  set           = local.umbrella_set
  set_sensitive = local.umbrella_set_sensitive

  # Dependency on castai_agent is necessary so when changing var.umbrella_enabled to true,
  # the standalone helm_releases will be deleted before installing the Umbrella chart.
  depends_on = [helm_release.castai_agent]
}

# State migration: castai_agent became conditional (umbrella_enabled)
moved {
  from = helm_release.castai_agent
  to   = helm_release.castai_agent[0]
}

resource "helm_release" "castai_agent" {
  count = local.install_standalone_charts ? 1 : 0

  name             = "castai-agent"
  repository       = var.castai_helm_repository
  chart            = "castai-agent"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.agent_version
  values  = var.agent_values

  set = concat(
    [
      {
        name  = "replicaCount"
        value = "2"
        }, {
        name  = "provider"
        value = "aks"
        }, {
        name  = "createNamespace"
        value = "false"
      }
    ],
    // castai-agent chart requires "apiURL" on the top level, NOT under "castai.apiURL"
    var.api_url != "" ? [{
      name  = "apiURL"
      value = var.api_url
    }] : [],
    local.set_pod_labels,
    local.set_components_sets,
  )

  set_sensitive = concat(
    [
      // castai-agent chart requires "apiKey" on the top level, NOT under "castai.apiKey"
      {
        name  = "apiKey"
        value = castai_aks_cluster.castai_cluster.cluster_token
      }
    ],
  )
}

resource "helm_release" "castai_cluster_controller" {
  count = local.install_standalone_charts && !var.self_managed ? 1 : 0

  name             = "cluster-controller"
  repository       = var.castai_helm_repository
  chart            = "castai-cluster-controller"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.cluster_controller_version
  values  = var.cluster_controller_values

  set = concat(
    [
      {
        name  = "aks.enabled"
        value = "true"
      },
    ],
    local.set_cluster_id,
    local.set_apiurl,
    local.set_pod_labels,
    local.set_components_sets,
  )

  set_sensitive = local.set_sensitive_apikey

  depends_on = [helm_release.castai_agent]

  lifecycle {
    ignore_changes = [version]
  }
}

resource "helm_release" "castai_cluster_controller_self_managed" {
  count = local.install_standalone_charts && var.self_managed ? 1 : 0

  name             = "cluster-controller"
  repository       = var.castai_helm_repository
  chart            = "castai-cluster-controller"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.cluster_controller_version
  values  = var.cluster_controller_values

  set = concat(
    [
      {
        name  = "aks.enabled"
        value = "true"
      },
    ],
    local.set_cluster_id,
    local.set_apiurl,
    local.set_pod_labels,
    local.set_components_sets,
  )

  set_sensitive = local.set_sensitive_apikey

  depends_on = [helm_release.castai_agent]
}

resource "null_resource" "wait_for_cluster" {
  count = var.wait_for_cluster_ready ? 1 : 0
  depends_on = [
    helm_release.castai_agent,
    helm_release.castai_cluster_controller,
    helm_release.castai_cluster_controller_self_managed,
    helm_release.castai_umbrella_cast_managed,
    helm_release.castai_umbrella_self_managed,
  ]

  provisioner "local-exec" {
    environment = {
      API_KEY = var.castai_api_token
    }
    command = <<-EOT
        RETRY_COUNT=30
        POOLING_INTERVAL=30

        for i in $(seq 1 $RETRY_COUNT); do
            sleep $POOLING_INTERVAL
            curl -s ${var.api_url}/v1/kubernetes/external-clusters/${castai_aks_cluster.castai_cluster.id} -H "x-api-key: $API_KEY" | grep '"status"\s*:\s*"ready"' && exit 0
        done

        echo "Cluster is not ready after 15 minutes"
        exit 1
    EOT

    interpreter = ["bash", "-c"]
  }
}

resource "helm_release" "castai_evictor" {
  count = local.install_standalone_charts && !var.self_managed ? 1 : 0

  name             = "castai-evictor"
  repository       = var.castai_helm_repository
  chart            = "castai-evictor"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.evictor_version
  values  = var.evictor_values

  set = concat(
    [
      {
        name  = "castai-evictor-ext.enabled"
        value = "false"
      },
    ],
    local.evictor_enabled_set,
    local.evictor_enabled == false ? [
      {
        name  = "replicaCount"
        value = "0"
      }
    ] : [],
    local.set_pod_labels,
    local.set_components_sets,
  )

  depends_on = [helm_release.castai_agent]

  lifecycle {
    ignore_changes = [set, version]
  }
}

resource "helm_release" "castai_evictor_self_managed" {
  count = local.install_standalone_charts && var.self_managed ? 1 : 0

  name             = "castai-evictor"
  repository       = var.castai_helm_repository
  chart            = "castai-evictor"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.evictor_version
  values  = var.evictor_values

  set = concat(
    [
      {
        name  = "castai-evictor-ext.enabled"
        value = "false"
      },
      {
        name  = "managedByCASTAI"
        value = "false"
      },
    ],
    local.evictor_enabled_set,
    local.evictor_enabled == false ? [
      {
        name  = "replicaCount"
        value = "0"
      }
    ] : [],
    local.set_pod_labels,
    local.set_components_sets,
  )

  depends_on = [helm_release.castai_agent]
}

# State migration: castai_evictor_ext became conditional (umbrella_enabled)
moved {
  from = helm_release.castai_evictor_ext
  to   = helm_release.castai_evictor_ext[0]
}

resource "helm_release" "castai_evictor_ext" {
  count = local.install_standalone_charts ? 1 : 0

  name             = "castai-evictor-ext"
  repository       = var.castai_helm_repository
  chart            = "castai-evictor-ext"
  namespace        = "castai-agent"
  create_namespace = false
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.evictor_ext_version
  values  = var.evictor_ext_values

  set = concat(
    local.set_components_sets,
  )

  depends_on = [helm_release.castai_evictor, helm_release.castai_evictor_self_managed]
}

resource "helm_release" "castai_pod_pinner" {
  count = local.install_standalone_charts && !var.self_managed ? 1 : 0

  name             = "castai-pod-pinner"
  repository       = var.castai_helm_repository
  chart            = "castai-pod-pinner"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.pod_pinner_version
  values  = var.pod_pinner_values

  set = concat(
    [
      {
        name  = "replicaCount"
        value = "0"
      }
    ],
    local.set_cluster_id,
    local.set_apiurl,
    local.set_grpc_url,
    local.set_pod_labels,
    local.set_components_sets,
  )

  set_sensitive = local.set_sensitive_apikey

  depends_on = [helm_release.castai_agent]

  lifecycle {
    ignore_changes = [version]
  }
}

resource "helm_release" "castai_pod_pinner_self_managed" {
  count = local.install_standalone_charts && var.self_managed ? 1 : 0

  name             = "castai-pod-pinner"
  repository       = var.castai_helm_repository
  chart            = "castai-pod-pinner"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.pod_pinner_version
  values  = var.pod_pinner_values

  set = concat(
    [
      {
        name  = "managedByCASTAI"
        value = "false"
      }
    ],
    local.set_cluster_id,
    local.set_apiurl,
    local.set_grpc_url,
    local.set_pod_labels,
    local.set_components_sets,
    try(var.autoscaler_settings.unschedulable_pods.pod_pinner.enabled, null) == false ? [
      {
        name  = "replicaCount"
        value = "0"
      }
    ] : [],
  )

  set_sensitive = local.set_sensitive_apikey

  depends_on = [helm_release.castai_agent]
}

# State migration: castai_spot_handler became conditional (umbrella_enabled)
moved {
  from = helm_release.castai_spot_handler
  to   = helm_release.castai_spot_handler[0]
}

resource "helm_release" "castai_spot_handler" {
  count = local.install_standalone_charts ? 1 : 0

  name             = "castai-spot-handler"
  repository       = var.castai_helm_repository
  chart            = "castai-spot-handler"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.spot_handler_version
  values  = var.spot_handler_values

  set = concat(
    [
      {
        name  = "castai.provider"
        value = "azure"
      },
      {
        name  = "createNamespace"
        value = "false"
      }
    ],
    local.set_apiurl,
    local.set_cluster_id,
    local.set_pod_labels,
    local.set_components_sets,
  )

  depends_on = [helm_release.castai_agent]
}

resource "helm_release" "castai_kvisor" {
  count = var.install_security_agent && local.install_standalone_charts && !var.self_managed ? 1 : 0

  name             = "castai-kvisor"
  repository       = var.castai_helm_repository
  chart            = "castai-kvisor"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases

  values  = var.kvisor_values
  version = var.kvisor_version
  wait    = var.kvisor_wait

  lifecycle {
    ignore_changes = [version]
  }

  set = concat(
    local.set_cluster_id,
    local.set_kvisor_grpc_addr,
    local.set_components_sets,
    [for k, v in var.kvisor_controller_extra_args : {
      name  = "controller.extraArgs.${k}"
      value = v
    }],
  )

  set_sensitive = local.set_sensitive_apikey
}

resource "helm_release" "castai_kvisor_self_managed" {
  count = var.install_security_agent && local.install_standalone_charts && var.self_managed ? 1 : 0

  name             = "castai-kvisor"
  repository       = var.castai_helm_repository
  chart            = "castai-kvisor"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases

  values  = var.kvisor_values
  version = var.kvisor_version
  wait    = var.kvisor_wait

  set = concat(
    local.set_cluster_id,
    local.set_kvisor_grpc_addr,
    local.set_components_sets,
    [for k, v in var.kvisor_controller_extra_args : {
      name  = "controller.extraArgs.${k}"
      value = v
    }],
  )

  set_sensitive = local.set_sensitive_apikey
}

#---------------------------------------------------#
# CAST.AI Workload Autoscaler configuration         #
#---------------------------------------------------#
resource "helm_release" "castai_workload_autoscaler" {
  count = var.install_workload_autoscaler && local.install_standalone_charts && !var.self_managed ? 1 : 0

  name             = "castai-workload-autoscaler"
  repository       = var.castai_helm_repository
  chart            = "castai-workload-autoscaler"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.workload_autoscaler_version
  values  = var.workload_autoscaler_values

  set = concat(
    [
      {
        name  = "castai.apiKeySecretRef"
        value = "castai-cluster-controller"
      },
      {
        name  = "castai.configMapRef"
        value = "castai-cluster-controller"
      },
    ],
    local.set_workload_autoscaler_keep_crds,
    local.set_components_sets,
  )

  depends_on = [helm_release.castai_agent, helm_release.castai_cluster_controller]

  lifecycle {
    ignore_changes = [version]
  }
}

resource "helm_release" "castai_workload_autoscaler_self_managed" {
  count = var.install_workload_autoscaler && local.install_standalone_charts && var.self_managed ? 1 : 0

  name             = "castai-workload-autoscaler"
  repository       = var.castai_helm_repository
  chart            = "castai-workload-autoscaler"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.workload_autoscaler_version
  values  = var.workload_autoscaler_values

  set = concat(
    [
      {
        name  = "castai.apiKeySecretRef"
        value = "castai-cluster-controller"
      },
      {
        name  = "castai.configMapRef"
        value = "castai-cluster-controller"
      },
    ],
    local.set_workload_autoscaler_keep_crds,
    local.set_components_sets,
  )

  depends_on = [helm_release.castai_agent, helm_release.castai_cluster_controller]
}

#----------------------------------------------------#
# CAST.AI Workload Autoscaler Exporter configuration #
#----------------------------------------------------#
resource "helm_release" "castai_workload_autoscaler_exporter" {
  count = var.install_workload_autoscaler_exporter && local.install_standalone_charts && !var.self_managed ? 1 : 0

  name             = "castai-workload-autoscaler-exporter"
  repository       = var.castai_helm_repository
  chart            = "castai-workload-autoscaler-exporter"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.workload_autoscaler_exporter_version
  values  = var.workload_autoscaler_exporter_values

  set = concat(
    [
      {
        name  = "castai.apiKeySecretRef"
        value = "castai-cluster-controller"
      },
      {
        name  = "castai.configMapRef"
        value = "castai-cluster-controller"
      },
    ],
    local.set_components_sets,
  )

  depends_on = [helm_release.castai_agent, helm_release.castai_cluster_controller]

  lifecycle {
    ignore_changes = [version]
  }
}

resource "helm_release" "castai_workload_autoscaler_exporter_self_managed" {
  count = var.install_workload_autoscaler_exporter && local.install_standalone_charts && var.self_managed ? 1 : 0

  name             = "castai-workload-autoscaler-exporter"
  repository       = var.castai_helm_repository
  chart            = "castai-workload-autoscaler-exporter"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.workload_autoscaler_exporter_version
  values  = var.workload_autoscaler_exporter_values

  set = concat(
    [
      {
        name  = "castai.apiKeySecretRef"
        value = "castai-cluster-controller"
      },
      {
        name  = "castai.configMapRef"
        value = "castai-cluster-controller"
      },
    ],
    local.set_components_sets,
  )

  depends_on = [helm_release.castai_agent, helm_release.castai_cluster_controller]
}

#---------------------------------------------------#
# CAST.AI Pod Mutator configuration                 #
#---------------------------------------------------#
resource "helm_release" "castai_pod_mutator" {
  count = var.install_pod_mutator && local.install_standalone_charts && !var.self_managed ? 1 : 0

  name             = "castai-pod-mutator"
  repository       = var.castai_helm_repository
  chart            = "castai-pod-mutator"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.pod_mutator_version
  values  = var.pod_mutator_values

  set = concat(
    local.set_cluster_id,
    local.set_organization_id,
    local.set_apiurl,
    local.set_pod_labels,
    local.set_components_sets,
  )

  set_sensitive = local.set_sensitive_apikey

  depends_on = [helm_release.castai_agent, helm_release.castai_cluster_controller]

  lifecycle {
    ignore_changes = [version]
  }
}

resource "helm_release" "castai_pod_mutator_self_managed" {
  count = var.install_pod_mutator && local.install_standalone_charts && var.self_managed ? 1 : 0

  name             = "castai-pod-mutator"
  repository       = var.castai_helm_repository
  chart            = "castai-pod-mutator"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.pod_mutator_version
  values  = var.pod_mutator_values

  set = concat(
    local.set_cluster_id,
    local.set_organization_id,
    local.set_apiurl,
    local.set_pod_labels,
    local.set_components_sets,
  )

  set_sensitive = local.set_sensitive_apikey

  depends_on = [helm_release.castai_agent, helm_release.castai_cluster_controller]
}

resource "castai_autoscaler_policies" "castai_autoscaler_policies" {
  count = var.autoscaler_settings != null ? 1 : 0

  cluster_id  = castai_aks_cluster.castai_cluster.id
  enabled     = try(var.autoscaler_settings.enabled, null)
  scoped_mode = try(var.autoscaler_settings.scoped_mode, null)

  dynamic "unschedulable_pods" {
    for_each = try(var.autoscaler_settings.unschedulable_pods, null) != null ? [var.autoscaler_settings.unschedulable_pods] : []

    content {
      enabled                           = try(unschedulable_pods.value.enabled, null)
      partial_template_matching_enabled = try(unschedulable_pods.value.partial_template_matching_enabled, null)

      dynamic "pod_pinner" {
        for_each = try(unschedulable_pods.value.pod_pinner, null) != null ? [unschedulable_pods.value.pod_pinner] : []

        content {
          enabled = try(pod_pinner.value.enabled, null)
        }
      }
    }
  }

  dynamic "cluster_limits" {
    for_each = try(var.autoscaler_settings.cluster_limits, null) != null ? [var.autoscaler_settings.cluster_limits] : []

    content {
      enabled = try(cluster_limits.value.enabled, null)

      dynamic "cpu" {
        for_each = try(cluster_limits.value.cpu, null) != null ? [cluster_limits.value.cpu] : []

        content {
          min_cores = try(cpu.value.min_cores, null)
          max_cores = try(cpu.value.max_cores, null)
        }
      }
    }
  }

  dynamic "node_downscaler" {
    for_each = try(var.autoscaler_settings.node_downscaler, null) != null ? [var.autoscaler_settings.node_downscaler] : []

    content {
      empty_nodes_enabled = try(node_downscaler.value.empty_nodes_enabled, null)
      empty_nodes_delay   = try(node_downscaler.value.empty_nodes_delay, null)
    }
  }

  depends_on = [
    helm_release.castai_agent,
    helm_release.castai_evictor,
    helm_release.castai_evictor_self_managed,
    helm_release.castai_evictor_ext,
    helm_release.castai_pod_pinner,
    helm_release.castai_pod_pinner_self_managed
  ]
}

resource "castai_evictor" "castai_evictor" {
  count = var.evictor_settings != null ? 1 : 0

  cluster_id                             = castai_aks_cluster.castai_cluster.id
  enabled                                = try(var.evictor_settings.enabled, null)
  dry_run                                = try(var.evictor_settings.dry_run, null)
  aggressive_mode                        = try(var.evictor_settings.aggressive_mode, null)
  scoped_mode                            = try(var.evictor_settings.scoped_mode, null)
  cycle_interval                         = try(var.evictor_settings.cycle_interval, null)
  node_grace_period_minutes              = try(var.evictor_settings.node_grace_period_minutes, null)
  pod_eviction_failure_back_off_interval = try(var.evictor_settings.pod_eviction_failure_back_off_interval, null)
  ignore_pod_disruption_budgets          = try(var.evictor_settings.ignore_pod_disruption_budgets, null)
  arm64_supported                        = try(var.evictor_settings.arm64_supported, null)
  drain_timeout                          = try(var.evictor_settings.drain_timeout, null)
  drain_rollback_timeout                 = try(var.evictor_settings.drain_rollback_timeout, null)
  emit_node_related_pod_events           = try(var.evictor_settings.emit_node_related_pod_events, null)
  force_disable_karpenter_mode           = try(var.evictor_settings.force_disable_karpenter_mode, null)
  force_disable_live_migration           = try(var.evictor_settings.force_disable_live_migration, null)
  force_disable_pod_mutations            = try(var.evictor_settings.force_disable_pod_mutations, null)
  force_disable_woop                     = try(var.evictor_settings.force_disable_woop, null)
  max_target_nodes_per_cycle             = try(var.evictor_settings.max_target_nodes_per_cycle, null)
  min_target_nodes_per_cycle             = try(var.evictor_settings.min_target_nodes_per_cycle, null)
  pricing_awareness_enabled              = try(var.evictor_settings.pricing_awareness_enabled, null)
  soft_tainting                          = try(var.evictor_settings.soft_tainting, null)
  target_node_percentage                 = try(var.evictor_settings.target_node_percentage, null)
  windows                                = try(var.evictor_settings.windows, null)

  dynamic "pricing_model" {
    for_each = local.evictor_pricing_model
    content {
      base_cpu_cost = try(pricing_model.value.base_cpu_cost, null)
      base_mem_cost = try(pricing_model.value.base_mem_cost, null)
      spot_discount = try(pricing_model.value.spot_discount, null)
    }
  }

}

resource "helm_release" "castai_ai_optimizer_proxy" {
  count = var.install_ai_optimizer && local.install_standalone_charts && !var.self_managed ? 1 : 0

  name             = "castai-ai-optimizer-proxy"
  repository       = var.castai_helm_repository
  chart            = "castai-ai-optimizer-proxy"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.ai_optimizer_version
  values  = var.ai_optimizer_values

  set = concat(
    local.set_cluster_id,
    local.set_apiurl,
    local.set_pod_labels,
    local.set_components_sets,
  )

  set_sensitive = local.set_sensitive_apikey

  depends_on = [
    helm_release.castai_agent,
    helm_release.castai_cluster_controller,
    helm_release.castai_umbrella_cast_managed,
  ]

  lifecycle {
    ignore_changes = [version]
  }
}

resource "helm_release" "castai_ai_optimizer_proxy_self_managed" {
  count = var.install_ai_optimizer && local.install_standalone_charts && var.self_managed ? 1 : 0

  name             = "castai-ai-optimizer-proxy"
  repository       = var.castai_helm_repository
  chart            = "castai-ai-optimizer-proxy"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.ai_optimizer_version
  values  = var.ai_optimizer_values

  set = concat(
    local.set_cluster_id,
    local.set_apiurl,
    local.set_pod_labels,
    local.set_components_sets,
  )

  set_sensitive = local.set_sensitive_apikey

  depends_on = [
    helm_release.castai_agent,
    helm_release.castai_cluster_controller_self_managed,
    helm_release.castai_umbrella_self_managed,
  ]
}

resource "helm_release" "castai_live" {
  count = var.install_live && local.install_standalone_charts ? 1 : 0

  name             = "castai-live"
  repository       = var.castai_helm_repository
  chart            = "castai-live"
  namespace        = "castai-agent"
  create_namespace = true
  cleanup_on_fail  = true
  upgrade_install  = var.overwrite_existing_helm_releases
  wait             = true

  version = var.live_version
  values  = var.live_values

  set = concat(
    local.set_cluster_id,
    local.set_apiurl,
    local.set_components_sets,
  )

  set_sensitive = local.set_sensitive_apikey

  depends_on = [helm_release.castai_agent]
}

data "azurerm_kubernetes_cluster" "aks" {
  count = var.install_omni && !var.self_managed ? 1 : 0

  name                = var.aks_cluster_name
  resource_group_name = var.resource_group
}

module "castai_omni_cluster" {
  count   = var.install_omni && !var.self_managed ? 1 : 0
  source  = "castai/omni-cluster/castai"
  version = "~> 2.0"

  k8s_provider    = "aks"
  api_url         = var.api_url
  api_token       = var.castai_api_token
  organization_id = castai_aks_cluster.castai_cluster.organization_id
  cluster_id      = castai_aks_cluster.castai_cluster.id
  cluster_name    = var.aks_cluster_name

  api_server_address = "https://${data.azurerm_kubernetes_cluster.aks[0].fqdn}"
  pod_cidr           = data.azurerm_kubernetes_cluster.aks[0].network_profile[0].pod_cidr
  service_cidr       = data.azurerm_kubernetes_cluster.aks[0].network_profile[0].service_cidr

  depends_on = [
    helm_release.castai_agent,
    helm_release.castai_cluster_controller,
    helm_release.castai_cluster_controller_self_managed,
    helm_release.castai_umbrella_cast_managed,
    helm_release.castai_umbrella_self_managed,
  ]
}
