"""Gunicorn settings and Prometheus multiprocess lifecycle hooks."""

import os

from prometheus_flask_exporter.multiprocess import (
    GunicornPrometheusMetrics,
)

# Hosts may inject PORT; Docker Compose has none, so fall back to 5000.
bind = f"0.0.0.0:{os.environ.get('PORT', '5000')}"
workers = int(os.environ.get('WEB_CONCURRENCY', '2'))
threads = 4
timeout = 60
preload_app = True


def when_ready(server):
    """Expose aggregated worker metrics only inside the Docker network."""
    GunicornPrometheusMetrics.start_http_server_when_ready(8000)


def child_exit(server, worker):
    """Remove stale metric files when Gunicorn replaces a worker."""
    GunicornPrometheusMetrics.mark_process_dead_on_child_exit(worker.pid)
