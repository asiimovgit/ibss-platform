FROM python:3.15-alpine

ARG APP_VERSION=v1
ENV APP_VERSION=${APP_VERSION} \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

RUN addgroup -S -g 10001 appgroup && adduser -S -u 10001 -G appgroup appuser

WORKDIR /app
COPY server.py /app/server.py

USER appuser
EXPOSE 8080

CMD ["python3", "/app/server.py"]
