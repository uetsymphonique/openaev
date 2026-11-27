# API Reference & Pitfalls

> 21 pitfalls discovered while building the Sliver C2 connector integration with OpenAEV.
> Each one cost significant debugging time. Read this before starting a new integration.
>
> Pitfalls are grouped by category for faster lookup. The original discovery numbering
> is preserved in brackets (e.g. [#1]) for cross-reference with commit messages and notes.

---

## 1. Registration & Setup

### [#1] Multipart `input` part MUST have `Content-Type: application/json`

**Symptom**: HTTP 415 Unsupported Media Type when calling `POST /api/injectors`

**Root cause**: Go `multipart.Writer.CreateFormField()` sends `application/octet-stream` by default. Backend requires `application/json` for the `input` part.

**Fix** (Go):

```go
partHeader := make(textproto.MIMEHeader)
partHeader.Set("Content-Disposition", `form-data; name="input"`)
partHeader.Set("Content-Type", "application/json")
part, err := writer.CreatePart(partHeader)
```

**Applies to**: Any language using multipart/form-data. Ensure the `input` part has the correct MIME type.

---

### [#2] URL uses underscore: `/api/injector_contracts` NOT `/api/injector-contracts`

**Symptom**: HTTP 404 when calling `/api/injector-contracts/search`

**Root cause**: The injector contract API URL uses **underscore** (`_`), not hyphen (`-`).

| Correct | Wrong |
|---|---|
| `/api/injector_contracts` | `/api/injector-contracts` |
| `/api/injector_contracts/search` | `/api/injector-contracts/search` |

**Note**: This is inconsistent with `/api/atomic-testings` (uses hyphen). Frontend confirms: `const INJECTOR_CONTRACT_URI = '/api/injector_contracts'`.

---

### [#3] v2 Tenant Isolation -- `injectors_contracts` is in active-tables

**Symptom**: API returns 0 results even though data exists in the DB.

**Root cause**: Table `injectors_contracts` (and 6 related tables) is in `openaev.tenant.active-tables`. Every query goes through `TenantStatementInspector` + PostgreSQL function `can_access_tenant()` which reads GUC `app.current_tenants`. Without `TxCtx` -> returns 0 results.

**Applies to**: Direct DB queries or API calls missing session/tenant context. Admin user has proper tenant membership -- issue only surfaces when `TxCtx` is not resolved correctly.

---

### [#5] `GET /api/injectors` returns injectors but contracts list is always empty

**Symptom**: Response contains the injector but `injector_contracts: []` is always empty.

**Root cause**: The list injectors endpoint does not populate the `injector_contracts` field (lazy loading / v2 isolation).

**Fix**: Use `/api/injector_contracts/search` with pagination to view contracts.

---

### [#6] MinIO image path has tenant prefix

**Symptom**: Backend log shows continuous ERROR `NoSuchKey` for `injectors/images/{type}.png`. UI shows placeholder instead of logo.

**Root cause**: MinIO stores files using tenant-prefixed paths:

```
{bucket}/{tenantId}/injectors/images/{injector_type}.png
```

Upload flow: `InjectorService.registerExternalInjector()` -> `fileService.uploadFile()` -> `minioService.uploadFileInTenantPath()`. The `tenantId` comes from `TenantContext.getCurrentTenant()`.

Read flow: `FileService.getPlatformImage()` checks `{currentTenantId}/...` first, then falls back to `{DEFAULT_TENANT_UUID}/...`. It never reads a bare path without tenant prefix.

**How to upload**:

Method 1 -- Add a multipart `file` part (Content-Type: image/png) to `POST /api/injectors`.

Method 2 -- Direct MinIO upload:
```bash
mc cp logo.png minio/openaev/2cffad3a-0001-4078-b0e2-ef74274022c3/injectors/images/openaev_sliver.png
```

Overall MinIO structure:
```
openaev/                                    <- bucket
+-- {tenantId}/                             <- tenant-scoped files
|   +-- injectors/images/{type}.png
|   +-- collectors/images/{type}.png
|   +-- executors/images/icons/{type}.png
|   +-- executors/images/banners/{type}.png
+-- platform/                               <- platform-level (catalog)
    +-- connectors/logos/{slug}-logo.png
```

**Severity**: Non-fatal, cosmetic. UI shows placeholder when file is missing.

---

### [#7] Contract content JSON MUST have `contract_id`

**Symptom**: Create atomic testing on UI -> HTTP 404 "Element not found: null"

**Root cause**: Frontend `InjectForm.tsx:272` reads `injectorContractContent.contract_id` from the parsed JSON of `injector_contract_content`. If `contract_id` is missing, the field resolves to `undefined`, `JSON.stringify` strips it, and the backend receives null -> 404.

**Fix**: Add `"contract_id": "<contract-id>"` to the content JSON when registering a contract. The value must match the `contract_id` in `InjectorContractDTO`.

**Before** (broken):
```json
{"fields": [...], "platforms": ["Linux", "Windows", "MacOS"], "is_atomic_testing": true}
```

**After** (correct):
```json
{"contract_id": "openaev_sliver_execute", "fields": [...], "platforms": [...], "is_atomic_testing": true}
```

See [Deep Dive: Contract ID Bug](#deep-dive-contract-id-bug) below for the full investigation.

---

## 2. Inject Dispatch

### [#4] Scheduler `InjectsExecutionJob` runs every ~1 minute

**Symptom**: Inject already launched (QUEUING) but connector receives nothing.

**Root cause**: After `POST .../launch`, inject only transitions to QUEUING. Quartz scheduler job runs every ~1 minute, finds QUEUING injects, and dispatches them via RabbitMQ.

**Applies to**: Wait 0-60 seconds after launch before concluding there is an error. This is not a bug.

---

### [#19] Injector contract IDs use abbreviated names

**Symptom**: HTTP 404 "Injector contract not found: openaev_sliver_execute_powershell" when creating a step.

**Root cause**: The Sliver connector registers contracts with abbreviated names. Contract IDs must match exactly what was registered.

**Actual contract IDs**:
- `openaev_sliver_execute_cmd` (not `_execute_command`)
- `openaev_sliver_execute_psh` (not `_execute_powershell`)
- `openaev_sliver_execute_assembly`
- `openaev_sliver_sideload`
- `openaev_sliver_shellcode` (not `_execute_shell` or `_execute_shellcode`)

**Fix**: Use `GET /api/injector_contracts` to list registered contracts. Match the exact `injector_contract_id` values.

---

### [#20] Each Sliver contract expects its own `inject_content` JSON schema

**Symptom**: Connector receives the inject but logs "Empty script in psh content" or "Empty file_path in assembly content" and silently does nothing. The chaining step stays at RUN and the chain stalls.

**Root cause**: Each Sliver contract expects a specific `inject_content` schema. Using the wrong fields (e.g. `{"command": "..."}` for a PSH inject) results in an empty parsed struct; the connector returns without executing or calling back.

**Expected content per contract**:

| Contract | Expected fields |
|---|---|
| `openaev_sliver_execute_cmd` | `{"command": "whoami", "arguments": ""}` |
| `openaev_sliver_execute_psh` | `{"script": "Get-Process"}` |
| `openaev_sliver_execute_assembly` | `{"file_path": "/path/to.exe", "arguments": "", "process": ""}` |
| `openaev_sliver_sideload` | `{"file_path": "/path/to.dll", "entry_point": "", "arguments": "", "process": ""}` |
| `openaev_sliver_shellcode` | `{"file_path": "/path/to.bin", "pid": 0, "rwx_pages": false}` |

**Applies to**: Any caller creating injects for Sliver contracts. The connector does not validate content on receipt -- it fails silently and doesn't call back, stalling the chain.

---

## 3. Callback & Reporting

### [#8] Callback endpoint is NOT `/api/injects/{id}/traces`

**Symptom**: HTTP 405 Method Not Allowed when sending callback result.

**Root cause**: Endpoint `/api/injects/{id}/traces` does not exist for POST. Correct endpoints:

| Endpoint | Purpose |
|---|---|
| `POST /api/injects/execution/reception/{injectId}` | Acknowledge receipt (EXECUTING -> PENDING) |
| `POST /api/injects/execution/callback/{injectId}` | Send result (injector, no agent) |
| `POST /api/injects/execution/{agentId}/callback/{injectId}` | Send result (with agent) |

---

### [#9] MUST call `execution/reception` BEFORE callback `complete`

**Symptom**: HTTP 409 "Cannot complete inject that is not in PENDING state"

**Root cause**: After dispatch via RabbitMQ, inject is in EXECUTING state. Callback with `execution_action: complete` requires the inject to be in PENDING state.

External injector must call in order:
1. `POST /api/injects/execution/reception/{injectId}` with `{"tracking_total_count": 1}` -> transitions to PENDING
2. `POST /api/injects/execution/callback/{injectId}` with `execution_action: complete` -> finishes inject

Backend code (`InjectExecutionService:54-64`):
```java
if (InjectExecutionAction.complete.equals(input.getAction())
    && !ExecutionStatus.PENDING.equals(inject.getStatus().get().getName())) {
    throw new DataIntegrityViolationException(
        "Cannot complete inject that is not in PENDING state");
}
```

**Applies to**: Every external connector must call reception immediately upon receiving the inject from RabbitMQ, before executing the command.

---

### [#10] Callback body schema differs from expectations

**Symptom**: HTTP 400 when sending callback with wrong body format.

**Root cause**: Body must use the exact `InjectExecutionInput` schema:

```json
{
  "execution_message": "...",
  "execution_status": "SUCCESS",
  "execution_action": "complete",
  "execution_duration": 1500,
  "execution_context_identifiers": ["asset-id-1"]
}
```

| Field | Required | Type | Description |
|---|---|---|---|
| `execution_message` | Yes (NotBlank) | string | Result content |
| `execution_status` | Yes (NotBlank) | string | `SUCCESS` or `ERROR` |
| `execution_action` | No | enum | `complete`, `command_execution`, `data`, etc. |
| `execution_duration` | No | int | Execution time (ms) |
| `execution_context_identifiers` | No | string[] | Asset IDs to scope trace per target |

**Notes**:
- `execution_context_identifiers` is a **string array** (asset IDs), NOT a map/object
- `execution_action` enum values: `complete`, `command_execution`, `data`, `prerequisite_check`, `prerequisite_execution`, `cleanup_execution`, `file_execution`, `file_drop`, `dns_resolution`

---

## 4. Chaining Engine

### [#11] NPE in `InjectHelper.getInjectTeams()` for atomic testing injects

**Symptom**: Every atomic testing inject transitions to ERROR status immediately after scheduler dispatch. Connector never receives the RabbitMQ message.

**Root cause**: `InjectHelper.getInjectTeams()` unconditionally called `inject.getExercise().getTeams()` on the `isAllTeams` path. Atomic testing injects have **no exercise** (`inject.getExercise()` returns null), causing NPE.

Call stack:
```
InjectsExecutionJob.executeInTenant()
  -> injectHelper.executableInject()
    -> toExecutableInject()
      -> getInjectTeams()
        -> inject.getExercise().getTeams()   <- NPE: exercise is null
```

**Fix**: Reversed the null check logic:
```java
private List<Team> getInjectTeams(@NotNull final Inject inject) {
    Exercise exercise = inject.getExercise();
    if (exercise == null || !inject.isAllTeams()) {
      inject.getTeams().forEach(team -> Hibernate.initialize(team.getUsers()));
      return inject.getTeams();
    }
    exercise.getTeams().forEach(team -> Hibernate.initialize(team.getUsers()));
    return exercise.getTeams();
}
```

**File**: `openaev-api/.../helper/InjectHelper.java`

---

### [#12] NPE in `InjectsExecutionJob` -- null `expectations` in parent inject

**Symptom**: Chaining scenario inject fails with NPE during dependency condition evaluation. Child inject goes to ERROR, never dispatched.

**Root cause**: `checkErrorMessagesPreExecution()` reads `parent.getContent().get("expectations")` to build condition keys. External injector contracts typically omit expectations from content JSON, so `get("expectations")` returns null, and `.elements()` on null causes NPE.

**Fix**: Null guard before iterating:
```java
JsonNode expectationsNode =
    injectDependency.getCompositeId().getInjectParent().getContent().get("expectations");
List<String> availableKeys = new ArrayList<>(
    expectationsNode == null
        ? List.of()
        : StreamSupport.stream(...).map(...).toList());
availableKeys.add("execution");
```

**File**: `openaev-api/.../scheduler/jobs/InjectsExecutionJob.java`

---

### [#16] NPE in `getExecutionIndex()` -- missing `target_selector`

**Symptom**: Chaining engine Step 1 completes but Step 2 is never dispatched. Backend log:
```
Error processing batch - Error during ingestion
NullPointerException: Cannot invoke "JsonNode.asText()" because ... is null
  at AttackPathExecutionIngestionService.getExecutionIndex(line 723)
```

**Root cause**: `getExecutionIndex()` assumes all injector injects have a `target_selector` field in content JSON. External injectors don't include this field. The NPE crashes `InjectExecutionStep.update()`, preventing the step from reaching END status, stalling the chain.

**Fix**: Null guard with fallback to asset-based resolution:
```java
JsonNode targetSelectorNode = inject.getContent().get("target_selector");
if (targetSelectorNode == null) {
    if (inject.getAssets().isEmpty()) return null;
    target = inject.getAssets().getFirst().getId();
    return AttackPathIds.executionNode(inject.getId(), target, inject.getInjector().getId());
}
```

**File**: `openaev-api/.../service/attackpath/ingestion/AttackPathExecutionIngestionService.java:723`

---

### [#17] DEPEND_ON condition requires step template ID as `condition_value`

**Symptom**: Backend log shows `[Chaining] DEPEND_ON condition has no step template ID value: {conditionId}`. All dependent steps are never dispatched.

**Root cause**: The chaining engine reads `condition.getValue()` as the parent step template ID, then checks if that template has been executed. Without `condition_value`, the check always returns false.

**Correct creation**:
```json
{
  "step_workflow_id": "<workflow-id>",
  "step_action": "INJECT_EXECUTION",
  "step_conditions": [
    {
      "condition_type": "DEPEND_ON",
      "condition_value": "<parent-step-template-id>"
    }
  ],
  "step_data_step": { ... }
}
```

**File**: `openaev-api/.../service/chaining/ConditionService.java:722-730`

---

### [#18] AND root wrapping DEPEND_ON breaks chaining engine evaluation

**Symptom**: Chaining workflow starts all steps simultaneously (ignoring DEPEND_ON order), or only the first step executes while the rest are permanently blocked.

**Root cause**: Two bugs in `ConditionService.checkCondition()` when DEPEND_ON conditions are created via the conditions API (which wraps them in an AND root):

**Bug A** -- depend-on pass misses nested DEPEND_ON:
- `findAllConditionsByStepId()` returns conditions linked to the step via `conditions_steps`
- Only the AND root is linked (not the DEPEND_ON child)
- The depend-on pass filters by `isDependOnCondition()` on linked conditions
- AND is not DEPEND_ON, so the pass finds nothing -- all steps execute in parallel

**Bug B** -- filter evaluation blocks on DEPEND_ON leaf:
- `isFilterCondition()` returns true for the AND root
- `isFilterTreeSatisfied()` recurses into the DEPEND_ON child, treats it as a filter leaf
- `resolveAllFilterValues()` returns empty (DEPEND_ON has no keyTypes/key)
- `anyMatch()` on empty stream returns false -- step permanently blocked

**Fix** (two parts):

Part 1 -- Recursively collect DEPEND_ON from condition tree:
```java
List<Condition> dependOnConditions =
    conditionTemplate.stream()
        .flatMap(c -> collectDependOnConditions(c).stream())
        .toList();
```

Part 2 -- DEPEND_ON passthrough in filter tree:
```java
if (condition.getType() == ConditionType.DEPEND_ON) {
    return true;
}
```

**File**: `openaev-api/.../service/chaining/ConditionService.java`

---

### [#21] `POST /api/exercises` with `exercise_scenario` does NOT copy workflow steps

**Symptom**: Exercise created with `exercise_scenario` pointing to a chaining scenario has 0 steps and 0 conditions in its TEMPLATE workflow. Setting to RUNNING immediately ends (NO_MORE_PROGRESS).

**Root cause**: `POST /api/exercises` creates the exercise entity and an empty TEMPLATE workflow. It does NOT call `stepService.copyStepTemplate()`. The step copy happens only in `createRunningExerciseFromScenario` (line 749 of `ScenarioApi.java`).

**Fix**: Use the proper scenario launch endpoint:
```
POST /api/scenarios/{scenarioId}/exercise/running
```

This calls `createRunningExerciseFromScenario` which:
1. Creates the exercise via `scenarioToExerciseService.toExercise()`
2. Copies the scenario's workflow TEMPLATE via `copyWorkflowTemplateToSimulation()`
3. Copies all step templates and conditions via `stepService.copyStepTemplate()`
4. Creates a RUN workflow and starts the chaining engine

---

## 5. Data Integrity

### [#13] Exercise creation from scenario -- `POST /api/exercises` ignores scenario field

**Symptom**: Exercise created via `POST /api/exercises` with `"exercise_scenario": "<id>"` has `exercise_scenario: null`. Injects from the scenario are not copied.

**Root cause**: `CreateExerciseInput` does not have an `exercise_scenario` field. The JSON property is silently discarded.

**Fix**: Use `POST /api/scenarios/{scenarioId}/exercise/running` to create an exercise from a scenario.

---

### [#14] PUT inject requires full payload -- partial update drops fields

**Symptom**: After `PUT /api/injects/{id}` with only the field you want to change, all other fields reset to defaults.

**Root cause**: PUT replaces the entire inject. Any field not included in the request body is set to its default.

**Fix**: Always `GET` the full inject first, modify the field, and `PUT` the complete object back.

```bash
INJECT=$(curl -s "http://localhost:8080/api/injects/$INJECT_ID" -H "Authorization: Bearer $TOKEN")
echo "$INJECT" | python3 -c "
import json, sys
data = json.load(sys.stdin)
data['inject_depends_on'] = ['$PARENT_ID']
print(json.dumps(data))
" | curl -X PUT "http://localhost:8080/api/injects/$INJECT_ID" \
  -H "Content-Type: application/json" -H "Authorization: Bearer $TOKEN" -d @-
```

---

### [#14b] `DELETE /api/injectors/{id}` cascade-deletes ALL injects

**Symptom**: After deleting an injector, all injects in every scenario that used any of that injector's contracts are also deleted.

**Root cause**: Database `ON DELETE CASCADE` chain: `injectors` -> `injectors_contracts` -> `injects`. Deleting the injector destroys all contracts and all injects referencing them, across ALL scenarios/exercises.

**Workaround**: Never delete an injector if its contracts are referenced by existing injects. The connector's `POST /api/injectors` upserts on restart -- no need to delete and recreate.

---

### [#15] Exercise start_date validation -- future date required

**Symptom**: `exercise_start_date: This date must be now or in the future` when creating an exercise.

**Root cause**: `CreateExerciseInput` has `@FutureOrPresent` validation on `exercise_start_date`. Using `$(date -u)` can fail due to validation timing.

**Fix**: Add a 2-5 minute offset: `$(date -u -d "+5 minutes" +%Y-%m-%dT%H:%M:%S.000Z)`

---

## Deep Dive: Contract ID Bug

> Full investigation of [#7] above. Discovered 2026-11-23 when creating an atomic testing from the UI.

### Symptom

Creating an atomic testing on the UI (Atomic testings > Create > Select "Sliver - Execute Command" > Fill form > Create):
- HTTP 404 Not Found
- Response: `{"id": "ff7562a4-...", "message": "Element not found: null"}`
- Request URL: `POST /api/tenants/{tenantId}/atomic-testings`

Request body from browser DevTools -- note: `inject_injector_contract` is completely absent:
```json
{
  "inject_title": "test 2",
  "inject_content": {"expectations": [], "command": "whoami", "arguments": ""},
  "inject_injector": "openaev-sliver-connector",
  ...
}
```

### Frontend data flow

1. `InjectForm.tsx:272` builds the request:
   ```typescript
   inject_injector_contract: injectorContractContent.contract_id,
   ```
2. `injectorContractContent` = `JSON.parse()` of `injector_contract_content` from DB
3. Sliver contract content had **no** `contract_id` field
4. `injectorContractContent.contract_id` = `undefined`
5. `JSON.stringify({..., inject_injector_contract: undefined})` strips the field
6. Backend receives null -> 404 "Element not found: null"

### Comparison

Email contract (works) has `"contract_id": "138ad8f8-..."` in content JSON. Sliver contract (broken) was missing it entirely.

### Why it was missed

The reference schema (`InjectorContractConverted`) does not clearly document that `contract_id` is mandatory in the content JSON. It is set implicitly by the backend for built-in contracts (Email, SMS, etc.) but must be explicitly included by external connectors.

### Fix

Added `"contract_id": "openaev_sliver_execute"` (and corresponding IDs for all 5 contracts) to the contract content JSON in the connector's registration code (`cmd/connector/main.go`).

### Verification

```bash
curl -s http://localhost:8080/api/injector_contracts/search \
  -H 'Content-Type: application/json' -H "Authorization: Bearer $TOKEN" \
  -d '{"size":100}' | python3 -c "
import json, sys
data = json.load(sys.stdin)
for c in data.get('content', []):
    if 'sliver' in c.get('injector_contract_id', ''):
        content = json.loads(c['injector_contract_content'])
        print(c['injector_contract_id'], '->', content.get('contract_id', 'MISSING'))
"
```

### Lessons learned

1. `contract_id` is mandatory in `injector_contract_content` JSON for every external connector contract
2. The value must match the `contract_id` in `InjectorContractDTO`
3. This frontend dependency is not documented -- verify by comparing with built-in contracts
4. When encountering "Element not found: null", check the request body for missing fields -- browser DevTools does not display `undefined` fields

---

## Quick Reference Table

| # | Category | Pitfall | Identification |
|---|---|---|---|
| 1 | Setup | Missing Content-Type on multipart part | HTTP 415 |
| 2 | Setup | Underscore not hyphen in URL | HTTP 404 on `/api/injector-contracts` |
| 3 | Setup | Missing tenant context | 200 but 0 results |
| 5 | Setup | Injectors list has no contracts | `injector_contracts: []` |
| 6 | Setup | MinIO image path has tenant prefix | NoSuchKey in log |
| 7 | Setup | Missing contract_id in content JSON | HTTP 404 "Element not found: null" |
| 4 | Dispatch | Scheduler delay ~1 minute | Inject not dispatched immediately |
| 19 | Dispatch | Abbreviated contract IDs | HTTP 404 "not found" |
| 20 | Dispatch | Wrong inject_content schema per contract | Connector logs "Empty script/file_path" |
| 8 | Callback | Wrong callback endpoint URL | HTTP 405 |
| 9 | Callback | Missing reception before complete | HTTP 409 "not in PENDING state" |
| 10 | Callback | Wrong callback body schema | HTTP 400 |
| 11 | Chaining | NPE in getInjectTeams (atomic testing) | Inject -> ERROR, never dispatched |
| 12 | Chaining | NPE null expectations in parent | Child inject -> ERROR |
| 16 | Chaining | NPE missing target_selector | Step update crashes, chain stalls |
| 17 | Chaining | DEPEND_ON needs step template ID | "has no step template ID value" |
| 18 | Chaining | AND root + DEPEND_ON: two engine bugs | Steps run in parallel or permanently blocked |
| 21 | Chaining | Exercise from scenario has no steps | TEMPLATE workflow has 0 steps |
| 13 | Data | POST /api/exercises ignores scenario field | exercise_scenario is null |
| 14 | Data | PUT inject requires full payload | Fields reset to defaults |
| 14b | Data | Injector DELETE cascades to all injects | Injects disappear from scenarios |
| 15 | Data | Exercise start_date must be future | "This date must be now or in the future" |
