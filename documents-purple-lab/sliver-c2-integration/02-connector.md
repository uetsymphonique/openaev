# Sliver Connector

> Go binary at `testlab-ael/sliver-connector/` integrating Sliver C2 with OpenAEV via the
> External Injector pattern.
> MVP (Phase 1-3) E2E verified 2026-11-24. Phase 4 (agent sync) complete 2026-11-25.
> All 5 contracts verified in chaining scenario.

---

## 1. Overview

The connector is a standalone Go process that bridges OpenAEV (BAS platform) and Sliver (C2
framework). It registers as an external injector, receives inject commands via RabbitMQ, dispatches
them to Sliver implants over gRPC/mTLS, and reports results back via REST callbacks.

```
OpenAEV (Java/Spring)         sliver-connector (Go)         Sliver Server
--------------------         ----------------------         -------------
POST /api/injectors  ------> Register + get RabbitMQ info
RabbitMQ queue       ------> Subscribe, receive injects
                              Parse contract + content
                              Match asset -> session  -----> gRPC: Execute/PSH/ASM/SLD/SHC
                                                      <----- Response (stdout, exit_code)
PUT callback         <------ Report result
Chaining engine              (next step unlocked)
```

Reference implementations: `openaev-injectors/` (Python, using `pyoaev` SDK) -- nmap, nuclei, netexec, etc.

---

## 2. OpenAEV Injector Pattern

### 2.1 Injector Registration

```
POST /api/injectors
Content-Type: multipart/form-data
Authorization: Bearer <admin-token-UUID>
```

Request is **multipart/form-data**, NOT plain JSON. One multipart part named `input` with
`Content-Type: application/json`:

```json
{
  "injector_id": "openaev-sliver-connector",
  "injector_name": "Sliver C2",
  "injector_type": "openaev_sliver",
  "injector_contracts": [
    {
      "contract_id": "openaev_sliver_execute_cmd",
      "contract_labels": {"en": "Sliver - CMD/Bash"},
      "contract_content": "<JSON string -- see section 5>",
      "is_atomic_testing": true,
      "contract_platforms": ["Linux", "Windows", "MacOS"],
      "contract_attack_patterns_external_ids": ["T1059.003", "T1059.004"]
    }
  ],
  "injector_author": "PurpleLab"
}
```

Response:

```json
{
  "connection": {
    "host": "localhost", "vhost": "/", "use_ssl": false,
    "port": 5672, "user": "guest", "pass": "guest"
  },
  "listen": "openaev_injector_openaev-sliver-connector"
}
```

- `connection` -- RabbitMQ connection info
- `listen` -- queue name to subscribe
- Upsert behavior: each call creates or updates -- integrations appear automatically after registration

### 2.2 Contract Content JSON Schema

Field `contract_content` is a **JSON string** describing the inject input form. Frontend parses
it to render the form.

```json
{
  "contract_id": "openaev_sliver_execute_cmd",
  "fields": [
    {"key": "command", "label": "Command", "type": "text", "mandatory": true, "cardinality": "1"},
    {"key": "arguments", "label": "Arguments", "type": "textarea", "mandatory": false, "cardinality": "1"},
    {"key": "assets", "label": "Target Assets", "type": "asset", "mandatory": true, "cardinality": "n"}
  ],
  "platforms": ["Linux", "Windows", "MacOS"],
  "needs_executor": false,
  "is_atomic_testing": true,
  "contract_attack_patterns_external_ids": ["T1059.003", "T1059.004"]
}
```

| Field | Required | Description |
|---|---|---|
| `contract_id` | **Yes** | Must match registration. Frontend uses it to set `inject_injector_contract`. Missing it causes 404 |
| `fields` | Yes | Array of field definitions |
| `platforms` | Yes | Supported OS: `Linux`, `Windows`, `MacOS`, `Service` |
| `is_atomic_testing` | Yes | `true` to appear in Atomic Testing |
| `needs_executor` | No | `false` for external injectors |

Field types: `text`, `textarea`, `asset`, `select`, `checkbox`, `number`, `team`, `attachment`, `expectation`.

### 2.3 RabbitMQ Consumer

Connection string from registration response:

```
amqp://{user}:{pass}@{host}:{port}/{vhost}
```

Queue name: `openaev_injector_{injector_id}` (e.g. `openaev_injector_openaev-sliver-connector`)

Each message is a JSON `ExecutableInjectDTO`:

```json
{
  "injection": {
    "inject_id": "c0ba5f45-...",
    "inject_content": {"command": "whoami", "arguments": "", "expectations": []},
    "inject_injector_contract": { ... }
  },
  "assets": [
    {
      "asset_id": "534facf7-...",
      "asset_hostname": "Vivobook",
      "asset_ips": ["192.168.56.1"]
    }
  ],
  "assetGroups": [],
  "attachments": null
}
```

### 2.4 Result Reporting (Reception + Callback)

External injectors report results in **2 steps**: reception then callback.

**Step 1: Reception** -- transition inject to PENDING:

```
POST /api/injects/execution/reception/{injectId}
Authorization: Bearer <admin-token-UUID>
```

```json
{"tracking_total_count": 1}
```

**Step 2: Callback** -- send result and finish inject:

```
POST /api/injects/execution/callback/{injectId}
Authorization: Bearer <admin-token-UUID>
```

```json
{
  "execution_message": "Sliver execute on Vivobook (exit_code=0)\nvivobook\\user",
  "execution_status": "SUCCESS",
  "execution_action": "complete",
  "execution_duration": 1500,
  "execution_context_identifiers": ["534facf7-..."]
}
```

| Field | Required | Description |
|---|---|---|
| `execution_message` | **Yes** | Result info (stdout, errors) |
| `execution_status` | **Yes** | `SUCCESS` or `ERROR` |
| `execution_action` | Yes | `complete` to finish. `command_execution` for intermediate traces |
| `execution_duration` | No | Execution time (ms) |
| `execution_context_identifiers` | No | Array of asset IDs for per-target scoping |

Call order: reception first (EXECUTING -> PENDING), then callback with `complete` (PENDING -> EXECUTED).
Sending `complete` without reception -> HTTP 409.

Variant with agentId: `POST /api/injects/execution/{agentId}/callback/{injectId}`

### 2.5 Logo Upload (optional)

Add a second multipart part named `file` with `Content-Type: image/png` to the registration
request. Backend stores it in MinIO at `{tenantId}/injectors/images/{injector_type}.png`.
If not uploaded: UI shows placeholder, backend log has non-fatal ERROR `NoSuchKey`.

---

## 3. Build & Run

### 3.1 Config

File `config.yaml`:

```yaml
openaev:
  url: "http://192.168.56.7:8080"
  token: "<admin-token-UUID>"           # From application-dev.properties: openaev.admin.token

sliver:
  config_path: "~/.sliver-client/configs/openaev_192.168.56.1.cfg"

connector:
  id: "openaev-sliver-connector"
  name: "Sliver C2"
  type: "openaev_sliver"
  sync_interval: 60                     # Agent sync poll interval (seconds), 0 = disabled
```

### 3.2 Build

Requirements: **Go 1.27.3+**, Sliver source at `testlab-ael/sliver/` (Go module replace target).

```bash
cd testlab-ael/sliver-connector
GONOSUMCHECK='*' CGO_ENABLED=0 \
  go build -trimpath -ldflags "-s -w" -o sliver-connector ./cmd/connector/
```

| Env var | Reason |
|---|---|
| `GONOSUMCHECK='*'` | Bypass sum.golang.org errors for local replace |
| `CGO_ENABLED=0` | Static binary, no glibc dependency |

Output: `sliver-connector` (~22MB, includes embedded wasm-donut module for PE-to-shellcode).

### 3.3 Run

```bash
./sliver-connector -config config.yaml
```

Background: `nohup ./sliver-connector -config config.yaml > connector.log 2>&1 &`

Stop: `pkill -f sliver-connector` or Ctrl+C.

Startup log:

```
[sliver-connector] Config loaded (OpenAEV: http://192.168.56.7:8080, ...)
[sliver-connector] Connected to Sliver server: 0.0.0 (commit: 6cf3ad78)
[sliver-connector] Registered with OpenAEV -- queue: openaev_injector_openaev-sliver-connector
[sliver-connector] Listening for injects on RabbitMQ queue...
```

---

## 4. Source Structure

```
testlab-ael/sliver-connector/
├── go.mod                           # Go module, Sliver replace directive
├── config.yaml                      # Runtime config (includes sync_interval)
├── cmd/connector/main.go            # Entry point, lifecycle, signal handling
├── internal/
│   ├── config/config.go             # YAML config loading
│   ├── openaev/
│   │   ├── client.go                # REST client (register, upsert endpoint, callback)
│   │   ├── models.go                # DTO structs (EndpointUpsertInput, etc.)
│   │   └── rabbitmq.go              # AMQP consumer, JSON deserialize + handler callback
│   ├── sliver/
│   │   └── client.go                # Sliver mTLS wrapper (GetSessions, GetBeacons, Ifconfig, Events)
│   ├── dispatch/
│   │   └── handler.go               # Inject -> Sliver command translation, session match
│   └── sync/
│       └── agent_sync.go            # Agent sync: events stream + poll loop, Ifconfig enrichment
└── sliver-connector                 # Binary (~22MB, static, includes wasm-donut)
```

### Session matching

Connector matches Sliver sessions to OpenAEV assets by:
1. **Hostname** (case-insensitive) -- preferred
2. **IP address** -- fallback

Code: `internal/dispatch/handler.go`

---

## 5. Contracts

5 contracts registered, each with its own `inject_content` schema:

| Contract ID | Label | Sliver RPC | ATT&CK |
|---|---|---|---|
| `openaev_sliver_execute_cmd` | CMD/Bash | `Execute` | T1059.003, T1059.004 |
| `openaev_sliver_execute_psh` | PowerShell | `Execute` (powershell) | T1059.001 |
| `openaev_sliver_execute_assembly` | Execute Assembly | `ExecuteAssembly` | T1620 |
| `openaev_sliver_sideload` | Sideload Library | `Sideload` | T1055 |
| `openaev_sliver_shellcode` | Execute Shellcode | `ExecuteShellcode` | T1055 |

### inject_content per contract

Each contract expects specific fields in `inject_content`. Using wrong fields causes silent failure
(connector logs "Empty script" / "Empty file_path" and doesn't call back, stalling the chain).

| Contract | inject_content |
|---|---|
| `execute_cmd` | `{"command": "whoami", "arguments": "/all"}` |
| `execute_psh` | `{"script": "Get-Process"}` |
| `execute_assembly` | `{"file_path": "/path/to.exe", "arguments": "", "process": ""}` |
| `sideload` | `{"file_path": "/path/to.dll", "entry_point": "VoidFunc", "arguments": "", "process": ""}` |
| `shellcode` | `{"file_path": "/path/to.bin", "pid": 0, "rwx_pages": false}` |

### File-based contracts (ASM, SLD, SHC)

`file_path` points to a file on the **connector host**. The connector reads the file bytes via
`os.ReadFile()` and sends them over gRPC to the Sliver implant. Nothing is written to disk on
the target.

### Donut PE-to-shellcode (auto convert)

The `shellcode` contract auto-detects PE files (checks MZ magic bytes) and converts them to
shellcode via Donut (wasm-donut, embedded in the binary) before sending:

- `file_path` can point to a **PE file** (.exe, .dll) or **raw shellcode** (.bin)
- If PE: connector runs Donut conversion, then sends shellcode
- If raw shellcode: sent directly

Example: `WNetHelper-default.exe` (20992 bytes PE) -> Donut -> 40564 bytes shellcode -> inject successful.

---

## 6. Chaining Mode

Chaining mode uses the OpenAEV chaining engine to execute steps sequentially based on DEPEND_ON
conditions. Each step waits for its predecessor to reach END status before the engine creates a
READY runtime step.

### 6.1 Building a chaining scenario

1. Create a scenario with `"scenario_is_chaining": true` via `POST /api/scenarios`.

2. Find its workflow TEMPLATE (created automatically):
   ```sql
   SELECT workflow_id FROM workflows
   WHERE workflow_scenario_id = '<scenario_id>' AND workflow_status = 'TEMPLATE';
   ```

3. Create step templates on the workflow:
   ```
   POST /api/tenants/{tenantId}/steps
   {
     "step_workflow_id": "<workflow_id>",
     "step_action": "INJECT_EXECUTION",
     "step_data_step": {
       "type": "inject",
       "inject_title": "Step 1: whoami",
       "inject_injector_contract": "openaev_sliver_execute_cmd",
       "inject_content": {"command": "whoami", "arguments": "", "expectations": []},
       "inject_assets": ["<asset_id>"],
       "inject_depends_duration": 0,
       "inject_all_teams": false,
       "inject_enabled": true
     }
   }
   ```

4. Create DEPEND_ON conditions to order steps. Each dependency is an AND root wrapping a
   DEPEND_ON child. The AND root is linked to the gated step, and the DEPEND_ON child's
   `condition_value` is the predecessor's step template ID:
   ```
   POST /api/tenants/{tenantId}/conditions
   {
     "event_name": "Step2 waits for Step1",
     "event_workflow_id": "<workflow_id>",
     "event_step_ids": ["<step2_id>"],
     "event_conditions": [
       {"condition_temporary_id": "root", "condition_type": "AND"},
       {"condition_temporary_id": "dep",
        "condition_temporary_id_condition_parent": "root",
        "condition_type": "DEPEND_ON",
        "condition_value": "<step1_id>"}
     ]
   }
   ```

### 6.2 Launching a chaining scenario

```
POST /api/scenarios/{scenarioId}/exercise/running
Authorization: Bearer <admin-token-UUID>
```

This calls `createRunningExerciseFromScenario` which:
1. Creates an exercise via `scenarioToExerciseService.toExercise()`
2. Copies the scenario workflow TEMPLATE to a simulation TEMPLATE via `copyWorkflowTemplateToSimulation()`
3. Copies all step templates and conditions via `stepService.copyStepTemplate()`
4. Creates a RUN workflow from the simulation TEMPLATE and starts the chaining engine

**Do NOT** create a chaining exercise with `POST /api/exercises` and `exercise_scenario` -- this
creates an exercise with an empty TEMPLATE workflow (0 steps, 0 conditions). The step copy only
happens inside `createRunningExerciseFromScenario`. See `api-pitfalls.md` #21.

### 6.3 Chaining engine lifecycle

- Step lifecycle: TEMPLATE -> READY -> RUN -> END
- Workflow lifecycle: TEMPLATE -> RUN -> END
- The engine evaluates `checkCondition` on each scheduler tick (~10s via `QueueChainingJob`)
- Steps with no DEPEND_ON (or whose predecessor is END) become READY
- READY steps get dispatched to the connector via RabbitMQ
- After the connector calls back with `complete`, the inject goes to SUCCESS/ERROR, the
  runtime step transitions to END, and the engine re-evaluates to unlock the next step
- When all steps are END, the workflow transitions to END

**NPE warning**: External injector contracts with no `expectations` field in content JSON will
cause an NPE in `InjectsExecutionJob` during chaining condition evaluation. See `api-pitfalls.md`
#12 for the fix.

---

## 7. Atomic Testing

Contracts with `is_atomic_testing: true` allow standalone testing without creating a
scenario/exercise.

### Via UI

Sidebar > Atomic testings > Create > Select contract > Fill form > Launch

### Via API

```bash
TOKEN="<admin-token>"

# Create
INJECT_ID=$(curl -s -X POST http://localhost:8080/api/atomic-testings \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $TOKEN" \
  -d '{
    "inject_title": "Test whoami",
    "inject_injector_contract": "openaev_sliver_execute_cmd",
    "inject_content": {"command": "whoami", "arguments": "", "expectations": []},
    "inject_assets": ["<asset-id>"]
  }' | python3 -c "import sys,json; print(json.load(sys.stdin)['inject_id'])")

# Launch
curl -X POST "http://localhost:8080/api/atomic-testings/$INJECT_ID/launch" \
  -H "Authorization: Bearer $TOKEN"
```

### Timing

Scheduler `InjectsExecutionJob` (Quartz) runs every ~1 minute. After launch (status QUEUING),
wait 0-60 seconds before the inject is dispatched via RabbitMQ.

### E2E flow

```
1. Create atomic testing (POST /api/atomic-testings) -> inject ID
2. Launch (POST /api/atomic-testings/{id}/launch) -> status QUEUING
3. Scheduler dispatch via RabbitMQ (~60 seconds max)
4. Connector receives message from queue
5. Connector calls reception (POST /api/injects/execution/reception/{id}) -> PENDING
6. Match Sliver session dff0f858 (hostname "Vivobook")
7. Execute "cmd.exe /c whoami" -> exit_code=0
8. Callback result (POST /api/injects/execution/callback/{id}) -> EXECUTED
```

Inject status transitions: QUEUING -> EXECUTING -> PENDING -> EXECUTED

---

## 8. Agent Sync (Phase 4)

Automatic synchronization of Sliver implants (sessions + beacons) into OpenAEV as endpoint assets.
When an implant checks in to Sliver, its endpoint appears in OpenAEV within seconds.

### 8.1 API

Uses `POST /api/endpoints/agentless/upsert` -- the agentless endpoint creation API. This avoids
the agent-specific `POST /api/endpoints/register` which hardcodes the executor to "OpenAEV Agent"
and requires agent-specific fields (`endpoint_agent_version`, etc.).

The upsert API matches existing endpoints by: `asset_external_reference` -> `hostname + IP` ->
`hostname + MAC`. If a match is found, the endpoint is updated; otherwise a new one is created.

### 8.2 Identification Strategy

Each implant is identified by its **instance ID** (`session.GetID()` / `beacon.GetID()`), not the
host UUID. This supports multiple implants from the same host as separate endpoints.

- **Instance ID** (`ID`): `uuid.NewV4()` generated fresh each time the implant process starts.
  Unique per process instance.
- **Host UUID** (`UUID`): derived from host hardware (Windows: registry `HKLM\SYSTEM\HardwareConfig\LastConfig`,
  other OS: SHA256 of sorted MAC addresses). Same per machine, shared across all implants on that host.

The instance ID is stored in `asset_external_reference` for deduplication.

### 8.3 Naming Convention

Asset names include a type prefix and 8-character ID suffix for distinguishability:

| Type | Name format | Example |
|---|---|---|
| Session | `sliver-{hostname}-s-{id[:8]}` | `sliver-Vivobook-s-a1b2c3d4` |
| Beacon | `sliver-{hostname}-b-{id[:8]}` | `sliver-Vivobook-b-e5f6g7h8` |

### 8.4 Field Mapping

| Sliver field | OpenAEV field | Transform |
|---|---|---|
| `GetID()` (instance) | `asset_external_reference` | Direct |
| `GetHostname()` | `asset_hostname` | Direct |
| `GetHostname()` + `GetID()` | `asset_name` | `sliver-{hostname}-{s\|b}-{id[:8]}` |
| Username, transport, PID, interval | `asset_description` | `user=X \| transport=Y \| pid=Z` (beacon adds `\| interval=Ns`) |
| Ifconfig RPC (session) / `GetRemoteAddress()` (beacon) | `asset_ips` | Ifconfig: all non-loopback IPs; beacon: parsed from `host:port` |
| Ifconfig RPC (session only) | `asset_mac_addresses` | Normalized (lowercase, no colons), filtered broadcast/zero |
| `GetOS()` | `endpoint_platform` | `windows` -> `Windows`, `linux` -> `Linux`, `darwin` -> `MacOS` |
| `GetArch()` | `endpoint_arch` | `amd64` -> `x86_64`, `arm64` -> `arm64` |
| All agent attributes | `asset_metadata` | Key-value map, see below |

**Metadata keys** (all prefixed `sliver_`):

| Key | Source | Session | Beacon |
|---|---|---|---|
| `sliver_type` | `"session"` / `"beacon"` | x | x |
| `sliver_id` | `GetID()` | x | x |
| `sliver_uuid` | `GetUUID()` | x | x |
| `sliver_username` | `GetUsername()` | x | x |
| `sliver_transport` | `GetTransport()` | x | x |
| `sliver_pid` | `GetPID()` | x | x |
| `sliver_filename` | `GetFilename()` | x | x |
| `sliver_version` | `GetVersion()` | x | x |
| `sliver_os` | `GetOS()` | x | x |
| `sliver_integrity` | `GetIntegrity()` | x | x |
| `sliver_locale` | `GetLocale()` | x | x |
| `sliver_active_c2` | `GetActiveC2()` | x | x |
| `sliver_first_contact` | `GetFirstContact()` (RFC3339 UTC) | x | x |
| `sliver_interval` | `GetInterval()` (e.g. `60s`) | - | x |
| `sliver_jitter` | `GetJitter()` (e.g. `30s`) | - | x |

Session: 13 keys. Beacon: 15 keys.

### 8.5 Sync Mechanism

Two concurrent goroutines provide complementary sync strategies:

**Events stream** (real-time): subscribes to Sliver's `Events()` gRPC stream. Reacts to
`session-connected` events by calling Ifconfig + upsert. Reconnects automatically with 5s backoff
on stream errors.

**Poll loop** (consistency heartbeat): every `sync_interval` seconds (default 60), calls
`GetSessions()` + `GetBeacons()`, filters dead implants, and upserts each alive one. Catches
anything the events stream missed during reconnects.

### 8.6 Ifconfig Enrichment

For sessions, the connector calls `Ifconfig` RPC once per instance ID to get real network
interface data (all IPs + MACs). Results are cached in-memory (`ifconfigCache` keyed by instance
ID). If the RPC fails (timeout 15s), falls back to parsing `RemoteAddress` for a single IP.

Beacons cannot use Ifconfig (async implants have no interactive session). They use only the
fallback IP parsed from `GetRemoteAddress()`.

### 8.7 Known Limitations

- **Beacon IP overwrite**: when both a session and a beacon from the same host are upserted, the
  beacon's sparse IP data (`[]string{}` marshals to JSON `[]`, not null) can overwrite the
  session's rich Ifconfig data if they match by hostname+IP. Use different instance IDs to avoid
  matching.
- **External reference not updated on match**: the backend's `upsertEndpoint()` does not update
  `externalReference` when matching by hostname+IP or hostname+MAC. If a new instance ID session
  matches an old endpoint, the old external reference is preserved.
- **Dead session handling**: no explicit removal. The sync loop only upserts alive implants
  (`IsDead == false`). Dead implants stop receiving updates.

---

## 9. Roadmap (Phase 5)

| Feature | Description |
|---|---|
| More contracts | `upload`, `download`, `shell`, `execute-bof` |
| MinIO logo | Upload `openaev_sliver.png` (currently missing, causes non-fatal ERROR in log) |

---

## References

- Reference implementations: `openaev-injectors/` (Python)
- Backend controller: `openaev-api/.../rest/injector/InjectorApi.java`
- Frontend contract picker: `openaev-front/.../InjectContractPicker.tsx`
- Sliver server guide: `01-infrastructure.md`
- API pitfalls: `03-pitfalls.md`
