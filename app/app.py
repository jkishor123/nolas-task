"""Mailer: a tiny service that sends an email through an SMTP server.

POST /send  {"to": "...", "subject": "...", "body": "..."}   (Bearer token required)
GET  /healthz  process is up        GET /readyz  configuration is present
GET  /metrics  Prometheus metrics

Configuration comes from the environment. The API token and SMTP password are read from
Kubernetes Secrets (never from the image) and are never logged.
"""
import json
import logging
import os
import re
import smtplib
import sys
import threading
import time
import uuid
from email.message import EmailMessage

from flask import Flask, jsonify, request
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

SMTP_HOST = os.environ.get("SMTP_HOST", "")
SMTP_PORT = int(os.environ.get("SMTP_PORT", "1025"))
SMTP_USER = os.environ.get("SMTP_USER", "")
SMTP_PASSWORD = os.environ.get("SMTP_PASSWORD", "")
SMTP_TIMEOUT = float(os.environ.get("SMTP_TIMEOUT_SECONDS", "5"))
MAIL_FROM = os.environ.get("MAIL_FROM", "mailer@example.test")
API_TOKEN = os.environ.get("API_TOKEN", "")
# Only these recipient domains are accepted, so the service cannot be used as an open relay.
ALLOWED_DOMAINS = {d.strip().lower() for d in os.environ.get("ALLOWED_RECIPIENT_DOMAINS", "example.test").split(",") if d.strip()}
RATE_LIMIT_PER_MINUTE = int(os.environ.get("RATE_LIMIT_PER_MINUTE", "30"))

EMAIL_RE = re.compile(r"^[A-Za-z0-9._%+-]{1,64}@([A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63})$")

EMAILS_SENT = Counter("mailer_emails_sent_total", "Emails accepted by the SMTP server")
SMTP_ERRORS = Counter("mailer_smtp_errors_total", "Failed attempts to send through SMTP")
REQUESTS = Counter("mailer_http_requests_total", "HTTP requests", ["endpoint", "status"])
SEND_SECONDS = Histogram("mailer_send_duration_seconds", "Time spent sending one email")


class JsonFormatter(logging.Formatter):
    def format(self, record):
        entry = {"ts": self.formatTime(record, "%Y-%m-%dT%H:%M:%S%z"), "level": record.levelname, "msg": record.getMessage()}
        entry.update(getattr(record, "fields", {}))
        return json.dumps(entry)


handler = logging.StreamHandler(sys.stdout)
handler.setFormatter(JsonFormatter())
log = logging.getLogger("mailer")
log.addHandler(handler)
log.setLevel(logging.INFO)
log.propagate = False

app = Flask(__name__)

_window = {"start": time.monotonic(), "count": 0}
_window_lock = threading.Lock()


def rate_limited():
    """Fixed one-minute window, per pod. A shared limit would need an external store."""
    with _window_lock:
        now = time.monotonic()
        if now - _window["start"] >= 60:
            _window["start"], _window["count"] = now, 0
        _window["count"] += 1
        return _window["count"] > RATE_LIMIT_PER_MINUTE


def respond(endpoint, status, payload):
    REQUESTS.labels(endpoint, str(status)).inc()
    return jsonify(payload), status


def authorized():
    header = request.headers.get("Authorization", "")
    supplied = header[7:] if header.startswith("Bearer ") else ""
    # Constant-time comparison; an empty configured token never authorizes anything.
    import hmac
    return bool(API_TOKEN) and hmac.compare_digest(supplied, API_TOKEN)


@app.get("/healthz")
def healthz():
    return "ok", 200


@app.get("/readyz")
def readyz():
    # Ready when configured. It deliberately does not depend on the SMTP server, so an SMTP
    # outage shows up as failed sends (and an alert), not as every pod leaving the load balancer.
    missing = [n for n, v in (("SMTP_HOST", SMTP_HOST), ("API_TOKEN", API_TOKEN)) if not v]
    return (jsonify({"missing": missing}), 503) if missing else ("ready", 200)


@app.get("/metrics")
def metrics():
    return generate_latest(), 200, {"Content-Type": CONTENT_TYPE_LATEST}


@app.post("/send")
def send():
    if not authorized():
        return respond("send", 401, {"error": "unauthorized"})
    if rate_limited():
        return respond("send", 429, {"error": "rate limit exceeded"})

    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        return respond("send", 400, {"error": "expected a JSON object"})
    to, subject, body = data.get("to", ""), data.get("subject", ""), data.get("body", "")
    if not all(isinstance(v, str) for v in (to, subject, body)):
        return respond("send", 422, {"error": "to, subject and body must be strings"})
    match = EMAIL_RE.match(to)
    if not match or any(c in subject + to for c in "\r\n") or not subject or len(subject) > 200 or len(body) > 10000:
        return respond("send", 422, {"error": "invalid recipient, subject or body"})
    if match.group(1).lower() not in ALLOWED_DOMAINS:
        return respond("send", 403, {"error": "recipient domain not allowed"})

    message_id = uuid.uuid4().hex
    msg = EmailMessage()
    msg["From"], msg["To"], msg["Subject"], msg["X-Request-Id"] = MAIL_FROM, to, subject, message_id
    msg.set_content(body)
    try:
        with SEND_SECONDS.time(), smtplib.SMTP(SMTP_HOST, SMTP_PORT, timeout=SMTP_TIMEOUT) as smtp:
            if SMTP_USER:
                smtp.login(SMTP_USER, SMTP_PASSWORD)
            smtp.send_message(msg)
    except (smtplib.SMTPException, OSError) as exc:
        SMTP_ERRORS.inc()
        log.error("smtp send failed", extra={"fields": {"request_id": message_id, "error": type(exc).__name__}})
        return respond("send", 502, {"error": "mail server unavailable", "id": message_id})

    EMAILS_SENT.inc()
    log.info("email accepted", extra={"fields": {"request_id": message_id, "recipient_domain": match.group(1).lower()}})
    return respond("send", 202, {"status": "accepted", "id": message_id})
