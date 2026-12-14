import os
import smtplib
import sys
import unittest
from unittest import mock

os.environ.update(SMTP_HOST="smtp.test", API_TOKEN="secret-token", ALLOWED_RECIPIENT_DOMAINS="example.test", RATE_LIMIT_PER_MINUTE="5")
sys.path.insert(0, os.path.dirname(os.path.dirname(__file__)))
import app as mailer  # noqa: E402
import importlib.util  # noqa: E402

_spec = importlib.util.spec_from_file_location("gunicorn_conf", os.path.join(os.path.dirname(os.path.dirname(__file__)), "gunicorn.conf.py"))
gunicorn_conf = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(gunicorn_conf)
sys.modules["gunicorn_conf"] = gunicorn_conf

AUTH = {"Authorization": "Bearer secret-token"}
GOOD = {"to": "dev@example.test", "subject": "hi", "body": "hello"}


class MailerTests(unittest.TestCase):
    def setUp(self):
        self.c = mailer.app.test_client()
        mailer._window.update(start=mailer.time.monotonic(), count=0)

    def post(self, data=GOOD, headers=AUTH):
        return self.c.post("/send", json=data, headers=headers)

    def test_health_and_ready(self):
        self.assertEqual(self.c.get("/healthz").status_code, 200)
        self.assertEqual(self.c.get("/readyz").status_code, 200)

    def test_not_ready_without_config(self):
        with mock.patch.object(mailer, "SMTP_HOST", ""):
            self.assertEqual(self.c.get("/readyz").status_code, 503)

    def test_rejects_missing_or_wrong_token(self):
        self.assertEqual(self.post(headers={}).status_code, 401)
        self.assertEqual(self.post(headers={"Authorization": "Bearer nope"}).status_code, 401)

    def test_empty_configured_token_never_authorizes(self):
        with mock.patch.object(mailer, "API_TOKEN", ""):
            self.assertEqual(self.post(headers={"Authorization": "Bearer "}).status_code, 401)

    def test_sends_through_smtp(self):
        with mock.patch("smtplib.SMTP") as smtp:
            r = self.post()
        self.assertEqual(r.status_code, 202)
        smtp.return_value.__enter__.return_value.send_message.assert_called_once()

    def test_domain_not_allowed(self):
        self.assertEqual(self.post({**GOOD, "to": "x@evil.test"}).status_code, 403)

    def test_header_injection_rejected(self):
        self.assertEqual(self.post({**GOOD, "subject": "a\r\nBcc: x@example.test"}).status_code, 422)

    def test_bad_payloads(self):
        self.assertEqual(self.c.post("/send", data="nope", headers=AUTH).status_code, 400)
        self.assertEqual(self.post({**GOOD, "to": "not-an-email"}).status_code, 422)
        self.assertEqual(self.post({**GOOD, "body": 5}).status_code, 422)

    def test_smtp_failure_is_502_and_counted(self):
        before = mailer.SMTP_ERRORS._value.get()
        with mock.patch("smtplib.SMTP", side_effect=smtplib.SMTPConnectError(421, "down")):
            r = self.post()
        self.assertEqual(r.status_code, 502)
        self.assertEqual(mailer.SMTP_ERRORS._value.get(), before + 1)

    def test_rate_limit(self):
        with mock.patch("smtplib.SMTP"):
            codes = [self.post().status_code for _ in range(7)]
        self.assertEqual(codes[:5], [202] * 5)
        self.assertEqual(codes[5:], [429, 429])

    def test_metrics_are_not_served_on_the_api_port(self):
        self.assertEqual(self.c.get("/metrics").status_code, 404)

    def test_metrics_listener_serves_the_apps_counters(self):
        # The separate listener started by gunicorn.conf.py exposes the same default registry.
        import socket
        import urllib.request
        import gunicorn_conf
        with socket.socket() as s:  # find a free port
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        server = mock.Mock()
        with mock.patch.dict(os.environ, {"METRICS_PORT": str(port)}):
            gunicorn_conf.post_fork(server, mock.Mock(pid=1))
        body = urllib.request.urlopen(f"http://127.0.0.1:{port}/metrics", timeout=5).read()
        self.assertIn(b"mailer_emails_sent_total", body)

    def test_metrics_listener_can_be_disabled(self):
        import gunicorn_conf
        with mock.patch.dict(os.environ, {"METRICS_PORT": "0"}), mock.patch.object(gunicorn_conf, "start_http_server") as start:
            gunicorn_conf.post_fork(mock.Mock(), mock.Mock(pid=1))
        start.assert_not_called()


if __name__ == "__main__":
    unittest.main()
