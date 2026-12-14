# Local Kubernetes for the email app: one kind cluster, plus the platform pieces the chart needs.
# The app itself is installed by `make deploy` (Helm), not here, so Terraform owns the platform
# and the chart owns the workload.

resource "kind_cluster" "this" {
  name           = var.cluster_name
  node_image     = var.node_image
  wait_for_ready = true

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    node {
      role = "control-plane"
      labels = {
        "ingress-ready" = "true"
      }

      # Exposure model: only the ingress controller is reachable from the host, and only on loopback.
      extra_port_mappings {
        container_port = 80
        host_port      = var.http_port
        listen_address = "127.0.0.1"
      }
      extra_port_mappings {
        container_port = 443
        host_port      = var.https_port
        listen_address = "127.0.0.1"
      }
    }

    node {
      role = "worker"
    }
    node {
      role = "worker"
    }
  }
}

provider "helm" {
  kubernetes = {
    host                   = kind_cluster.this.endpoint
    cluster_ca_certificate = kind_cluster.this.cluster_ca_certificate
    client_certificate     = kind_cluster.this.client_certificate
    client_key             = kind_cluster.this.client_key
  }
}

resource "helm_release" "cert_manager" {
  name             = "cert-manager"
  repository       = "https://charts.jetstack.io"
  chart            = "cert-manager"
  version          = "v1.21.3"
  namespace        = "cert-manager"
  create_namespace = true
  wait             = true
  set = [{
    name  = "crds.enabled"
    value = "true"
  }]
}

resource "helm_release" "metrics_server" {
  name       = "metrics-server"
  repository = "https://kubernetes-sigs.github.io/metrics-server/"
  chart      = "metrics-server"
  version    = "3.14.0"
  namespace  = "kube-system"
  wait       = true
  # kind kubelets use self-signed certificates; this is acceptable for a local cluster only.
  set = [{
    name  = "args[0]"
    value = "--kubelet-insecure-tls"
  }]
}

resource "helm_release" "traefik" {
  name             = "traefik"
  repository       = "https://traefik.github.io/charts"
  chart            = "traefik"
  version          = "43.2.0"
  namespace        = "traefik"
  create_namespace = true
  wait             = true

  values = [yamlencode({
    # Bind the controller to the kind node's ports 80/443 (mapped to loopback above).
    ports = {
      web       = { hostPort = 80 }
      websecure = { hostPort = 443 }
    }
    service      = { spec = { type = "ClusterIP" } }
    nodeSelector = { "ingress-ready" = "true" }
    tolerations = [{
      key      = "node-role.kubernetes.io/control-plane"
      operator = "Exists"
      effect   = "NoSchedule"
    }]
    providers = {
      kubernetesIngress = { publishedService = { enabled = false } }
    }
  })]
}

# ── Monitoring: metrics + alerts (Prometheus, Alertmanager, Grafana) and logs (Loki + Alloy) ──
resource "helm_release" "kube_prometheus_stack" {
  name             = "kps"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = "96.2.1"
  namespace        = "monitoring"
  create_namespace = true
  wait             = true
  timeout          = 600
  values           = [file("${path.module}/../../../monitoring/kube-prometheus-stack.yaml")]
}

resource "helm_release" "loki" {
  name       = "loki"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "loki"
  version    = "7.7.0"
  namespace  = "monitoring"
  wait       = true
  timeout    = 600
  values     = [file("${path.module}/../../../monitoring/loki.yaml")]
  depends_on = [helm_release.kube_prometheus_stack]
}

resource "helm_release" "alloy" {
  name       = "alloy"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = "1.16.1"
  namespace  = "monitoring"
  wait       = true
  values     = [file("${path.module}/../../../monitoring/alloy.yaml")]
  depends_on = [helm_release.loki]
}
