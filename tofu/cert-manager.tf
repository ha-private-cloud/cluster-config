resource "kubernetes_namespace" "cert_manager" {
  metadata {
    name = var.cert_manager_namespace
  }
}

resource "kubernetes_secret" "cert_manager_cloudflare" {
  metadata {
    name      = "cloudflare-dns-token"
    namespace = kubernetes_namespace.cert_manager.metadata[0].name
  }

  data = {
    "api-token" = var.cert_manager_cloudflare_api_token
  }
}

resource "helm_release" "cert_manager" {
  name       = "cert-manager"
  repository = "https://charts.jetstack.io"
  chart      = "cert-manager"
  version    = var.cert_manager_chart_version
  namespace  = kubernetes_namespace.cert_manager.metadata[0].name

  values = [file("${path.module}/../values/cert-manager.yaml")]
}

# A separate release because Helm can't create issuers until cert-manager's CRDs exist.
resource "helm_release" "lab_certificates" {
  name      = "lab-certificates"
  chart     = "${path.module}/../charts/lab-certificates"
  namespace = kubernetes_namespace.ingress_nginx.metadata[0].name

  values = [yamlencode({
    issuer     = var.lab_certificate_issuer
    dnsNames   = var.lab_certificate_names
    secretName = "lab-tls"
    cloudflare = {
      zone      = "clusterkeep.com"
      secretRef = kubernetes_secret.cert_manager_cloudflare.metadata[0].name
    }
  })]

  depends_on = [helm_release.cert_manager]
}
