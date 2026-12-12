# ─────────────────────────────────────────────────────────────────
# Praxova Admin Portal — Production Container
# ─────────────────────────────────────────────────────────────────
# Multi-stage build: restore/build in SDK image, run in slim ASP.NET image
# Build context must be the project root (not admin/dotnet/)

# Stage 1: Build
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
WORKDIR /src

# Copy project files first for layer caching
COPY admin/dotnet/src/Praxova.Admin.Core/Praxova.Admin.Core.csproj Praxova.Admin.Core/
COPY admin/dotnet/src/Praxova.Admin.Infrastructure/Praxova.Admin.Infrastructure.csproj Praxova.Admin.Infrastructure/
COPY admin/dotnet/src/Praxova.Admin.Web/Praxova.Admin.Web.csproj Praxova.Admin.Web/

# Restore dependencies (cached unless csproj files change)
RUN dotnet restore Praxova.Admin.Web/Praxova.Admin.Web.csproj

# Copy all source code
COPY admin/dotnet/src/ .

# Build release
WORKDIR /src/Praxova.Admin.Web
RUN dotnet publish -c Release -o /app/publish --no-restore
# Without blazor.web.js the UI renders but nothing on it is interactive (see
# RequiresAspNetWebAssets in Praxova.Admin.Web.csproj).
RUN test -f /app/publish/wwwroot/_framework/blazor.web.js \
    || { echo "publish has no wwwroot/_framework/blazor.web.js"; exit 1; }

# Stage 2: Runtime
FROM mcr.microsoft.com/dotnet/aspnet:10.0 AS runtime
WORKDIR /app

# Install libldap for System.DirectoryServices.Protocols (AD authentication).
# The .NET 10 images are Ubuntu 24.04 (noble): OpenLDAP 2.6 ships as libldap2
# (libldap.so.2); jammy's libldap-2.5-0 does not exist there.
RUN apt-get update && \
    apt-get install -y --no-install-recommends libldap2 curl && \
    rm -rf /var/lib/apt/lists/*

# Copy published app
COPY --from=build /app/publish .

# Create data and logs directories
RUN mkdir -p /app/data /app/logs /app/data/trusted-certs /app/data/certs

# Trust custom CA certificates (internal CAs, mkcert dev certs, etc.)
# Drop .crt files into docker/certs/ca-trust/ and rebuild
COPY docker/certs/ca-trust/ /usr/local/share/ca-certificates/custom/
RUN update-ca-certificates 2>/dev/null || true

# Environment defaults
ENV ASPNETCORE_URLS=http://+:5000;https://+:5001
ENV ASPNETCORE_ENVIRONMENT=Production
ENV ConnectionStrings__DefaultConnection="Data Source=/app/data/praxova-admin.db"
ENV Database__Provider=Sqlite

EXPOSE 5000
EXPOSE 5001

# Health check against the existing endpoint
HEALTHCHECK --interval=15s --timeout=5s --start-period=30s --retries=3 \
    CMD curl -f http://localhost:5000/api/health/ || exit 1

# Entrypoint installs the Praxova CA into the OS trust store before
# starting .NET — required because OpenSSL caches the trust store at
# process init, and the CA is generated at runtime on first boot.
COPY admin/dotnet/docker-entrypoint.sh /app/docker-entrypoint.sh
RUN chmod +x /app/docker-entrypoint.sh

ENTRYPOINT ["/app/docker-entrypoint.sh"]
