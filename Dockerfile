FROM python:3.12-slim
WORKDIR /app
COPY app/decision.py app/version.py app/http_app.py ./
# Skrót commita podaje pipeline (--build-arg); pozwala powiązać działający kontener z kodem.
ARG GIT_SHA=local
ENV GIT_SHA=$GIT_SHA PORT=8080 PYTHONUNBUFFERED=1
LABEL org.opencontainers.image.revision=$GIT_SHA
USER 10001
EXPOSE 8080
CMD ["python", "http_app.py"]
