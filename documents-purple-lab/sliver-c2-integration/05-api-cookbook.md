# API Cookbook

> Step-by-step curl examples for creating and running atomic testings, scenarios,
> and simulations (exercises) with the Sliver connector.
>
> All examples assume the backend is at `http://localhost:8080` and the Sliver
> connector is registered and listening on RabbitMQ.

---

## Prerequisites

```bash
API="http://localhost:8080"
TOKEN="<admin-token-UUID>"   # from openaev.admin.token in application.properties
AUTH="Authorization: Bearer $TOKEN"
CT="Content-Type: application/json"

# Helper to extract JSON fields
json() { python3 -c "import json,sys; d=json.load(sys.stdin); $1"; }
```

### Find your tenant ID

```bash
curl -s "$API/api/me" -H "$AUTH" | json "print(d['user_organization'])"
```

Store it:

```bash
TENANT="2cffad3a-0001-4078-b0e2-ef74274022c3"
```

### Find target asset

```bash
curl -s "$API/api/assets/endpoints" -H "$AUTH" | \
  json "
for e in d:
    print(e['asset_id'], e['endpoint_hostname'], e.get('endpoint_platform',''))
"
```

Store the asset ID of the target machine (must match a Sliver session hostname):

```bash
ASSET="534facf7-0f36-41cb-8ef8-746dbf9e7485"
```

### Verify connector is registered

```bash
curl -s "$API/api/injectors" -H "$AUTH" | \
  json "
for i in d:
    print(i['injector_id'], i['injector_name'], len(i.get('injector_contracts',[])), 'contracts')
"
```

---

## 1. Atomic Testing

Atomic testing runs a single inject outside of any scenario or exercise. Useful
for quick validation of a contract.

### 1.1 Create

```bash
AT=$(curl -s -X POST "$API/api/atomic-testings" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"inject_title\": \"Quick CMD test\",
    \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
    \"inject_content\": {
      \"command\": \"whoami\",
      \"arguments\": \"\"
    },
    \"inject_assets\": [\"$ASSET\"],
    \"inject_all_teams\": false
  }")
AT_ID=$(echo "$AT" | json "print(d['inject_id'])")
echo "Atomic testing: $AT_ID"
```

### 1.2 Launch

```bash
curl -s -X POST "$API/api/atomic-testings/$AT_ID/launch" \
  -H "$AUTH" -H "$CT" | json "
st = d.get('inject_status', {})
print('status:', st.get('status_name', st) if isinstance(st, dict) else st)
"
```

### 1.3 Check status

```bash
curl -s "$API/api/atomic-testings/$AT_ID" -H "$AUTH" | json "
st = d.get('inject_status', {})
print('status:', st.get('status_name', st) if isinstance(st, dict) else st)
"
```

Status flow: QUEUING -> PENDING -> EXECUTED (or ERROR).

### 1.4 Delete

```bash
curl -s -X DELETE "$API/api/atomic-testings/$AT_ID" -H "$AUTH"
```

### 1.5 Content per contract

| Contract | inject_content |
|---|---|
| `openaev_sliver_execute_cmd` | `{"command": "whoami", "arguments": "/all"}` |
| `openaev_sliver_execute_psh` | `{"script": "Get-Process"}` |
| `openaev_sliver_execute_assembly` | `{"file_path": "/abs/path/to.exe", "arguments": "", "process": ""}` |
| `openaev_sliver_sideload` | `{"file_path": "/abs/path/to.dll", "entry_point": "VoidFunc", "arguments": "", "process": ""}` |
| `openaev_sliver_shellcode` | `{"file_path": "/abs/path/to.exe", "pid": 0, "rwx_pages": false}` |

For file-based contracts (ASM, SLD, SHC), `file_path` must be an absolute path
accessible from the connector machine, not the OpenAEV server.

---

## 2. Scenario (chaining)

A chaining scenario executes steps sequentially using DEPEND_ON conditions.
Each step waits for its predecessor to reach END before starting.

### 2.1 Create scenario

```bash
SCENARIO=$(curl -s -X POST "$API/api/scenarios" \
  -H "$AUTH" -H "$CT" \
  -d '{
    "scenario_name": "My Chaining Scenario",
    "scenario_description": "Sequential execution of Sliver contracts",
    "scenario_is_chaining": true
  }')
SCENARIO_ID=$(echo "$SCENARIO" | json "print(d['scenario_id'])")
echo "Scenario: $SCENARIO_ID"
```

### 2.2 Find the workflow TEMPLATE

Creating a chaining scenario automatically creates a TEMPLATE workflow. Find it:

```bash
WORKFLOW_ID=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
  SELECT workflow_id FROM workflows
  WHERE workflow_scenario_id = '$SCENARIO_ID'
    AND workflow_status = 'TEMPLATE'
  LIMIT 1;
")
echo "Workflow: $WORKFLOW_ID"
```

### 2.3 Add step templates

Each step is an inject wrapped in a step container. Steps are added to the
scenario's workflow TEMPLATE.

```bash
# Step 1: CMD
STEP1=$(curl -s -X POST "$API/api/tenants/$TENANT/steps" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"step_workflow_id\": \"$WORKFLOW_ID\",
    \"step_action\": \"INJECT_EXECUTION\",
    \"step_data_step\": {
      \"type\": \"inject\",
      \"inject_title\": \"Step 1: CMD whoami\",
      \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
      \"inject_content\": {
        \"command\": \"whoami\",
        \"arguments\": \"/all\",
        \"expectations\": []
      },
      \"inject_assets\": [\"$ASSET\"],
      \"inject_depends_duration\": 0,
      \"inject_all_teams\": false,
      \"inject_enabled\": true
    }
  }")
STEP1_ID=$(echo "$STEP1" | json "print(d['step_id'])")
echo "Step 1: $STEP1_ID"

# Step 2: PSH
STEP2=$(curl -s -X POST "$API/api/tenants/$TENANT/steps" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"step_workflow_id\": \"$WORKFLOW_ID\",
    \"step_action\": \"INJECT_EXECUTION\",
    \"step_data_step\": {
      \"type\": \"inject\",
      \"inject_title\": \"Step 2: PSH Get-Process\",
      \"inject_injector_contract\": \"openaev_sliver_execute_psh\",
      \"inject_content\": {
        \"script\": \"Get-Process | Select-Object -First 10\",
        \"expectations\": []
      },
      \"inject_assets\": [\"$ASSET\"],
      \"inject_depends_duration\": 0,
      \"inject_all_teams\": false,
      \"inject_enabled\": true
    }
  }")
STEP2_ID=$(echo "$STEP2" | json "print(d['step_id'])")
echo "Step 2: $STEP2_ID"
```

Repeat for as many steps as needed. Each step uses the appropriate contract and
content schema (see table in section 1.4).

### 2.4 Create DEPEND_ON conditions

Each dependency links a child step to its predecessor. The structure is an AND
root wrapping a DEPEND_ON child. The AND root is linked to the gated step, and
the DEPEND_ON child's `condition_value` is the predecessor's step template ID.

```bash
# Step 2 depends on Step 1
curl -s -X POST "$API/api/tenants/$TENANT/conditions" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"event_name\": \"Step2 waits for Step1\",
    \"event_workflow_id\": \"$WORKFLOW_ID\",
    \"event_step_ids\": [\"$STEP2_ID\"],
    \"event_conditions\": [
      {
        \"condition_temporary_id\": \"root_1\",
        \"condition_type\": \"AND\"
      },
      {
        \"condition_temporary_id\": \"dep_1\",
        \"condition_temporary_id_condition_parent\": \"root_1\",
        \"condition_type\": \"DEPEND_ON\",
        \"condition_value\": \"$STEP1_ID\"
      }
    ]
  }" | json "print('Condition:', d.get('event_id', d))"
```

For N steps, create N-1 conditions (step2->step1, step3->step2, ..., stepN->stepN-1).

### 2.5 Verify setup

```bash
docker exec openaev-dev-pgsql psql -U openaev -d openaev -c "
  SELECT s.step_id, i.inject_title, s.step_status,
    (SELECT COUNT(*) FROM conditions_steps cs WHERE cs.step_id = s.step_id) as conditions
  FROM steps s
  LEFT JOIN injects i ON i.inject_id = s.step_id
  WHERE s.step_workflow_id = '$WORKFLOW_ID'
  ORDER BY s.step_created_at;
"
```

Expected: first step has 0 conditions, all others have 1.

### 2.6 Launch

The correct endpoint creates the exercise, copies all steps and conditions from
the scenario, and starts the chaining engine in one call:

```bash
EXERCISE=$(curl -s -X POST "$API/api/scenarios/$SCENARIO_ID/exercise/running" \
  -H "$AUTH" -H "$CT")
EXERCISE_ID=$(echo "$EXERCISE" | json "print(d['exercise_id'])")
EXERCISE_STATUS=$(echo "$EXERCISE" | json "print(d['exercise_status'])")
echo "Exercise: $EXERCISE_ID ($EXERCISE_STATUS)"
```

Do NOT use `POST /api/exercises` with `exercise_scenario` for chaining --
it creates an empty workflow with 0 steps (see pitfall #21 in 03-api-reference.md).

### 2.7 Monitor execution

```bash
EXERCISE_ID="<from above>"
while true; do
  RUNTIME=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT s.step_status FROM steps s
    WHERE s.step_workflow_id IN (
      SELECT workflow_id FROM workflows
      WHERE workflow_simulation_id = '$EXERCISE_ID' AND workflow_status = 'RUN'
    )
    ORDER BY s.step_created_at;
  ")
  END_COUNT=$(echo "$RUNTIME" | grep -c 'END' 2>/dev/null || echo 0)
  RUN_COUNT=$(echo "$RUNTIME" | grep -c '^RUN$' 2>/dev/null || echo 0)
  READY_COUNT=$(echo "$RUNTIME" | grep -c 'READY' 2>/dev/null || echo 0)
  echo "[$(date +%H:%M:%S)] END=$END_COUNT RUN=$RUN_COUNT READY=$READY_COUNT"

  WF=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT workflow_status FROM workflows
    WHERE workflow_simulation_id = '$EXERCISE_ID'
      AND workflow_status IN ('RUN','END')
    ORDER BY workflow_created_at DESC LIMIT 1;
  ")
  [ "$WF" = "END" ] && echo "Workflow finished." && break
  sleep 5
done
```

---

## 3. Scenario (time-based)

A time-based scenario dispatches injects based on time offsets from exercise
start (`inject_depends_duration` seconds). No workflow, no steps, no conditions.
Injects belong directly to the scenario and are copied to the exercise on launch.

### 3.1 Create scenario

```bash
SCENARIO=$(curl -s -X POST "$API/api/scenarios" \
  -H "$AUTH" -H "$CT" \
  -d '{
    "scenario_name": "My Time-Based Scenario",
    "scenario_description": "Sliver commands at timed intervals"
  }')
SCENARIO_ID=$(echo "$SCENARIO" | json "print(d['scenario_id'])")
echo "Scenario: $SCENARIO_ID"
```

No `scenario_is_chaining` field (or set to `false`). No workflow TEMPLATE is
created for time-based scenarios.

### 3.2 Add injects to scenario

```bash
# Inject 1: immediately at start (depends_duration = 0)
curl -s -X POST "$API/api/scenarios/$SCENARIO_ID/injects" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"inject_title\": \"CMD whoami\",
    \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
    \"inject_content\": {
      \"command\": \"whoami\",
      \"arguments\": \"/all\",
      \"expectations\": []
    },
    \"inject_assets\": [\"$ASSET\"],
    \"inject_depends_duration\": 0,
    \"inject_all_teams\": false,
    \"inject_enabled\": true
  }" | json "print('Inject 1:', d['inject_id'])"

# Inject 2: 60 seconds after start
curl -s -X POST "$API/api/scenarios/$SCENARIO_ID/injects" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"inject_title\": \"PSH Get-Process\",
    \"inject_injector_contract\": \"openaev_sliver_execute_psh\",
    \"inject_content\": {
      \"script\": \"Get-Process | Select-Object -First 10\",
      \"expectations\": []
    },
    \"inject_assets\": [\"$ASSET\"],
    \"inject_depends_duration\": 60,
    \"inject_all_teams\": false,
    \"inject_enabled\": true
  }" | json "print('Inject 2:', d['inject_id'])"

# Inject 3: 120 seconds after start
curl -s -X POST "$API/api/scenarios/$SCENARIO_ID/injects" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"inject_title\": \"ASM execute-assembly\",
    \"inject_injector_contract\": \"openaev_sliver_execute_assembly\",
    \"inject_content\": {
      \"file_path\": \"/abs/path/to/payload.exe\",
      \"arguments\": \"\",
      \"process\": \"\",
      \"expectations\": []
    },
    \"inject_assets\": [\"$ASSET\"],
    \"inject_depends_duration\": 120,
    \"inject_all_teams\": false,
    \"inject_enabled\": true
  }" | json "print('Inject 3:', d['inject_id'])"
```

`inject_depends_duration` controls timing (seconds from exercise start):
- 0 = immediately
- 60 = 1 minute after start
- 120 = 2 minutes after start

### 3.3 List scenario injects

```bash
curl -s "$API/api/scenarios/$SCENARIO_ID/injects" -H "$AUTH" | \
  json "
for i in d:
    print(i['inject_id'], i.get('inject_depends_duration',0), 's', i.get('inject_title',''))
"
```

### 3.4 Launch

Same endpoint as chaining scenarios. `toExercise()` copies all injects from the
scenario to a new exercise and sets it to RUNNING. The scheduler dispatches each
inject when its time offset is reached.

```bash
EXERCISE=$(curl -s -X POST "$API/api/scenarios/$SCENARIO_ID/exercise/running" \
  -H "$AUTH" -H "$CT")
EXERCISE_ID=$(echo "$EXERCISE" | json "print(d['exercise_id'])")
echo "Exercise: $EXERCISE_ID ($(echo "$EXERCISE" | json "print(d['exercise_status'])"))"
```

### 3.5 Monitor

```bash
curl -s "$API/api/exercises/$EXERCISE_ID/injects" -H "$AUTH" | \
  json "
for i in d:
    print(i['inject_id'], i.get('inject_status','?'), i.get('inject_title',''))
"
```

Inject statuses: DRAFT -> QUEUING -> PENDING -> EXECUTED (or ERROR).

The scheduler checks every ~10 seconds. An inject with `inject_depends_duration: 60`
fires approximately 60-70 seconds after the exercise starts.

---

## 4. Simulation -- time-based (direct exercise, no scenario)

Creates an exercise directly without a scenario. Injects are dispatched based on
time offsets (`inject_depends_duration` seconds from exercise start). No workflow,
no steps, no conditions.

### 4.1 Create exercise

```bash
START_DATE=$(date -u -d "+5 minutes" +%Y-%m-%dT%H:%M:%S.000Z)
EXERCISE=$(curl -s -X POST "$API/api/exercises" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"exercise_name\": \"My Time-Based Exercise\",
    \"exercise_start_date\": \"$START_DATE\"
  }")
EXERCISE_ID=$(echo "$EXERCISE" | json "print(d['exercise_id'])")
echo "Exercise: $EXERCISE_ID"
```

No `exercise_is_chaining` field (or set to `false`).

### 4.2 Add injects

Injects are added directly to the exercise (no workflow/step wrapper needed):

```bash
curl -s -X POST "$API/api/exercises/$EXERCISE_ID/injects" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"inject_title\": \"CMD whoami\",
    \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
    \"inject_content\": {
      \"command\": \"whoami\",
      \"arguments\": \"\",
      \"expectations\": []
    },
    \"inject_assets\": [\"$ASSET\"],
    \"inject_depends_duration\": 0,
    \"inject_all_teams\": false,
    \"inject_enabled\": true
  }" | json "print('Inject:', d['inject_id'])"
```

Set `inject_depends_duration` to control timing (seconds from exercise start):
- 0 = immediately at start
- 60 = 1 minute after start
- 120 = 2 minutes after start

### 4.3 Start exercise

```bash
# Update start time to now
NOW=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
curl -s -X PUT "$API/api/exercises/$EXERCISE_ID" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"exercise_name\": \"My Time-Based Exercise\",
    \"exercise_start_date\": \"$NOW\"
  }" > /dev/null

# Set status to RUNNING
curl -s -X PUT "$API/api/exercises/$EXERCISE_ID/status" \
  -H "$AUTH" -H "$CT" \
  -d '{"exercise_status": "RUNNING"}' | json "print('Status:', d['exercise_status'])"
```

### 4.4 Check inject results

```bash
curl -s "$API/api/exercises/$EXERCISE_ID/injects" -H "$AUTH" | \
  json "
for i in d:
    print(i['inject_id'], i.get('inject_status','?'), i.get('inject_title',''))
"
```

---

## 5. Simulation -- chaining (direct exercise, no scenario)

Creates a chaining exercise directly. Steps execute sequentially via DEPEND_ON
conditions, same engine as chaining scenarios. The exercise owns its own workflow
TEMPLATE -- no scenario needed.

### 5.1 Create chaining exercise

```bash
EXERCISE=$(curl -s -X POST "$API/api/exercises" \
  -H "$AUTH" -H "$CT" \
  -d '{
    "exercise_name": "My Chaining Exercise",
    "exercise_is_chaining": true
  }')
EXERCISE_ID=$(echo "$EXERCISE" | json "print(d['exercise_id'])")
echo "Exercise: $EXERCISE_ID"
```

`exercise_is_chaining: true` creates a TEMPLATE workflow automatically (same as
`scenario_is_chaining: true` does for scenarios).

### 5.2 Find the workflow TEMPLATE

```bash
WORKFLOW_ID=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
  SELECT workflow_id FROM workflows
  WHERE workflow_simulation_id = '$EXERCISE_ID'
    AND workflow_status = 'TEMPLATE'
  LIMIT 1;
")
echo "Workflow: $WORKFLOW_ID"
```

### 5.3 Add step templates

Same API as chaining scenarios -- steps are added to the workflow TEMPLATE:

```bash
# Step 1: CMD
STEP1=$(curl -s -X POST "$API/api/tenants/$TENANT/steps" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"step_workflow_id\": \"$WORKFLOW_ID\",
    \"step_action\": \"INJECT_EXECUTION\",
    \"step_data_step\": {
      \"type\": \"inject\",
      \"inject_title\": \"Step 1: CMD whoami\",
      \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
      \"inject_content\": {
        \"command\": \"whoami\",
        \"arguments\": \"/all\",
        \"expectations\": []
      },
      \"inject_assets\": [\"$ASSET\"],
      \"inject_depends_duration\": 0,
      \"inject_all_teams\": false,
      \"inject_enabled\": true
    }
  }")
STEP1_ID=$(echo "$STEP1" | json "print(d['step_id'])")
echo "Step 1: $STEP1_ID"

# Step 2: PSH
STEP2=$(curl -s -X POST "$API/api/tenants/$TENANT/steps" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"step_workflow_id\": \"$WORKFLOW_ID\",
    \"step_action\": \"INJECT_EXECUTION\",
    \"step_data_step\": {
      \"type\": \"inject\",
      \"inject_title\": \"Step 2: PSH Get-Process\",
      \"inject_injector_contract\": \"openaev_sliver_execute_psh\",
      \"inject_content\": {
        \"script\": \"Get-Process | Select-Object -First 10\",
        \"expectations\": []
      },
      \"inject_assets\": [\"$ASSET\"],
      \"inject_depends_duration\": 0,
      \"inject_all_teams\": false,
      \"inject_enabled\": true
    }
  }")
STEP2_ID=$(echo "$STEP2" | json "print(d['step_id'])")
echo "Step 2: $STEP2_ID"
```

### 5.4 Create DEPEND_ON conditions

Same structure as chaining scenarios:

```bash
# Step 2 depends on Step 1
curl -s -X POST "$API/api/tenants/$TENANT/conditions" \
  -H "$AUTH" -H "$CT" \
  -d "{
    \"event_name\": \"Step2 waits for Step1\",
    \"event_workflow_id\": \"$WORKFLOW_ID\",
    \"event_step_ids\": [\"$STEP2_ID\"],
    \"event_conditions\": [
      {
        \"condition_temporary_id\": \"root_1\",
        \"condition_type\": \"AND\"
      },
      {
        \"condition_temporary_id\": \"dep_1\",
        \"condition_temporary_id_condition_parent\": \"root_1\",
        \"condition_type\": \"DEPEND_ON\",
        \"condition_value\": \"$STEP1_ID\"
      }
    ]
  }" | json "print('Condition:', d.get('event_id', d))"
```

### 5.5 Start exercise

Setting status to RUNNING triggers `startWorkflowBySimulationId` which creates
a RUN workflow from the TEMPLATE and starts the chaining engine:

```bash
curl -s -X PUT "$API/api/exercises/$EXERCISE_ID/status" \
  -H "$AUTH" -H "$CT" \
  -d '{"exercise_status": "RUNNING"}' | json "print('Status:', d['exercise_status'])"
```

No need to set `exercise_start_date` first -- the status change handles it
(sets start to the next full minute).

### 5.6 Monitor execution

```bash
while true; do
  RUNTIME=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT s.step_status FROM steps s
    WHERE s.step_workflow_id IN (
      SELECT workflow_id FROM workflows
      WHERE workflow_simulation_id = '$EXERCISE_ID' AND workflow_status = 'RUN'
    )
    ORDER BY s.step_created_at;
  ")
  END_COUNT=$(echo "$RUNTIME" | grep -c 'END' 2>/dev/null || echo 0)
  RUN_COUNT=$(echo "$RUNTIME" | grep -c '^RUN$' 2>/dev/null || echo 0)
  READY_COUNT=$(echo "$RUNTIME" | grep -c 'READY' 2>/dev/null || echo 0)
  echo "[$(date +%H:%M:%S)] END=$END_COUNT RUN=$RUN_COUNT READY=$READY_COUNT"

  WF=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT workflow_status FROM workflows
    WHERE workflow_simulation_id = '$EXERCISE_ID'
      AND workflow_status IN ('RUN','END')
    ORDER BY workflow_created_at DESC LIMIT 1;
  ")
  [ "$WF" = "END" ] && echo "Workflow finished." && break
  sleep 5
done
```

---

## 6. Cleanup

### Delete an atomic testing

```bash
curl -s -X DELETE "$API/api/atomic-testings/$AT_ID" -H "$AUTH"
```

### Delete an exercise

```bash
curl -s -X DELETE "$API/api/exercises/$EXERCISE_ID" -H "$AUTH"
```

### Delete a scenario (and its exercises/workflow/steps)

```bash
curl -s -X DELETE "$API/api/scenarios/$SCENARIO_ID" -H "$AUTH"
```

### Cancel a running exercise

```bash
curl -s -X PUT "$API/api/exercises/$EXERCISE_ID/status" \
  -H "$AUTH" -H "$CT" \
  -d '{"exercise_status": "CANCELED"}' | json "print('Status:', d['exercise_status'])"
```

---

## 7. Cheat Sheet

| Operation | Method | Endpoint |
|---|---|---|
| List injectors | GET | `/api/injectors` |
| List assets | GET | `/api/assets/endpoints` |
| Create atomic testing | POST | `/api/atomic-testings` |
| Launch atomic testing | POST | `/api/atomic-testings/{id}/launch` |
| Relaunch atomic testing | POST | `/api/atomic-testings/{id}/relaunch` |
| Delete atomic testing | DELETE | `/api/atomic-testings/{id}` |
| Create scenario | POST | `/api/scenarios` |
| Add inject to scenario | POST | `/api/scenarios/{id}/injects` |
| List scenario injects | GET | `/api/scenarios/{id}/injects` |
| Add step to workflow | POST | `/api/tenants/{tenant}/steps` |
| Add condition | POST | `/api/tenants/{tenant}/conditions` |
| Launch scenario (any type) | POST | `/api/scenarios/{id}/exercise/running` |
| Create exercise | POST | `/api/exercises` |
| Add inject to exercise | POST | `/api/exercises/{id}/injects` |
| Update exercise | PUT | `/api/exercises/{id}` |
| Change exercise status | PUT | `/api/exercises/{id}/status` |
| Delete exercise | DELETE | `/api/exercises/{id}` |
| Delete scenario | DELETE | `/api/scenarios/{id}` |
| Reception callback | POST | `/api/injects/execution/reception/{id}` |
| Complete callback | POST | `/api/injects/execution/callback/{id}` |
