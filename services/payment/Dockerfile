# syntax=docker/dockerfile:1.7

# ---- deps stage: production dependencies only, from the lockfile --------------
FROM node:22-alpine AS deps
WORKDIR /app
COPY package.json package-lock.json ./
# npm ci (not npm install): exact versions from the lockfile, and it fails if they drift.
RUN --mount=type=cache,target=/root/.npm \
    npm ci --omit=dev

# ---- runtime stage ------------------------------------------------------------
FROM node:22-alpine AS runtime
ENV NODE_ENV=production
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY package.json tracing.js server.js ./
# The official image ships a non-root "node" user (uid 1000).
USER node
EXPOSE 3000
# Exec form: node itself is PID 1 and receives SIGTERM directly (no /bin/sh in between).
CMD ["node", "server.js"]
