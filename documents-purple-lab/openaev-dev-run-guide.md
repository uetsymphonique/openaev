# OpenAEV — Dev Build & Run Guide (native backend, no Docker)

> Goal: run **backend (Spring Boot) + frontend (Vite)** directly on host/VM (not Docker-packaged),
> using Docker only for the 4 mandatory infrastructure services. Applies to the current setup: backend
> running on VM `192.168.56.7`, accessed from another Windows machine via the VM's IP.
>
> **Guiding principle: minimal configuration.** Only enable/keep what the demo actually uses
> (local auth, native agent/implant). Every executor/injector/third-party integration not in use
> (Caldera, Tanium, CrowdStrike, IMAP, SMTP probe...) should be fully disabled — both in config and,
> if previously enabled, in the DB (section 4).

---

## 1. Requirements

- Java 21 + Maven
- Node.js + Yarn (for `openaev-front`)
- Docker + Docker Compose (infrastructure only, not for `openaev-api`)
- Repo: `/home/ubuntu/purple-lab/openaev/openaev`

## 2. Mandatory Infrastructure (Docker)

These 4 services run via `openaev-dev/docker-compose.yml`:

| Service | Port | RAM |
|---|---|---|
| PostgreSQL | 5432 | ~100 MiB |
| Silo / MinIO | 10000 (API), 10001 (console) | ~160 MiB |
| Elasticsearch | 9200 | ~1 GiB (heap 1G, reduced from upstream default of 2G) |
| RabbitMQ | 5672 | ~60 MiB |

```bash
cd openaev-dev
docker compose up -d
```

This only starts the 4 mandatory services. Auxiliary services have been moved to profiles and **do not
auto-start**:

| Profile | Service | When needed |
|---|---|---|
| `test` | test-pgsql, test-minio, test-elasticsearch, test-kibana | Running `mvn test` integration |
| `debug` | dev-kibana, dev-pgadmin | Debugging ES queries / browsing DB via UI |
| `xtm` | xtm-composer, rsa-key-generator | Filigran XTM integration (not used) |
| `agent` | linux-oaev-agent | Testing agent in a container |
| `opensearch` | dev-opensearch | Replace ES with OpenSearch |
| `es8` | dev-elasticsearch8 | Test ES 8.x compatibility |
| `keycloak` | dev-keycloak | SSO/OIDC local |

Enable profiles when needed:

```bash
docker compose --profile test up -d       # enable test infra
docker compose --profile debug up -d      # enable kibana + pgadmin
```

## 3. Configuring `application-dev.properties`

Copy from the example file then edit:

```bash
cd openaev-api/src/main/resources
cp application-dev.properties.example application-dev.properties
```

The **default values in the example file assume Docker Desktop** — running natively on Linux requires
changing the following (reason + location):

| Property | Dev example value | Change to | Why |
|---|---|---|---|
| `openaev.rabbitmq.hostname` | `host.docker.internal` | `localhost` | `host.docker.internal` does not resolve outside Docker on Linux -> `UnknownHostException` during `QueueChainingService` init. |
| `openaev.admin.token` | `<generate-a-uuid>` | A real UUID, e.g. `a1861a17-b523-4e2c-bedb-d2b7cd3da2fb` | `InitAdminCommandLineRunner` fails with "should be a valid UUID" -> BUILD FAILURE. |
| `openaev.mail.imap.enabled` | `true` | `false` | IMAP host is a placeholder `<see-1password>` -> continuous ERROR in logs (not fatal, but noisy). |
| `openaev.listener.smtp.enabled` (not in example file — add manually) | *(default `true`)* | `false` | Disables the `@Scheduled` SMTP ping job in `SmtpService` that runs every 10s. Different from `spring.mail.*` (used for actually sending mail) — this property can be disabled because its purpose is only connection probing, with no effect on mail sending. |
| `executor.caldera.enable`, `executor.tanium.enable`, `executor.crowdstrike.enable`, `injector.caldera.enable` | `true` | `false` | Third-party endpoints are only placeholders. **Only blocks registration of new instances** — see section 4 if instances were previously created. Does not affect native OpenAEV agent/implant flows (the `/api/tenants/{tenant}/endpoints/jobs` API is always enabled). |
| `ovh.sms.enable` | `true` | `false` | OVH SMS injector — European SMS service, not used. When enabled creates a catalog connector in DB -> `ManagerIntegrationsSyncJob` polls every 15s. |
| `openaev.auth-saml2-enable` | `true` | `false` | SAML2 SSO — only use local auth. When enabled, Spring Security initializes the OpenSAML filter chain (heavy) even without an IdP configured. |

**Specifically for accessing via VM IP from another machine** (not `localhost`) — these 2 properties
**must both point to the IP**, as they serve 2 different redirect mechanisms in `HomeApi.java`:

```properties
# Official platform URL — used for building links in emails, OAuth/SAML redirects, default agent-url...
openaev.base-url=http://192.168.56.7:3001/

# Dev-only: where backend bounces the browser when opening backend URL directly (including the
# bootstrap CSRF /csrf request that frontend calls BEFORE every POST/PUT/DELETE/PATCH request,
# including login). Java default is localhost:3001 — if not set, the browser on the client machine
# will be bounced to "localhost" on itself (nothing running there) -> /csrf request never completes
# -> login is never sent.
openaev.dev.frontend-url=http://192.168.56.7:3001
```

> If you only change `openaev.base-url` but forget `openaev.dev.frontend-url`, login from another
> machine via IP will **silently fail** (no clear error on UI) — this is an actual error encountered
> during demo.

The remaining property is left as empty EE license (Community Edition — WARN "Certificate Pem is null
or empty" is normal).

## 4. Cleaning Up Old Connector Instances in DB (when executor/injector was previously enabled)

> **Current state (2024-11-23):** already cleaned, 0 connector instances in DB. This step only needs
> to be repeated if an executor/injector is accidentally re-enabled then disabled.

**Important:** `executor.caldera.enable=false` (and similarly for Tanium, CrowdStrike, OVH SMS...)
is only read **exactly once** — when `ConfigurationMigration` runs the first migration for that
catalog connector (guarded by `propertiesMigrated`, one-shot). If that connector was **previously
enabled** before you disabled it, the migration has already run and written a row to the
`connector_instances` table — changing config to `false` now **does not delete that row**. On every
backend boot, `Manager.monitorIntegrations()` reads directly from DB (without filtering by config
enable) and keeps retrying connection to that instance forever -> ERROR logs repeat every 15-30s,
even though config is off.

**Distinguishing catalog vs instance:**
- **52 catalog entries** (metadata): auto-created on boot, listing "what the platform supports" —
  harmless, no runtime cost, no need to delete.
- **Connector instances**: rows in `connector_instances` = an actually running/polling integration.
  These are what need to be deleted.

**External collectors/injectors** (Sentinel, Splunk, Nmap, Nuclei, Shodan, Slack, Teams...): these
are separate Python containers connecting via XTM Composer + RabbitMQ. The XTM Composer container has
been moved to the `xtm` profile (does not auto-start). Without XTM Composer, new instances cannot be
created for external connectors -> safe.

To truly minimize, you must delete the row via API (do not modify DB directly):

```bash
# 1. Login to get session cookie
COOKIEJAR=$(mktemp)
curl -sS -c "$COOKIEJAR" -o /dev/null -X POST http://localhost:8080/api/login \
  -H 'Content-Type: application/json' --data '{"login":"admin@openaev.io","password":"admin"}'

# 2. Bootstrap CSRF: call DELETE once (will fail 403 but backend sets XSRF-TOKEN cookie on that response)
ID="<connector-instance-id>"
curl -sS -b "$COOKIEJAR" -c "$COOKIEJAR" -o /dev/null -X DELETE "http://localhost:8080/api/connector-instances/$ID"
CSRF=$(grep -i 'XSRF-TOKEN' "$COOKIEJAR" | awk '{print $NF}')

# 3. If instance is "started", must stop first (direct DELETE will get 400 "stop it before deleting it")
curl -sS -b "$COOKIEJAR" -X PUT "http://localhost:8080/api/connector-instances/$ID/requested-status" \
  -H "X-XSRF-TOKEN: $CSRF" -H 'Content-Type: application/json' \
  --data '{"connector_instance_requested_status":"stopping"}'
# ... poll GET /api/connector-instances/$ID until connector_instance_current_status == "stopped" ...

# 4. Delete permanently
curl -sS -b "$COOKIEJAR" -X DELETE "http://localhost:8080/api/connector-instances/$ID" -H "X-XSRF-TOKEN: $CSRF"
rm -f "$COOKIEJAR"
```

Find the `<connector-instance-id>` to delete by joining 2 tables in Postgres (container
`openaev-dev-pgsql`):

```bash
docker exec -i openaev-dev-pgsql psql -U openaev -d openaev -c "
SELECT ci.connector_instance_id, cc.catalog_connector_title, ci.connector_instance_current_status
FROM connector_instances ci
JOIN catalog_connectors cc ON cc.catalog_connector_id = ci.connector_instance_catalog_id;"
```

After deletion **no backend restart needed** — the sync job automatically skips the missing instance
on the next cycle (only logs one WARN "instance not found in DB, stopping" then stops).

## 5. Running the Backend

```bash
cd /home/ubuntu/purple-lab/openaev/openaev
mvn -pl openaev-api spring-boot:run -Dspring-boot.run.profiles=dev
```

Wait for the `Started App in ... seconds` log (note: `logging.level.root=fatal` in dev config hides
most default Spring Boot startup logs, only `io.openaev.*` logs at `warn` level remain).
API/UI backend on `:8080`.

> Spring Boot devtools only watches `target/classes` (not `src/main/resources` directly). After
> editing `application-dev.properties`, you must **fully stop and restart** the command above —
> devtools auto-restart does not guarantee reloading new properties. `mvn spring-boot:run` forks a
> separate child JVM (see `pgrep -af spring-boot`/`pgrep -af openaev-api`), so `Ctrl+C` on the
> `mvn` process sometimes is not enough to stop that child JVM — if port 8080 is still in use after
> stopping, you need to kill the child JVM too.

Background run + log to file (convenient for demo, does not occupy terminal):

```bash
mkdir -p logs
nohup mvn -pl openaev-api spring-boot:run -Dspring-boot.run.profiles=dev > logs/mvn-backend.log 2>&1 &
echo $! > logs/mvn-backend.pid
disown
tail -f logs/mvn-backend.log   # monitor
```

## 6. Running the Frontend (Vite dev server)

`openaev-front/vite.config.ts` already has `server.host = true` to listen on `0.0.0.0` (not just
`localhost`), allowing access from other machines via IP:

```bash
cd openaev-front
yarn
yarn dev
```

Frontend runs on port `3001`, proxying `/api`, `/csrf`, `/login`, `/logout`, `/oauth2`, `/saml2`,
`/actuator`, `/xtm` to backend `http://localhost:8080`.

## 7. Access & Login

From another machine via the VM's IP:

```
http://192.168.56.7:3001
```

Login: `admin@openaev.io` / `admin`.

## 8. Quick Checks When Login Fails

```bash
# /csrf must redirect to the correct host that the client browser called, not localhost
curl -sI http://localhost:8080/csrf | grep -i location
# expected: Location: http://192.168.56.7:3001  (not http://localhost:3001)
```

If you still see `localhost:3001` -> `openaev.dev.frontend-url` is not set or backend has not been
restarted after editing the properties file (see section 5).

Confirm backend/login works correctly on its own (bypassing the browser):

```bash
curl -sS -i -X POST http://192.168.56.7:3001/api/login \
  -H 'Content-Type: application/json' \
  --data '{"login":"admin@openaev.io","password":"admin"}'
# expected: HTTP 200 + user body + Set-Cookie: openaev_session=...
```

If this returns 200 but login in the browser still fails, the cause is almost certainly the
bootstrap CSRF step (`fetch('/csrf')` in `src/network.ts`) being redirected to the wrong host — go
back to section 3.

## 9. Periodic Log Review (noise vs real errors)

When logs have unexpected ERROR/WARN, group them first before diagnosing — avoid mistaking old noise
for new errors:

```bash
grep -E "ERROR|WARN" logs/mvn-backend.log \
  | sed -E 's/^[0-9T:.Z-]+ +(ERROR|WARN) [0-9]+ --- \[[^]]*\] \[[^]]*\] +//' \
  | sort | uniq -c | sort -rn | head -30
```

**Known harmless noise, no action needed**: compile-time WARNINGs (Lombok/Spring deprecation — only
during `mvn` build, does not affect runtime), `EnterpriseEditionService ... Certificate Pem is
null or empty` (Community Edition, normal). Noise from third-party executor/injector instances left
in DB should be handled per section 4, not by re-enabling the config to "silence it temporarily" —
the goal is to eliminate the source, not lower the log level.

## 10. Further Reading

- Overall architecture, Rust implant, Agent <-> Implant flow: see `openaev-introduction.md` in the
  same directory.
