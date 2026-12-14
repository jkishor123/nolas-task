output "cluster_name" {
  value = kind_cluster.this.name
}

output "kubeconfig_context" {
  value = "kind-${kind_cluster.this.name}"
}

output "app_url" {
  value = "https://mailer.localtest.me:${var.https_port}"
}
