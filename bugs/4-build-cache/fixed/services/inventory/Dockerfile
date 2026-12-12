# syntax=docker/dockerfile:1.7

# ---- build stage: create a virtualenv with the dependencies -------------------
FROM python:3.12-slim AS build
ENV PIP_DISABLE_PIP_VERSION_CHECK=1
RUN python -m venv /venv
# requirements.txt first: this slow layer is rebuilt only when dependencies change.
COPY requirements.txt .
RUN --mount=type=cache,target=/root/.cache/pip \
    /venv/bin/pip install -r requirements.txt

# ---- runtime stage: just the venv and our code --------------------------------
FROM python:3.12-slim AS runtime
ENV PATH=/venv/bin:$PATH PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app
COPY --from=build /venv /venv
WORKDIR /app
# Code stays owned by root: the app user can read it but not change it.
COPY --from=common common.py ./
COPY app.py ./
USER 10001
CMD ["python", "app.py"]
