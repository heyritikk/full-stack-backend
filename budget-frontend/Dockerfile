# ---------- Stage 1: build ----------
FROM node:20-alpine AS build
WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts

COPY . .
RUN npm run build -- --configuration production

# ---------- Stage 2: runtime ----------
FROM nginxinc/nginx-unprivileged:alpine-slim AS final

# Root pe switch karo — sirf update ke liye
USER root
RUN apk update && apk upgrade --no-cache

# Wapas non-root pe aao (security best practice)
USER 101

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist/planera-frontend/browser /usr/share/nginx/html

EXPOSE 8080

CMD ["/bin/sh", "-c", "printf 'window.__env = { apiUrl: \"%s\" };\\n' \"${API_URL:-http://localhost:5078/api}\" > /tmp/env.js && exec nginx -g 'daemon off;'"]