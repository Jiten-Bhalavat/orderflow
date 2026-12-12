# syntax=docker/dockerfile:1.7

FROM python:3.12-slim AS build
ENV PIP_DISABLE_PIP_VERSION_CHECK=1
RUN python -m venv /venv
COPY requirements.txt .
RUN --mount=type=cache,target=/root/.cache/pip \
    /venv/bin/pip install -r requirements.txt

FROM python:3.12-slim AS runtime
ENV PATH=/venv/bin:$PATH PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app
# A new named volume copies the ownership of the directory it is mounted over.
# Create it here, owned by the app user, or a fresh volume shows up as root:root.
RUN mkdir -p /data/outbox && chown 10001:10001 /data/outbox
COPY --from=build /venv /venv
WORKDIR /app
COPY --from=common common.py ./
COPY app.py ./
USER 10001
CMD ["python", "app.py"]
