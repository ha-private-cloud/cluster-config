resource "kubernetes_namespace" "lab_uis" {
  metadata {
    name = "lab-uis"
  }
}

resource "kubernetes_service" "lab_ui" {
  for_each = var.lab_uis

  metadata {
    name      = each.key
    namespace = kubernetes_namespace.lab_uis.metadata[0].name
  }

  spec {
    port {
      name        = "https"
      port        = 443
      target_port = each.value.port
    }
  }
}

resource "kubernetes_endpoint_slice_v1" "lab_ui" {
  for_each = var.lab_uis

  metadata {
    name      = each.key
    namespace = kubernetes_namespace.lab_uis.metadata[0].name
    labels = {
      "kubernetes.io/service-name" = kubernetes_service.lab_ui[each.key].metadata[0].name
    }
  }

  address_type = "IPv4"

  dynamic "endpoint" {
    for_each = each.value.addresses

    content {
      addresses = [endpoint.value]

      condition {
        ready = true
      }
    }
  }

  port {
    name         = "https"
    port         = each.value.port
    app_protocol = "https"
  }
}

resource "kubernetes_ingress_v1" "lab_ui" {
  for_each = var.lab_uis

  metadata {
    name      = each.key
    namespace = kubernetes_namespace.lab_uis.metadata[0].name
    annotations = {
      "nginx.ingress.kubernetes.io/backend-protocol"                 = "HTTPS"
      "nginx.ingress.kubernetes.io/proxy-body-size"                  = "0"
      "nginx.ingress.kubernetes.io/proxy-request-buffering"          = "off"
      "nginx.ingress.kubernetes.io/proxy-read-timeout"               = "3600"
      "nginx.ingress.kubernetes.io/proxy-send-timeout"               = "3600"
      "nginx.ingress.kubernetes.io/affinity"                         = "cookie"
      "nginx.ingress.kubernetes.io/session-cookie-name"              = "lab-ui"
      "nginx.ingress.kubernetes.io/session-cookie-change-on-failure" = "true"
    }
  }

  spec {
    ingress_class_name = "nginx"

    # No secret_name, so ingress-nginx serves its default Let's Encrypt certificate.
    tls {
      hosts = [each.value.hostname]
    }

    dynamic "tls" {
      for_each = compact([each.value.legacy_hostname])

      content {
        hosts       = [tls.value]
        secret_name = var.ingress_tls_secret_name
      }
    }

    dynamic "rule" {
      for_each = compact([each.value.hostname, each.value.legacy_hostname])

      content {
        host = rule.value

        http {
          path {
            path      = "/"
            path_type = "Prefix"

            backend {
              service {
                name = kubernetes_service.lab_ui[each.key].metadata[0].name
                port {
                  name = "https"
                }
              }
            }
          }
        }
      }
    }
  }
}
