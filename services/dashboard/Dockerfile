# syntax=docker/dockerfile:1.7
# nginx-unprivileged: runs as uid 101 and listens on 8080, so no root is needed
# to bind a port and the container works with cap_drop: ALL + read_only.
FROM nginxinc/nginx-unprivileged:1.27-alpine
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY public/ /usr/share/nginx/html/
EXPOSE 8080
