#!/bin/bash
# Cookbook Validation Script
#
# Tests execution patterns documented in 05-api-cookbook.md.
#
# Usage:
#   ./validate-cookbook.sh [options]
#
# Options:
#   --all           Run all 5 tests (default if no test selected)
#   --atomic        TEST 1: Atomic testings (5 Sliver contracts)
#   --chain-scen    TEST 2: Chaining scenario (CMD -> PSH)
#   --tb-scen       TEST 3: Time-based scenario (2 injects)
#   --tb-ex         TEST 4: Time-based exercise (direct)
#   --chain-ex      TEST 5: Chaining exercise (direct)
#   --no-cleanup    Skip cleanup -- keep created data in OpenAEV
#   --cleanup-only  Only run cleanup for IDs from a previous run
#
# Examples:
#   ./validate-cookbook.sh --all --no-cleanup
#   ./validate-cookbook.sh --atomic --chain-ex
#   ./validate-cookbook.sh --tb-scen --no-cleanup
#
# Prerequisites:
#   - OpenAEV backend running on localhost:8080
#   - Sliver connector registered and listening on RabbitMQ
#   - Active Sliver implant session matching the ASSET hostname
#   - Payload files at PAYLOADS path (for ASM/SLD/SHC contracts)
#
# Last validated: 2026-11-24

set -euo pipefail

API="http://localhost:8080"
TOKEN="a1861a17-b523-4e2c-bedb-d2b7cd3da2fb"
AUTH="Authorization: Bearer $TOKEN"
CT="Content-Type: application/json"
TENANT="2cffad3a-0001-4078-b0e2-ef74274022c3"
ASSET="534facf7-0f36-41cb-8ef8-746dbf9e7485"

PAYLOADS="/home/ubuntu/purple-lab/openaev/testlab-ael/testlab-enterprise/q4-prevention-plan/resources/payloads/execution/reflective-code-loading/discovery-loading-target"

# --- Parse options ---
RUN_ATOMIC=false
RUN_CHAIN_SCEN=false
RUN_TB_SCEN=false
RUN_TB_EX=false
RUN_CHAIN_EX=false
DO_CLEANUP=true
CLEANUP_ONLY=false

if [[ $# -eq 0 ]]; then
  RUN_ATOMIC=true; RUN_CHAIN_SCEN=true; RUN_TB_SCEN=true; RUN_TB_EX=true; RUN_CHAIN_EX=true
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --all)        RUN_ATOMIC=true; RUN_CHAIN_SCEN=true; RUN_TB_SCEN=true; RUN_TB_EX=true; RUN_CHAIN_EX=true ;;
    --atomic)     RUN_ATOMIC=true ;;
    --chain-scen) RUN_CHAIN_SCEN=true ;;
    --tb-scen)    RUN_TB_SCEN=true ;;
    --tb-ex)      RUN_TB_EX=true ;;
    --chain-ex)   RUN_CHAIN_EX=true ;;
    --no-cleanup) DO_CLEANUP=false ;;
    --cleanup-only) CLEANUP_ONLY=true ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
  shift
done

json() { python3 -c "import json,sys; d=json.load(sys.stdin); $1"; }

AT_IDS=()
SCENARIO_IDS=()
EXERCISE_IDS=()

cleanup() {
  echo ""
  echo "========================================"
  echo "CLEANUP"
  echo "========================================"
  for eid in "${EXERCISE_IDS[@]}"; do
    echo "  Cancel+Delete exercise $eid"
    curl -s -X PUT "$API/api/exercises/$eid/status" -H "$AUTH" -H "$CT" \
      -d '{"exercise_status": "CANCELED"}' > /dev/null 2>&1 || true
    curl -s -X DELETE "$API/api/exercises/$eid" -H "$AUTH" > /dev/null 2>&1 || true
  done
  for sid in "${SCENARIO_IDS[@]}"; do
    echo "  Delete scenario $sid"
    curl -s -X DELETE "$API/api/scenarios/$sid" -H "$AUTH" > /dev/null 2>&1 || true
  done
  for iid in "${AT_IDS[@]}"; do
    echo "  Delete atomic testing $iid"
    curl -s -X DELETE "$API/api/atomic-testings/$iid" -H "$AUTH" > /dev/null 2>&1 || true
  done
  echo "Cleanup done."
}

# --- Cleanup-only mode ---
if [[ "$CLEANUP_ONLY" == true ]]; then
  echo "Paste exercise IDs (one per line, empty line to end):"
  while IFS= read -r line; do
    [[ -z "$line" ]] && break
    EXERCISE_IDS+=("$line")
  done
  echo "Paste scenario IDs (one per line, empty line to end):"
  while IFS= read -r line; do
    [[ -z "$line" ]] && break
    SCENARIO_IDS+=("$line")
  done
  echo "Paste atomic testing IDs (one per line, empty line to end):"
  while IFS= read -r line; do
    [[ -z "$line" ]] && break
    AT_IDS+=("$line")
  done
  cleanup
  exit 0
fi

echo "========================================"
echo "COOKBOOK VALIDATION - $(date)"
echo "========================================"
echo "  Tests: atomic=$RUN_ATOMIC chain-scen=$RUN_CHAIN_SCEN tb-scen=$RUN_TB_SCEN tb-ex=$RUN_TB_EX chain-ex=$RUN_CHAIN_EX"
echo "  Cleanup: $DO_CLEANUP"

# ========================================
# TEST 1: Atomic Testings (5 contracts)
# ========================================
if [[ "$RUN_ATOMIC" == true ]]; then
  echo ""
  echo "========================================"
  echo "TEST 1: Atomic Testings (5 contracts)"
  echo "========================================"

  echo ""
  echo "--- 1a. CMD (openaev_sliver_execute_cmd) ---"
  RESP=$(curl -s -X POST "$API/api/atomic-testings" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"inject_title\": \"Validate-CMD\",
      \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
      \"inject_content\": {\"command\": \"whoami\", \"arguments\": \"\"},
      \"inject_assets\": [\"$ASSET\"],
      \"inject_all_teams\": false
    }")
  CMD_ID=$(echo "$RESP" | json "print(d['inject_id'])")
  AT_IDS+=("$CMD_ID")
  echo "  Created: $CMD_ID"
  curl -s -X POST "$API/api/atomic-testings/$CMD_ID/launch" -H "$AUTH" -H "$CT" > /dev/null
  echo "  Launched."

  echo ""
  echo "--- 1b. PSH (openaev_sliver_execute_psh) ---"
  RESP=$(curl -s -X POST "$API/api/atomic-testings" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"inject_title\": \"Validate-PSH\",
      \"inject_injector_contract\": \"openaev_sliver_execute_psh\",
      \"inject_content\": {\"script\": \"Get-Process | Select-Object -First 5\"},
      \"inject_assets\": [\"$ASSET\"],
      \"inject_all_teams\": false
    }")
  PSH_ID=$(echo "$RESP" | json "print(d['inject_id'])")
  AT_IDS+=("$PSH_ID")
  echo "  Created: $PSH_ID"
  curl -s -X POST "$API/api/atomic-testings/$PSH_ID/launch" -H "$AUTH" -H "$CT" > /dev/null
  echo "  Launched."

  echo ""
  echo "--- 1c. ASM (openaev_sliver_execute_assembly) ---"
  RESP=$(curl -s -X POST "$API/api/atomic-testings" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"inject_title\": \"Validate-ASM\",
      \"inject_injector_contract\": \"openaev_sliver_execute_assembly\",
      \"inject_content\": {\"file_path\": \"$PAYLOADS/WNetHelper-default.exe\", \"arguments\": \"\", \"process\": \"\"},
      \"inject_assets\": [\"$ASSET\"],
      \"inject_all_teams\": false
    }")
  ASM_ID=$(echo "$RESP" | json "print(d['inject_id'])")
  AT_IDS+=("$ASM_ID")
  echo "  Created: $ASM_ID"
  curl -s -X POST "$API/api/atomic-testings/$ASM_ID/launch" -H "$AUTH" -H "$CT" > /dev/null
  echo "  Launched."

  echo ""
  echo "--- 1d. SLD (openaev_sliver_sideload) ---"
  RESP=$(curl -s -X POST "$API/api/atomic-testings" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"inject_title\": \"Validate-SLD\",
      \"inject_injector_contract\": \"openaev_sliver_sideload\",
      \"inject_content\": {\"file_path\": \"$PAYLOADS/wnet-discovery.dll\", \"entry_point\": \"VoidFunc\", \"arguments\": \"\", \"process\": \"\"},
      \"inject_assets\": [\"$ASSET\"],
      \"inject_all_teams\": false
    }")
  SLD_ID=$(echo "$RESP" | json "print(d['inject_id'])")
  AT_IDS+=("$SLD_ID")
  echo "  Created: $SLD_ID"
  curl -s -X POST "$API/api/atomic-testings/$SLD_ID/launch" -H "$AUTH" -H "$CT" > /dev/null
  echo "  Launched."

  echo ""
  echo "--- 1e. SHC (openaev_sliver_shellcode) ---"
  RESP=$(curl -s -X POST "$API/api/atomic-testings" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"inject_title\": \"Validate-SHC\",
      \"inject_injector_contract\": \"openaev_sliver_shellcode\",
      \"inject_content\": {\"file_path\": \"$PAYLOADS/WNetHelper-default.exe\", \"pid\": 0, \"rwx_pages\": false},
      \"inject_assets\": [\"$ASSET\"],
      \"inject_all_teams\": false
    }")
  SHC_ID=$(echo "$RESP" | json "print(d['inject_id'])")
  AT_IDS+=("$SHC_ID")
  echo "  Created: $SHC_ID"
  curl -s -X POST "$API/api/atomic-testings/$SHC_ID/launch" -H "$AUTH" -H "$CT" > /dev/null
  echo "  Launched."

  echo ""
  echo "Waiting 30s for all 5 atomic testings..."
  sleep 30

  echo ""
  echo "--- Atomic Testing Results ---"
  for id_name in "CMD:$CMD_ID" "PSH:$PSH_ID" "ASM:$ASM_ID" "SLD:$SLD_ID" "SHC:$SHC_ID"; do
    name="${id_name%%:*}"
    id="${id_name#*:}"
    STATUS=$(curl -s "$API/api/atomic-testings/$id" -H "$AUTH" | json "
st = d.get('inject_status')
if isinstance(st, dict):
    print(st.get('status_name','?'))
elif isinstance(st, str):
    print(st)
else:
    print('UNKNOWN')
" 2>/dev/null || echo "ERROR")
    echo "  $name: $STATUS"
  done
fi

# ========================================
# TEST 2: Chaining Scenario (CMD -> PSH)
# ========================================
if [[ "$RUN_CHAIN_SCEN" == true ]]; then
  echo ""
  echo "========================================"
  echo "TEST 2: Chaining Scenario (CMD -> PSH)"
  echo "========================================"

  SCENARIO=$(curl -s -X POST "$API/api/scenarios" \
    -H "$AUTH" -H "$CT" \
    -d '{
      "scenario_name": "Validate-Chain-Scenario",
      "scenario_description": "Cookbook validation",
      "scenario_is_chaining": true
    }')
  SCENARIO_ID=$(echo "$SCENARIO" | json "print(d['scenario_id'])")
  SCENARIO_IDS+=("$SCENARIO_ID")
  echo "  Scenario: $SCENARIO_ID"

  WORKFLOW_ID=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT workflow_id FROM workflows
    WHERE workflow_scenario_id = '$SCENARIO_ID' AND workflow_status = 'TEMPLATE' LIMIT 1;
  ")
  echo "  Workflow: $WORKFLOW_ID"

  STEP1=$(curl -s -X POST "$API/api/tenants/$TENANT/steps" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"step_workflow_id\": \"$WORKFLOW_ID\",
      \"step_action\": \"INJECT_EXECUTION\",
      \"step_data_step\": {
        \"type\": \"inject\",
        \"inject_title\": \"Chain-S1-CMD\",
        \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
        \"inject_content\": {\"command\": \"hostname\", \"arguments\": \"\", \"expectations\": []},
        \"inject_assets\": [\"$ASSET\"],
        \"inject_depends_duration\": 0,
        \"inject_all_teams\": false,
        \"inject_enabled\": true
      }
    }")
  STEP1_ID=$(echo "$STEP1" | json "print(d['step_id'])")
  echo "  Step 1 (CMD hostname): $STEP1_ID"

  STEP2=$(curl -s -X POST "$API/api/tenants/$TENANT/steps" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"step_workflow_id\": \"$WORKFLOW_ID\",
      \"step_action\": \"INJECT_EXECUTION\",
      \"step_data_step\": {
        \"type\": \"inject\",
        \"inject_title\": \"Chain-S2-PSH\",
        \"inject_injector_contract\": \"openaev_sliver_execute_psh\",
        \"inject_content\": {\"script\": \"Get-Date\", \"expectations\": []},
        \"inject_assets\": [\"$ASSET\"],
        \"inject_depends_duration\": 0,
        \"inject_all_teams\": false,
        \"inject_enabled\": true
      }
    }")
  STEP2_ID=$(echo "$STEP2" | json "print(d['step_id'])")
  echo "  Step 2 (PSH Get-Date): $STEP2_ID"

  curl -s -X POST "$API/api/tenants/$TENANT/conditions" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"event_name\": \"S2 waits S1\",
      \"event_workflow_id\": \"$WORKFLOW_ID\",
      \"event_step_ids\": [\"$STEP2_ID\"],
      \"event_conditions\": [
        {\"condition_temporary_id\": \"r1\", \"condition_type\": \"AND\"},
        {\"condition_temporary_id\": \"d1\", \"condition_temporary_id_condition_parent\": \"r1\", \"condition_type\": \"DEPEND_ON\", \"condition_value\": \"$STEP1_ID\"}
      ]
    }" > /dev/null
  echo "  DEPEND_ON: Step2 -> Step1"

  EXERCISE=$(curl -s -X POST "$API/api/scenarios/$SCENARIO_ID/exercise/running" \
    -H "$AUTH" -H "$CT")
  EX_ID=$(echo "$EXERCISE" | json "print(d['exercise_id'])")
  EXERCISE_IDS+=("$EX_ID")
  echo "  Exercise: $EX_ID"
  echo "  Waiting 45s..."
  sleep 45

  WF_STATUS=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT workflow_status FROM workflows
    WHERE workflow_simulation_id = '$EX_ID' AND workflow_status IN ('RUN','END')
    ORDER BY workflow_created_at DESC LIMIT 1;
  ")
  STEPS=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT s.step_status FROM steps s
    WHERE s.step_workflow_id IN (
      SELECT workflow_id FROM workflows WHERE workflow_simulation_id = '$EX_ID' AND workflow_status IN ('RUN','END')
    ) ORDER BY s.step_created_at;
  " | tr '\n' ' ')
  echo "  Result -> Workflow: $WF_STATUS | Steps: $STEPS"
fi

# ========================================
# TEST 3: Time-Based Scenario (2 injects)
# ========================================
if [[ "$RUN_TB_SCEN" == true ]]; then
  echo ""
  echo "========================================"
  echo "TEST 3: Time-Based Scenario (2 injects)"
  echo "========================================"

  SCENARIO=$(curl -s -X POST "$API/api/scenarios" \
    -H "$AUTH" -H "$CT" \
    -d '{
      "scenario_name": "Validate-TimeBased-Scenario",
      "scenario_description": "Cookbook validation"
    }')
  SCENARIO_ID=$(echo "$SCENARIO" | json "print(d['scenario_id'])")
  SCENARIO_IDS+=("$SCENARIO_ID")
  echo "  Scenario: $SCENARIO_ID"

  curl -s -X POST "$API/api/scenarios/$SCENARIO_ID/injects" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"inject_title\": \"TB-S-CMD-0s\",
      \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
      \"inject_content\": {\"command\": \"whoami\", \"arguments\": \"\", \"expectations\": []},
      \"inject_assets\": [\"$ASSET\"],
      \"inject_depends_duration\": 0,
      \"inject_all_teams\": false,
      \"inject_enabled\": true
    }" > /dev/null
  echo "  Inject 1 (CMD at 0s)"

  curl -s -X POST "$API/api/scenarios/$SCENARIO_ID/injects" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"inject_title\": \"TB-S-PSH-60s\",
      \"inject_injector_contract\": \"openaev_sliver_execute_psh\",
      \"inject_content\": {\"script\": \"Get-Date\", \"expectations\": []},
      \"inject_assets\": [\"$ASSET\"],
      \"inject_depends_duration\": 60,
      \"inject_all_teams\": false,
      \"inject_enabled\": true
    }" > /dev/null
  echo "  Inject 2 (PSH at 60s)"

  EXERCISE=$(curl -s -X POST "$API/api/scenarios/$SCENARIO_ID/exercise/running" \
    -H "$AUTH" -H "$CT")
  EX_ID=$(echo "$EXERCISE" | json "print(d['exercise_id'])")
  EXERCISE_IDS+=("$EX_ID")
  echo "  Exercise: $EX_ID"
  echo "  Checking inject 1 after 20s..."
  sleep 20

  curl -s "$API/api/exercises/$EX_ID/injects" -H "$AUTH" | json "
for i in d:
    st = i.get('inject_status', {})
    name = st.get('status_name','?') if isinstance(st, dict) else str(st)
    print('  ', i.get('inject_title','?'), '->', name)
"
fi

# ========================================
# TEST 4: Time-Based Exercise (direct)
# ========================================
if [[ "$RUN_TB_EX" == true ]]; then
  echo ""
  echo "========================================"
  echo "TEST 4: Time-Based Exercise (direct)"
  echo "========================================"

  START_DATE=$(date -u -d "+2 minutes" +%Y-%m-%dT%H:%M:%S.000Z)
  EXERCISE=$(curl -s -X POST "$API/api/exercises" \
    -H "$AUTH" -H "$CT" \
    -d "{\"exercise_name\": \"Validate-TimeBased-Exercise\", \"exercise_start_date\": \"$START_DATE\"}")
  EX_ID=$(echo "$EXERCISE" | json "print(d['exercise_id'])")
  EXERCISE_IDS+=("$EX_ID")
  echo "  Exercise: $EX_ID"

  curl -s -X POST "$API/api/exercises/$EX_ID/injects" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"inject_title\": \"TB-E-CMD-0s\",
      \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
      \"inject_content\": {\"command\": \"ipconfig\", \"arguments\": \"\", \"expectations\": []},
      \"inject_assets\": [\"$ASSET\"],
      \"inject_depends_duration\": 0,
      \"inject_all_teams\": false,
      \"inject_enabled\": true
    }" > /dev/null
  echo "  Inject added (CMD ipconfig at 0s)"

  NOW=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
  curl -s -X PUT "$API/api/exercises/$EX_ID" \
    -H "$AUTH" -H "$CT" \
    -d "{\"exercise_name\": \"Validate-TimeBased-Exercise\", \"exercise_start_date\": \"$NOW\"}" > /dev/null

  STATUS=$(curl -s -X PUT "$API/api/exercises/$EX_ID/status" \
    -H "$AUTH" -H "$CT" \
    -d '{"exercise_status": "RUNNING"}' | json "print(d.get('exercise_status', 'ERROR'))")
  echo "  Status: $STATUS"
  echo "  Waiting 20s..."
  sleep 20

  curl -s "$API/api/exercises/$EX_ID/injects" -H "$AUTH" | json "
for i in d:
    st = i.get('inject_status', {})
    name = st.get('status_name','?') if isinstance(st, dict) else str(st)
    print('  ', i.get('inject_title','?'), '->', name)
"
fi

# ========================================
# TEST 5: Chaining Exercise (direct)
# ========================================
if [[ "$RUN_CHAIN_EX" == true ]]; then
  echo ""
  echo "========================================"
  echo "TEST 5: Chaining Exercise (CMD -> PSH)"
  echo "========================================"

  EXERCISE=$(curl -s -X POST "$API/api/exercises" \
    -H "$AUTH" -H "$CT" \
    -d '{"exercise_name": "Validate-Chain-Exercise", "exercise_is_chaining": true}')
  EX_ID=$(echo "$EXERCISE" | json "print(d['exercise_id'])")
  EXERCISE_IDS+=("$EX_ID")
  echo "  Exercise: $EX_ID"

  WORKFLOW_ID=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT workflow_id FROM workflows
    WHERE workflow_simulation_id = '$EX_ID' AND workflow_status = 'TEMPLATE' LIMIT 1;
  ")
  echo "  Workflow: $WORKFLOW_ID"

  STEP1=$(curl -s -X POST "$API/api/tenants/$TENANT/steps" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"step_workflow_id\": \"$WORKFLOW_ID\",
      \"step_action\": \"INJECT_EXECUTION\",
      \"step_data_step\": {
        \"type\": \"inject\",
        \"inject_title\": \"ChainEx-S1-CMD\",
        \"inject_injector_contract\": \"openaev_sliver_execute_cmd\",
        \"inject_content\": {\"command\": \"whoami\", \"arguments\": \"\", \"expectations\": []},
        \"inject_assets\": [\"$ASSET\"],
        \"inject_depends_duration\": 0,
        \"inject_all_teams\": false,
        \"inject_enabled\": true
      }
    }")
  STEP1_ID=$(echo "$STEP1" | json "print(d['step_id'])")
  echo "  Step 1 (CMD whoami): $STEP1_ID"

  STEP2=$(curl -s -X POST "$API/api/tenants/$TENANT/steps" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"step_workflow_id\": \"$WORKFLOW_ID\",
      \"step_action\": \"INJECT_EXECUTION\",
      \"step_data_step\": {
        \"type\": \"inject\",
        \"inject_title\": \"ChainEx-S2-PSH\",
        \"inject_injector_contract\": \"openaev_sliver_execute_psh\",
        \"inject_content\": {\"script\": \"Get-Process | Select-Object -First 3\", \"expectations\": []},
        \"inject_assets\": [\"$ASSET\"],
        \"inject_depends_duration\": 0,
        \"inject_all_teams\": false,
        \"inject_enabled\": true
      }
    }")
  STEP2_ID=$(echo "$STEP2" | json "print(d['step_id'])")
  echo "  Step 2 (PSH Get-Process): $STEP2_ID"

  curl -s -X POST "$API/api/tenants/$TENANT/conditions" \
    -H "$AUTH" -H "$CT" \
    -d "{
      \"event_name\": \"S2 waits S1\",
      \"event_workflow_id\": \"$WORKFLOW_ID\",
      \"event_step_ids\": [\"$STEP2_ID\"],
      \"event_conditions\": [
        {\"condition_temporary_id\": \"r1\", \"condition_type\": \"AND\"},
        {\"condition_temporary_id\": \"d1\", \"condition_temporary_id_condition_parent\": \"r1\", \"condition_type\": \"DEPEND_ON\", \"condition_value\": \"$STEP1_ID\"}
      ]
    }" > /dev/null
  echo "  DEPEND_ON: Step2 -> Step1"

  STATUS=$(curl -s -X PUT "$API/api/exercises/$EX_ID/status" \
    -H "$AUTH" -H "$CT" \
    -d '{"exercise_status": "RUNNING"}' | json "print(d.get('exercise_status', 'ERROR'))")
  echo "  Status: $STATUS"
  echo "  Waiting 45s..."
  sleep 45

  WF_STATUS=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT workflow_status FROM workflows
    WHERE workflow_simulation_id = '$EX_ID' AND workflow_status IN ('RUN','END')
    ORDER BY workflow_created_at DESC LIMIT 1;
  ")
  STEPS=$(docker exec openaev-dev-pgsql psql -U openaev -d openaev -t -A -c "
    SELECT s.step_status FROM steps s
    WHERE s.step_workflow_id IN (
      SELECT workflow_id FROM workflows WHERE workflow_simulation_id = '$EX_ID' AND workflow_status IN ('RUN','END')
    ) ORDER BY s.step_created_at;
  " | tr '\n' ' ')
  echo "  Result -> Workflow: $WF_STATUS | Steps: $STEPS"
fi

# ========================================
# SUMMARY
# ========================================
echo ""
echo "========================================"
echo "SUMMARY"
echo "========================================"
[[ "$RUN_ATOMIC" == true ]]     && echo "  TEST 1 - Atomic testings: CMD, PSH, ASM, SLD, SHC"
[[ "$RUN_CHAIN_SCEN" == true ]] && echo "  TEST 2 - Chaining scenario: CMD -> PSH"
[[ "$RUN_TB_SCEN" == true ]]    && echo "  TEST 3 - Time-based scenario: CMD(0s), PSH(60s)"
[[ "$RUN_TB_EX" == true ]]      && echo "  TEST 4 - Time-based exercise: CMD(0s)"
[[ "$RUN_CHAIN_EX" == true ]]   && echo "  TEST 5 - Chaining exercise: CMD -> PSH"

if [[ ${#AT_IDS[@]} -gt 0 || ${#SCENARIO_IDS[@]} -gt 0 || ${#EXERCISE_IDS[@]} -gt 0 ]]; then
  echo ""
  echo "--- Created IDs ---"
  for iid in "${AT_IDS[@]}"; do echo "  atomic-testing: $iid"; done
  for sid in "${SCENARIO_IDS[@]}"; do echo "  scenario: $sid"; done
  for eid in "${EXERCISE_IDS[@]}"; do echo "  exercise: $eid"; done
fi

if [[ "$DO_CLEANUP" == true ]]; then
  cleanup
else
  echo ""
  echo "  [--no-cleanup] Data kept. Use --cleanup-only to remove later."
fi

echo ""
echo "Validation complete."
