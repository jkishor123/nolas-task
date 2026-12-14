variable "cluster_name" {
  type    = string
  default = "nolas"
}

variable "node_image" {
  description = "Pinned kind node image (Kubernetes version)."
  type        = string
  default     = "kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5"
}

variable "http_port" {
  description = "Host port bound to the ingress controller's HTTP entrypoint (loopback only)."
  type        = number
  default     = 80
}

variable "https_port" {
  description = "Host port bound to the ingress controller's HTTPS entrypoint (loopback only)."
  type        = number
  default     = 443
}
