# Test Report

> Chaining engine + Sliver connector end-to-end verification.
>
> Date: 2026-11-24
> Backend: OpenAEV dev (patched ConditionService.java)
> Connector: sliver-connector v1 (Go)
> Sliver: server on 192.168.56.1, implant session `dff0f858` on Vivobook (Windows)

---

## Context

OpenAEV's chaining engine (`exercise_is_chaining=true`) orchestrates step execution using
DEPEND_ON conditions. Each step waits for its predecessor to finish (END status) before
the engine creates a READY runtime step.

Two bugs in `ConditionService.java` prevented DEPEND_ON from working:

- **Bug A**: `checkCondition` depend-on pass only checked top-level conditions linked to the step
  via `conditions_steps`. The conditions API wraps every DEPEND_ON inside an AND root, so only the
  AND root is linked to the step. The DEPEND_ON child was never found -- all steps passed the
  depend-on gate immediately (ran simultaneously).

- **Bug B**: The AND root entered the filter pass (since `isFilterCondition()` returns true for AND).
  It recursed into the DEPEND_ON child, treated it as a filter leaf with no keyTypes/key,
  `resolveAllFilterValues()` returned empty, `anyMatch()` on empty stream returned false -- step
  permanently blocked.

Both bugs are fixed in `ConditionService.java`.

---

## Patches Applied

### Fix 1: Recursive DEPEND_ON collection in `checkCondition`

```java
// Before (broken): only top-level conditions checked for DEPEND_ON
List<Condition> dependOnConditions =
    conditionTemplate.stream().filter(c -> conditionUtils.isDependOnCondition(c)).toList();

// After (fixed): recursively extract DEPEND_ON from condition tree
List<Condition> dependOnConditions =
    conditionTemplate.stream().flatMap(c -> collectDependOnConditions(c).stream()).toList();
```

New helper method:

```java
private List<Condition> collectDependOnConditions(Condition condition) {
    if (conditionUtils.isDependOnCondition(condition)) {
        return List.of(condition);
    }
    if (condition.getConditionChildren() != null) {
        return condition.getConditionChildren().stream()
            .flatMap(child -> collectDependOnConditions(child).stream())
            .toList();
    }
    return List.of();
}
```

### Fix 2: DEPEND_ON passthrough in `isFilterTreeSatisfied`

```java
// Added at the top of isFilterTreeSatisfied():
if (condition.getType() == ConditionType.DEPEND_ON) {
    return true;
}
```

---

## Test v3: Mixed Contracts (partial)

- Exercise: `0d52a904-ccb5-43ec-9c9f-d1a917874b68`
- 5 steps: CMD, PSH, ASM, SLD, SHC (different contracts)
- Result: Step 1 (CMD) completed successfully. Step 2 (PSH) was unlocked correctly but
  stalled because the inject content used `{"command": "..."}` instead of `{"script": "..."}`.
  The connector silently failed to execute and didn't call back.
- Chaining validation: PASSED (sequential unlocking confirmed in logs)
- Execution: PARTIAL (content format mismatch on steps 2-5)

Backend logs confirmed DEPEND_ON evaluation working:

```
[Chaining] DEPEND_ON not satisfied: step template baec45ba has not been executed...
[Chaining] PUBLISH STEP READY : 24c14f7a   (only step 1 created)
...
[Chaining] PUBLISH STEP UPDATE : 24c14f7a  (step 1 completed)
[Chaining] PUBLISH STEP READY : f0362973   (step 2 unlocked after step 1 ended)
```

---

## Test v4: All CMD Contracts (full chain)

- Exercise: `8b54a881-7ec8-4c24-96f8-8cd1120e0be0`
- 5 steps, all using `openaev_sliver_execute_cmd` with different Windows commands:
  `whoami`, `hostname`, `ipconfig`, `net user`, `tasklist`
- 4 DEPEND_ON conditions: step2->step1, step3->step2, step4->step3, step5->step4
- Result: ALL 5 STEPS COMPLETED SEQUENTIALLY

### Execution Timeline

| Time     | Event |
|----------|-------|
| 14:25:54 | Step 1 created as READY (no DEPEND_ON) |
| 14:25:55 | Step 1 -> RUN (connector dispatches `whoami` to Sliver) |
| 14:25:57 | Connector: success, exit_code=0, pid=varies |
| 14:26:08 | Step 1 -> END, Step 2 created as READY (DEPEND_ON satisfied) |
| 14:26:22 | Step 2 -> RUN (connector dispatches `hostname`) |
| 14:26:27 | Step 2 -> END, Step 3 -> READY |
| 14:26:39 | Step 3 -> RUN (connector dispatches `ipconfig`) |
| 14:26:50 | Step 3 -> END, Step 4 -> READY |
| 14:27:01 | Step 4 -> RUN (connector dispatches `net user`) |
| 14:27:12 | Step 4 -> END, Step 5 -> READY |
| 14:27:18 | Step 5 -> RUN (connector dispatches `tasklist`) |
| 14:27:29 | Step 5 -> END, Workflow -> END |

Total chain execution: ~95 seconds for 5 steps (each ~20s: Sliver RPC + callback round-trip).

### Final Database State

```
Workflow: END (00cdbe19-a28f-4ac7-968a-3a1ea968dc44)
Steps: 5 runtime steps, all END
  2641e83e -> template 881170ff (CMD1-whoami)
  d7dcd02d -> template 3ef0f9fb (CMD2-hostname)
  b50b2247 -> template d213c890 (CMD3-ipconfig)
  784ef3d5 -> template 2a0cfe39 (CMD4-netuser)
  7c0abf38 -> template ed3989ef (CMD5-tasklist)
```

### Connector Log

All 5 injects received via RabbitMQ, dispatched to Sliver session `dff0f858` on Vivobook,
all returned `success=true` with valid PIDs.

---

## Test v5: Mixed Contracts via Scenario Launch (full chain)

- Scenario: `60e3a5b0-443e-47f6-bd83-8aa8f69a6b2f` ("T1059+T1620 Sliver Execution Chain")
- Exercise: `51c22bb5-a184-43c5-957d-b34a5a211225` (created via `POST /api/scenarios/{id}/exercise/running`)
- 5 steps using 5 different Sliver contracts, 4 DEPEND_ON conditions
- Result: ALL 5 STEPS COMPLETED SEQUENTIALLY

### Launch method

Previous tests created exercises manually with `POST /api/exercises` and added steps directly to
the exercise workflow. This does not copy steps from a scenario.

The correct endpoint is `POST /api/scenarios/{scenarioId}/exercise/running` which calls
`createRunningExerciseFromScenario`. This:
1. Creates a simulation (exercise) from the scenario via `scenarioToExerciseService.toExercise()`
2. Copies the scenario's workflow TEMPLATE to the simulation via `copyWorkflowTemplateToSimulation()`
3. Copies all step templates via `stepService.copyStepTemplate()`
4. Creates a RUN workflow from the simulation TEMPLATE and starts it

### Steps and Contracts

| Step | Contract | Payload | MITRE |
|------|----------|---------|-------|
| 1 | `openaev_sliver_execute_cmd` | `whoami /all` | T1059.003 |
| 2 | `openaev_sliver_execute_psh` | `Get-Process \| Select-Object -First 10` | T1059.001 |
| 3 | `openaev_sliver_execute_assembly` | `WNetHelper-default.exe` (20992 bytes, CLR hosting) | T1620.V2 |
| 4 | `openaev_sliver_sideload` | `wnet-discovery.dll` (107520 bytes, entry: VoidFunc) | T1620.V4 |
| 5 | `openaev_sliver_shellcode` | `WNetHelper-default.exe` -> Donut -> 40564 bytes shellcode | T1620.V1 |

### Execution Timeline

| Time     | Event |
|----------|-------|
| 14:50:20 | Step 1 created as READY, then RUN |
| 14:50:29 | Connector: CMD `whoami` -> success, exit_code=0, pid=21596 |
| 14:50:38 | Step 1 -> END, Step 2 -> READY |
| 14:50:49 | Connector: PSH `Get-Process` -> success, exit_code=0, pid=26084 |
| 14:50:58 | Step 2 -> END, Step 3 -> READY |
| 14:51:08 | Connector: ASM WNetHelper-default.exe (20992 bytes) -> success |
| 14:51:18 | Step 3 -> END, Step 4 -> READY |
| 14:51:28 | Connector: SLD wnet-discovery.dll (107520 bytes) -> success |
| 14:51:37 | Step 4 -> END, Step 5 -> READY |
| 14:51:48 | Connector: SHC PE->Donut (40564 bytes) -> success |
| 14:52:01 | Step 5 -> END, Workflow -> END |

Total chain execution: ~90 seconds for 5 steps.

### Connector Log Highlights

```
[14:51:08] Loaded assembly WNetHelper-default.exe (20992 bytes)
[14:51:10] ExecuteAssembly result: success=true
[14:51:28] Loaded library wnet-discovery.dll (107520 bytes)
[14:51:29] Sideload result: success=true
[14:51:48] Loaded file WNetHelper-default.exe (20992 bytes)
[14:51:48] PE detected, converting via Donut (isDLL=false, arch=amd64)
[14:51:48] Donut conversion OK, shellcode 40564 bytes
[14:51:48] Shellcode result: success=true
```

---

## Conclusion

The chaining engine DEPEND_ON fix is **verified end-to-end** across two test types:

**Test v4** (CMD-only, manual exercise creation): proved the ConditionService fix works for
sequential step execution.

**Test v5** (mixed contracts, scenario launch): proved the full pipeline works:
1. Scenario with 5 steps (5 different Sliver contracts) and DEPEND_ON chain
2. Launched via `POST /api/scenarios/{id}/exercise/running` -- the proper OpenAEV endpoint
3. Steps copied from scenario to exercise automatically
4. All 5 steps executed sequentially on the Sliver implant (CMD, PSH, ASM, SLD, SHC)
5. File-based contracts (ASM, SLD, SHC) correctly loaded payloads from local filesystem
6. Auto-Donut PE->shellcode conversion worked for the shellcode contract
7. After all steps complete, the workflow transitions to END

The fix is in `ConditionService.java` (two changes) and applies to any chaining workflow
using DEPEND_ON step dependencies created through the conditions API.

### API pitfall resolved

Creating an exercise with `POST /api/exercises` + `exercise_scenario` does NOT copy
the scenario's workflow steps. The correct way to launch a chaining scenario is:
```
POST /api/scenarios/{scenarioId}/exercise/running
```
This creates a RUNNING exercise with all steps and conditions copied from the scenario.
