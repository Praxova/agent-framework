# Build stage
FROM mcr.microsoft.com/dotnet/sdk:10.0-windowsservercore-ltsc2022 AS build
WORKDIR /src

# Copy project file and restore dependencies
COPY ["src/Praxova.ToolServer/Praxova.ToolServer.csproj", "Praxova.ToolServer/"]
RUN dotnet restore "Praxova.ToolServer/Praxova.ToolServer.csproj"

# Copy source code and build
COPY src/ .
WORKDIR /src/PraxovaToolServer
RUN dotnet publish -c Release -o /app/publish

# Runtime stage
FROM mcr.microsoft.com/dotnet/aspnet:10.0-windowsservercore-ltsc2022
WORKDIR /app

# Optional: Trust custom CA certificates
# Customers with internal PKI place their CA root cert in certs/ca-trust/
COPY src/Praxova.ToolServer/certs/ca-trust/ C:/certs/ca-trust/
RUN powershell -Command "Get-ChildItem C:/certs/ca-trust/*.crt -ErrorAction SilentlyContinue | ForEach-Object { certutil -addstore -f 'Root' $_.FullName }"

# Copy published application
COPY --from=build /app/publish .

# Expose both ports
EXPOSE 8080
EXPOSE 8443

# Set environment variables — both HTTP and HTTPS
ENV ASPNETCORE_URLS=http://+:8080;https://+:8443

# Entry point
ENTRYPOINT ["dotnet", "Praxova.ToolServer.dll"]
