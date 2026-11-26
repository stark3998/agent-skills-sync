# syntax=docker/dockerfile:1.7
# One image, three entrypoints:
#   web       : uvicorn app.main:app            (default CMD)
#   scheduler : python -m app.jobs.scheduler    (ACA cron job)
#   worker    : python -m app.jobs.worker       (ACA queue-triggered job)

FROM node:22-alpine AS frontend
WORKDIR /src/frontend
COPY frontend/package*.json ./
RUN npm ci --no-audit --no-fund
COPY frontend/ ./
RUN npm run build

FROM python:3.12-slim AS runtime
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 ENV=azure
WORKDIR /srv
COPY backend/pyproject.toml ./
COPY backend/app ./app
RUN pip install --upgrade pip && pip install . && rm -rf /root/.cache
COPY --from=frontend /src/frontend/dist ./app/static
RUN useradd --create-home --uid 10001 appuser
USER appuser
EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers", "--forwarded-allow-ips", "*"]
