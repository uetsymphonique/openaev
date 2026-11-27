# Environment Setup

> Lab network topology, OpenAEV services, Sliver C2 server, and connector environment.
> Verified working 2026-11-24.

---

## 1. Lab Topology

```
VirtualBox Host-Only Network: 192.168.56.0/24

+---------------------------------+         +---------------------------------+
|  Windows Host (Vivobook)        |         |  Ubuntu VM                      |
|  192.168.56.1                   |         |  192.168.56.7                   |
|                                 |         |                                 |
|  +-------------------+          |  mTLS   |  +-------------------+          |
|  | Sliver Server     |<---------+---------+--| Sliver Connector  |          |
|  | :31337 (gRPC)     |          |  :31337 |  | (Go binary)       |          |
|  +-------------------+          |         |  +---------+---------+          |
|                                 |         |            |                    |
|  +-------------------+          |         |  +---------v---------+          |
|  | Sliver Implant    |          |         |  | OpenAEV Platform  |          |
|  | (HTTP callback)   |          |         |  | Backend :8080     |          |
|  +-------------------+          |         |  | Frontend :3001    |          |
|                                 |         |  | PostgreSQL :5432  |          |
|                                 |         |  | Elasticsearch     |          |
|                                 |         |  | RabbitMQ :5672    |          |
|                                 |         |  | MinIO :9000       |          |
|                                 |         |  +-------------------+          |
+---------------------------------+         +---------------------------------+
```

### Windows Host (192.168.56.1)

| Component | Details |
|---|---|
| Hostname | Vivobook |
| OS | Windows 10/11 |
| Sliver server | Daemon mode, gRPC :31337 |
| Sliver version | 0.0.0 (dev build, commit `6cf3ad78`) |
| Implant | HTTP listener, session type (interactive/sync) |
| Session ID | `dff0f858-7824-4a83-ac44-f208eee880a1` |

### Ubuntu VM (192.168.56.7)

| Component | Details |
|---|---|
| OS | Ubuntu (Linux 7.0.0-43-generic) |
| OpenAEV backend | http://192.168.56.7:8080 |
| OpenAEV frontend | http://192.168.56.7:3001 |
| Infrastructure | PostgreSQL, Elasticsearch, RabbitMQ, MinIO (Docker containers) |
| Sliver connector | `testlab-ael/sliver-connector/sliver-connector` |
| Sliver client config | `~/.sliver-client/configs/openaev_192.168.56.1.cfg` |

### Ports Summary

| Port | Host | Service |
|---|---|---|
| 31337 | 192.168.56.1 | Sliver gRPC (mTLS) |
| 8080 | 192.168.56.7 | OpenAEV backend |
| 3001 | 192.168.56.7 | OpenAEV frontend |
| 5672 | 192.168.56.7 | RabbitMQ (AMQP) |
| 5432 | 192.168.56.7 | PostgreSQL |
| 9000 | 192.168.56.7 | MinIO |
| 9200 | 192.168.56.7 | Elasticsearch |

---

## 2. OpenAEV Services

```bash
# Backend (native, outside Docker)
cd openaev && mvn spring-boot:run -pl openaev-api -Pdev

# Frontend
cd openaev-front && yarn start

# Connector
cd testlab-ael/sliver-connector && ./sliver-connector -config config.yaml
```

Infrastructure containers run via `openaev-dev/docker-compose.yml`: PostgreSQL, Elasticsearch,
RabbitMQ, MinIO.

### OpenAEV Asset Matching

Connector matches Sliver sessions to OpenAEV assets by:

| Priority | Method | Example |
|---|---|---|
| 1 (preferred) | Hostname (case-insensitive) | Session `Vivobook` -> Asset "Vivobook" |
| 2 (fallback) | IP address | Session IP -> Asset IP |

Asset registered in OpenAEV:
- **Vivobook**: ID `534facf7-0f36-41cb-8ef8-746dbf9e7485`

---

## 3. Sliver Server

### 3.1 System Requirements

| Component | Requirement |
|---|---|
| **Go** | >= 1.26.6 (see `go.mod`) |
| **Git** | To clone the repo |
| **Make** | Linux: GNU Make. Windows: `mingw32-make` or build directly with `go` |
| **OS** | Linux amd64/arm64, Windows amd64 |
| **RAM** | >= 4GB (build requires significant RAM for protobuf + vendored deps) |
| **Disk** | ~2GB for source + build artifacts |

### 3.2 Build from Source

**Linux:**
```bash
# Build both server + client (default target)
make

# Build separately:
make linux-amd64    # Server for linux-amd64
make client         # Client for current OS
```

**Windows (recommended method -- use Go directly):**
```powershell
# Download assets first
go run ./util/cmd/assets

# Build server
$env:CGO_ENABLED="0"
go build -trimpath -ldflags "-s -w" -o sliver-server.exe ./server
```

**GOTOOLCHAIN workaround**: Sliver requires Go >= 1.26.6. If the system has Go 1.27+, vendored
dependencies may be incompatible. Force the correct toolchain:
```bash
GOTOOLCHAIN=go1.26.6 make client
# Or directly:
GOTOOLCHAIN=go1.26.6 CGO_ENABLED=0 go build -mod=vendor -trimpath -tags "go_sqlite,client" -ldflags "-s -w" -o sliver-client ./client
```

**Cross-compilation** (Windows binary on Linux):
```bash
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o sliver-server.exe ./server
```

**Main build targets:**

| Target | Description |
|---|---|
| `make` (default) | Build server + client for current OS |
| `make linux-amd64` | Server for Linux amd64 |
| `make windows-amd64` | Server for Windows amd64 (.exe) |
| `make macos-amd64` | Server for macOS amd64 |
| `make macos-arm64` | Server for macOS arm64 (Apple Silicon) |
| `make client` | Client for current OS |

### 3.3 Run Modes

| | Console mode | Daemon mode |
|---|---|---|
| Command | `./sliver-server` (default) | `./sliver-server daemon` |
| Interactive console | Yes | No |
| gRPC TCP listener | No (uses in-memory `bufnet`) | Yes (opens automatically) |
| Enable multiplayer later | `multiplayer --lhost 0.0.0.0` in console | Not needed |
| Create operator config | `new-operator` in console | `./sliver-server operator` CLI |

**Daemon mode** is recommended for OpenAEV integration:
```powershell
# Windows (current lab setup)
.\sliver-server.exe daemon --lhost 0.0.0.0 --lport 31337
```

Daemon flags:

| Flag | Default | Description |
|---|---|---|
| `--lhost` | `0.0.0.0` | Bind address for gRPC listener |
| `--lport` | `31337` | Port for gRPC listener |
| `--force` | `false` | Overwrite config file if it already exists |

On first startup, the server creates CAs, WireGuard keys, crypto keys, C2 profiles, and restores
persistent listeners. Data stored at `~/.sliver/` (Linux) or `C:\Users\<user>\.sliver\` (Windows).

### 3.4 Operator Config

An operator config (`.cfg` file) contains mTLS certificates for client authentication.

```bash
# From CLI (daemon mode)
./sliver-server operator --name <name> --lhost <server-ip> --lport 31337 --permissions all --save <output-dir>

# From console (interactive mode)
new-operator --name <name> --lhost <server-ip> --lport 31337 --permissions all
```

| Flag | Required | Description |
|---|---|---|
| `--name` | Yes | Operator name (CN in certificate) |
| `--lhost` | Yes | IP/hostname the client connects to |
| `--lport` | No | Server gRPC port (default 31337) |
| `--permissions` | Yes | `all`, `builder`, `crackstation` (combinable) |
| `--save` | No | Output directory (CLI only) |

The `.cfg` file is JSON with `operator`, `lhost`, `lport`, `token`, `ca_certificate`,
`private_key`, `certificate`. Transfer via secure channel -- it contains a private key.

### 3.5 Client Connection

```bash
# Import config
./sliver-client import /path/to/operator_config.cfg

# Connect (auto-detects config)
./sliver-client
```

Config stored at `~/.sliver-client/configs/` (Linux) or `C:\Users\<user>\.sliver-client\configs\`
(Windows).

### 3.6 Run as System Service (Linux)

```ini
# /etc/systemd/system/sliver.service
[Unit]
Description=Sliver C2 Server
After=network.target

[Service]
Type=simple
User=sliver
Group=sliver
ExecStart=/opt/sliver/sliver-server daemon --lhost 0.0.0.0 --lport 31337
WorkingDirectory=/opt/sliver
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
```

---

## 4. Implant & Listeners

### 4.1 C2 Listeners

```
# In Sliver console:
mtls --lhost 0.0.0.0 --lport 8888      # mTLS
http --lhost 0.0.0.0 --lport 80        # HTTP
https --lhost 0.0.0.0 --lport 443      # HTTPS
dns --domains example.com              # DNS
```

### 4.2 Generate Implant

```
# Session (continuous connection)
generate --mtls 192.168.56.7:8888 --os windows --arch amd64 --save /tmp/implants/

# Beacon (calls back on interval)
generate beacon --mtls 192.168.56.7:8888 --os windows --arch amd64 --save /tmp/implants/

# Shellcode format
generate --mtls 192.168.56.7:8888 --os windows --arch amd64 --format shellcode --save /tmp/implants/

# Multi-channel implant
generate beacon --mtls 192.168.56.7:8888 --http 192.168.56.7:80 --os windows --arch amd64 --save /tmp/implants/
```

### 4.3 Firewall Rules

Ports to open on the server:

| Port | Protocol | Purpose |
|---|---|---|
| 31337 | TCP | gRPC multiplayer (operator <-> server) |
| 8888 | TCP | mTLS C2 listener (implant <-> server) |
| 80 | TCP | HTTP C2 listener (optional) |
| 443 | TCP | HTTPS C2 listener (optional) |
| 53 | UDP/TCP | DNS C2 listener (optional) |

**Windows Firewall (PowerShell):**
```powershell
New-NetFirewallRule -DisplayName "Sliver gRPC" -Direction Inbound -Protocol TCP -LocalPort 31337 -Action Allow
New-NetFirewallRule -DisplayName "Sliver mTLS C2" -Direction Inbound -Protocol TCP -LocalPort 8888 -Action Allow
```

**Linux (iptables):**
```bash
sudo iptables -A INPUT -p tcp --dport 31337 -s 192.168.56.0/24 -j ACCEPT
sudo iptables -A INPUT -p tcp --dport 8888 -j ACCEPT
```

---

## 5. Connector Environment

### 5.1 Go Toolchain Divergence

Sliver server and connector have different Go version requirements:

| Component | Go version | Reason |
|---|---|---|
| Sliver server | <= 1.26.x (`GOTOOLCHAIN=go1.26.6`) | Vendored deps break on Go 1.27+ |
| Sliver connector | >= 1.27.3 | Sliver module's `go.mod` requires >= 1.27.3 as of 2026-11 |

### 5.2 Connector Build

```bash
cd testlab-ael/sliver-connector
GONOSUMCHECK='*' CGO_ENABLED=0 go build -o sliver-connector ./cmd/connector
```

| Env var | Value | Reason |
|---|---|---|
| `GONOSUMCHECK` | `*` | Bypass sum.golang.org errors for local replace |
| `CGO_ENABLED` | `0` | Static binary |

### 5.3 Config Files

**Connector config** (`testlab-ael/sliver-connector/config.yaml`):
- OpenAEV URL: `http://192.168.56.7:8080`
- Admin token: see `openaev.admin.token` in `application-dev.properties`
- Sliver config path: `~/.sliver-client/configs/openaev_192.168.56.1.cfg`
- Connector ID: `openaev-sliver-connector`, type: `openaev_sliver`

**Operator config** (`~/.sliver-client/configs/openaev_192.168.56.1.cfg`):
- Server: 192.168.56.1:31337
- mTLS authentication (CA cert + client cert + private key)

---

## 6. Troubleshooting

### Server won't start

```bash
# Check logs
cat ~/.sliver/logs/sliver.log                  # Linux
type C:\Users\<user>\.sliver\logs\sliver.log   # Windows

# Check if port is already in use
ss -tlnp | grep 31337                          # Linux
netstat -ano | findstr 31337                   # Windows
```

### Client can't connect

1. Check network: `telnet <server-ip> 31337` or `Test-NetConnection <server-ip> -Port 31337`
2. Check firewall: open port 31337 on the server
3. Check config: verify `lhost`/`lport` in `.cfg` match the server daemon
4. Certificate error: delete old config, create new operator config and import again

### Full reset

```bash
# Delete all data (CAs, database, configs) -- all old operator configs become invalid
rm -rf ~/.sliver/
# Next run recreates everything from scratch
```

---

## References

- Sliver source: `testlab-ael/sliver/`
- Server CLI entrypoint: `server/cli/cli.go`
- Daemon logic: `server/cli/daemon.go`
- Operator config generation: `server/cli/operator.go`
- mTLS transport: `server/transport/mtls.go`
- gRPC max message size: 2GB (`ServerMaxMessageSize` in `transport/mtls.go`)
