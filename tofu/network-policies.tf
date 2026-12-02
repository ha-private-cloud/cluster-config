data "kubernetes_nodes" "all" {}

locals {
  np_ingress_cidrs = flatten([
    for node in data.kubernetes_nodes.all.nodes : [
      "${cidrhost(node.spec[0].pod_cidr, 0)}/32",
      "${cidrhost(node.spec[0].pod_cidr, 1)}/32",
    ] if !contains(keys(node.metadata[0].labels), "node-role.kubernetes.io/control-plane")
  ])

  np_private_cidrs = ["10.0.0.0/8", "100.64.0.0/10", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16"]

  np_tunnel_namespaces = [for r in var.cloudflare_tunnel_ingress : r.namespace]

  np_pods = {
    for env in var.network_policy_environments : env => {
      clusterkeep_ui   = { namespace = var.clusterkeep_ui_namespaces[env], labels = { "app.kubernetes.io/name" = "clusterkeep-ui" }, port = 5000 }
      storage_ui       = { namespace = var.storage_ui_namespaces[env], labels = { "app.kubernetes.io/name" = "storage-ui" }, port = 5000 }
      admin_ui         = { namespace = var.admin_ui_namespaces[env], labels = { "app.kubernetes.io/name" = "admin-ui" }, port = 5000 }
      auth_api         = { namespace = var.auth_api_namespaces[env], labels = { "app.kubernetes.io/name" = "auth-api" }, port = 8000 }
      auth_postgres    = { namespace = var.auth_api_namespaces[env], labels = { "app" = "auth-api-postgres" }, port = 5432 }
      auth_redis       = { namespace = var.auth_api_namespaces[env], labels = { "app" = "auth-api-redis" }, port = 6379 }
      storage_api      = { namespace = var.storage_api_namespaces[env], labels = { "app.kubernetes.io/name" = "storage-api" }, port = 8000 }
      storage_postgres = { namespace = var.storage_api_namespaces[env], labels = { "app" = "storage-api-postgres" }, port = 5432 }
      storage_redis    = { namespace = var.storage_api_namespaces[env], labels = { "app" = "storage-api-redis" }, port = 6379 }
    }
  }

  np_calls = {
    clusterkeep_ui   = ["auth_api", "storage_api"]
    storage_ui       = ["auth_api", "storage_api"]
    admin_ui         = ["auth_api", "storage_api"]
    auth_api         = ["auth_postgres", "auth_redis"]
    storage_api      = ["storage_postgres", "storage_redis", "auth_api"]
    auth_postgres    = []
    auth_redis       = []
    storage_postgres = []
    storage_redis    = []
  }

  np_published      = ["clusterkeep_ui", "storage_ui", "admin_ui", "auth_api"]
  np_internet_ports = { admin_ui = [443] }

  np_workloads = merge([
    for env, pods in local.np_pods : {
      for name, pod in pods : "${env}/${name}" => merge(pod, {
        name         = replace(name, "_", "-")
        from_ingress = contains(local.np_published, name) && !contains(local.np_tunnel_namespaces, pod.namespace)
        from_tunnel  = contains(local.np_published, name) && contains(local.np_tunnel_namespaces, pod.namespace)
        callers      = [for caller, targets in local.np_calls : pods[caller] if contains(targets, name)]
        targets      = [for target in local.np_calls[name] : pods[target]]
        internet     = lookup(local.np_internet_ports, name, [])
        needs_dns    = length(local.np_calls[name]) > 0
      })
    }
  ]...)

  np_namespaces = toset([for w in local.np_workloads : w.namespace])
}

resource "kubernetes_network_policy_v1" "default_deny" {
  for_each = local.np_namespaces

  metadata {
    name      = "default-deny"
    namespace = each.value
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
  }

  depends_on = [kubernetes_network_policy_v1.workload]
}

resource "kubernetes_network_policy_v1" "workload" {
  for_each = local.np_workloads

  metadata {
    name      = each.value.name
    namespace = each.value.namespace
  }

  spec {
    pod_selector {
      match_labels = each.value.labels
    }

    policy_types = ["Ingress", "Egress"]

    dynamic "ingress" {
      for_each = each.value.callers
      content {
        from {
          namespace_selector {
            match_labels = { "kubernetes.io/metadata.name" = ingress.value.namespace }
          }
          pod_selector {
            match_labels = ingress.value.labels
          }
        }
        ports {
          port     = each.value.port
          protocol = "TCP"
        }
      }
    }

    dynamic "ingress" {
      for_each = each.value.from_ingress ? [1] : []
      content {
        dynamic "from" {
          for_each = local.np_ingress_cidrs
          content {
            ip_block {
              cidr = from.value
            }
          }
        }
        ports {
          port     = each.value.port
          protocol = "TCP"
        }
      }
    }

    dynamic "ingress" {
      for_each = each.value.from_tunnel ? [1] : []
      content {
        from {
          namespace_selector {
            match_labels = { "kubernetes.io/metadata.name" = kubernetes_namespace.infra.metadata[0].name }
          }
          pod_selector {
            match_labels = { "app.kubernetes.io/name" = "cloudflare-tunnel" }
          }
        }
        ports {
          port     = each.value.port
          protocol = "TCP"
        }
      }
    }

    dynamic "egress" {
      for_each = each.value.needs_dns ? [1] : []
      content {
        to {
          namespace_selector {
            match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
          }
          pod_selector {
            match_labels = { "k8s-app" = "kube-dns" }
          }
        }
        ports {
          port     = 53
          protocol = "UDP"
        }
        ports {
          port     = 53
          protocol = "TCP"
        }
      }
    }

    dynamic "egress" {
      for_each = each.value.targets
      content {
        to {
          namespace_selector {
            match_labels = { "kubernetes.io/metadata.name" = egress.value.namespace }
          }
          pod_selector {
            match_labels = egress.value.labels
          }
        }
        ports {
          port     = egress.value.port
          protocol = "TCP"
        }
      }
    }

    dynamic "egress" {
      for_each = each.value.internet
      content {
        to {
          ip_block {
            cidr   = "0.0.0.0/0"
            except = local.np_private_cidrs
          }
        }
        ports {
          port     = egress.value
          protocol = "TCP"
        }
      }
    }
  }

  lifecycle {
    precondition {
      condition     = length(local.np_ingress_cidrs) > 0
      error_message = "No worker pod ranges found, so ingress-nginx would be blocked."
    }
  }
}
