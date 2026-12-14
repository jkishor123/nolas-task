"""Gunicorn settings that cannot be expressed on the command line.

Metrics are served on their own port, separate from the API port, so the ingress (which routes only the
API port) never exposes them. Prometheus reaches the metrics port inside the cluster; a network policy limits who.

This relies on a single worker process (see --workers 1 in the Dockerfile): the default metrics registry and the
listener live in that process. With several workers the second one could not bind the port, and each would count separately.
"""
import os

from prometheus_client import start_http_server


def post_fork(server, worker):
    port = int(os.environ.get("METRICS_PORT", "9100"))
    if port:
        start_http_server(port)
        server.log.info("metrics listener on port %s (worker %s)", port, worker.pid)
