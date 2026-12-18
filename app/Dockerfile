FROM python:3.12-alpine

ARG APP_VERSION=v1
ENV APP_VERSION=${APP_VERSION} \
    PYTHONUNBUFFERED=1

RUN addgroup -S appgroup && adduser -S appuser -G appgroup

WORKDIR /app
COPY server.py /app/server.py

USER appuser
EXPOSE 8080

CMD ["python3", "/app/server.py"]
