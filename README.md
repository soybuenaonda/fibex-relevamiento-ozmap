# Fibex Telecom — Portal de Reportes de Relevamiento (OZmap)

Portal web estático de reportes de relevamiento alimentado mediante **snapshots semanales seguros** desde la API v2 de OZmap.

## Arquitectura (0 carga en OZmap al consultar)

- **Portal web (`web/`):** 100% estático (HTML/CSS/JS). Lee únicamente `web/data/report.json` / `web/data/report.js`.
  - **Cero llamadas a OZmap** cuando los directivos abren la página.
  - **Cero credenciales** en el navegador.
  - Navegación por **Estados → Proyectos → Zonas (Regiones)**, consolidado por Estado, filtro de tipos de región (excluyendo `MUNICIPIO`, `CUADRANTES`, `ALIADOS COMERCIALES`, `SOCIOS ESTRATEGICOS` y `HUB` por defecto) y **exportación a Excel (CSV)**.
- **Cliente API seguro (`src/OzmapClient.ps1`):** cumple estrictamente las [API Limits & Best Practices de OZmap](https://ozmap.stoplight.io/docs/ozmap/1e02def2e65d7-api-limits-and-best-practices):
  - Validación estricta `1 <= limit <= 1000` (evita HTTP `422`).
  - Paginación por cursor (`hasNextPage` / `nextUrl` / `lastSeenId`).
  - Uso de `select` mínimo y consultas `limit=1` para obtener totales sin descargar miles de registros.
  - Pausa configurable entre peticiones (`OZMAP_REQUEST_DELAY_MS`) y reintentos con *exponential backoff* ante HTTP `429`.
- **Sincronizador semanal (`scripts/sync-ozmap.ps1` + `.github/workflows/weekly-sync.yml`):**
  - Diseñado para ejecutarse **1 vez por semana en la madrugada** (domingo 3:00 AM VET) o manualmente.

## Cómo abrir el portal ahora mismo

1. Abre directamente [web/index.html](web/index.html) con doble clic en tu navegador (funciona sin instalar ningún servidor).

## Cómo publicar gratis y en privado con GitHub

1. Crea un **repositorio PRIVADO** en GitHub y sube este proyecto (`.env` está excluido en `.gitignore`, **nunca subas tu `.env`**).
2. En **GitHub → Settings → Secrets and variables → Actions**, agrega los 3 secretos:
   - `OZMAP_BASE_URL`
   - `OZMAP_CLIENT_ID`
   - `OZMAP_CLIENT_SECRET`
3. Conecta el repositorio privado a **Cloudflare Pages** o **Vercel** (plan gratuito) apuntando al directorio `web/`.
4. *(Opcional)* Activa **Cloudflare Access** (plan gratis hasta 50 usuarios) para que solo puedan entrar correos corporativos de Fibex.
