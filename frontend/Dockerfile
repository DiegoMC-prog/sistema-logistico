# ---- compilacion ----
FROM node:24-slim AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY . .
RUN npm run build

# ---- servidor web ----
# Variante oficial sin privilegios: Nginx corre como el usuario nginx (uid 101), no como root, y por eso escucha en
# el 8080 (los puertos < 1024 exigen root). Rama estable 1.30.
FROM nginxinc/nginx-unprivileged:1.30-alpine
# La imagen base puede llevar semanas sin reconstruirse: se aplican los parches de seguridad de Alpine al construir
USER root
RUN apk upgrade --no-cache
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY security-headers.conf /etc/nginx/snippets/security-headers.conf
COPY --from=build /app/dist/frontend/browser /usr/share/nginx/html
# Explicito aunque la imagen ya lo fija: los archivos se copian como root (solo lectura) y Nginx corre como nginx
USER 101
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --retries=3 CMD wget -q --spider http://127.0.0.1:8080/ || exit 1
