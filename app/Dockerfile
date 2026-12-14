FROM python:3.14-slim AS build
WORKDIR /w
COPY requirements.txt .
RUN pip install --no-cache-dir --root-user-action=ignore --prefix=/install -r requirements.txt

FROM python:3.14-slim
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
COPY --from=build /install /usr/local
# The runtime never installs packages: drop pip (and the vendored copies it carries that scanners flag).
RUN pip uninstall -y --root-user-action=ignore pip
WORKDIR /app
COPY app.py gunicorn.conf.py ./
# Unprivileged user; the chart also sets a read-only root filesystem.
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app
USER 10001
EXPOSE 8080 9100
CMD ["gunicorn", "-c", "gunicorn.conf.py", "--bind", "0.0.0.0:8080", "--workers", "1", "--threads", "4", "--access-logfile", "-", "app:app"]
