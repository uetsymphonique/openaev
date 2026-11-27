# Inject Execution Pipeline

> Research document: how injects are scheduled, dispatched, and executed in OpenAEV chain scenarios.
>
> Date: 2026-11-25

---

## Overview

An inject is the atomic unit of execution in OpenAEV -- a single action dispatched to a target
(e.g., run a command on an endpoint). In a chain scenario, injects are wrapped in steps and
orchestrated by the chaining engine. This document traces the complete lifecycle of an inject
from step creation through execution and result processing.

---

## ActionStep Interface (Strategy Pattern)

The chaining engine uses a strategy pattern for step execution. The `ActionStep` interface
defines the step lifecycle methods:

- `create()` -- create the step template from configuration data
- `run()` -- execute the step (dispatch the inject)
- `update()` -- process execution results (callbacks, traces)
- `end()` -- finalize the step (check terminal conditions)

Currently only one implementation exists: `InjectExecutionStep`.

---

## InjectExecutionStep (1732 lines)

File: `openaev-api/src/main/java/io/openaev/api/chaining/InjectExecutionStep.java`

This is the core class that bridges the chaining engine with the inject execution system.

### 4-Stage Lifecycle

```mermaid
flowchart LR
    CREATE["1. CREATE\nCreate step template\nfrom inject data\n- Link conditions\n- Link attack patterns"]
    RUN["2. RUN\nDispatch inject\nBuilt-in: direct\nExternal: RabbitMQ"]
    UPDATE["3. UPDATE\nReceive callback\n- Parse output\n- Sync state\n- Update attack path"]
    END_STATE["4. END\nExecution done?\nExpectations resolved?\n-> Both: END\n-> Trigger next"]

    CREATE --> RUN --> UPDATE --> END_STATE
```

### create() at line 121

Creates a TEMPLATE step from inject data:
- Builds the step entity with inject reference, target configuration, and content
- Associates conditions (DEPEND_ON, FILTER, MAPPER) with the step
- Links attack patterns and kill chain phases for attack path visualization

### run() at line 208

Dispatches the inject for execution:
1. Creates the inject instance from the step template
2. Resolves targets (assets, teams, asset groups)
3. For **built-in executors**: calls `executor.directExecute()` directly
4. For **external injectors** (like Sliver): sends `ExecutableInjectDTO` via RabbitMQ to the
   injector's dedicated queue (`openaev_injector_{injector_id}`)
5. Calls `AttackPathExecutionIngestionService.onRun()` to record attack path execution nodes

### update() at line 516

Called when execution results arrive (inject status changes via callbacks):
1. Calls `formatExecutionTracesToOutput()` at line 1514 -- converts `ExecutionTrace` list to
   output maps keyed by agent_id, each containing `parsed` and `message` data
2. Calls `processOutputAndStateSync()` at line 575 -- the critical method that feeds parsed
   output into the chaining engine's state system
3. Calls `AttackPathExecutionIngestionService.updateTerminalView()` to update terminal output
   on attack path execution nodes

### end() at line 640

Checks whether the step should transition to END state. Two conditions must be met:
1. **Terminal execution status**: all execution traces have reached a terminal state
   (SUCCESS, ERROR, etc.)
2. **All expectations resolved**: every PREVENTION, DETECTION, and MANUAL expectation linked
   to this inject has a result

Only when both conditions are satisfied does the step move to END, which triggers downstream
DEPEND_ON conditions to re-evaluate.

---

## Output Processing (processOutputAndStateSync)

The bridge between inject execution results and the chaining engine's data flow system.

File: `openaev-api/src/main/java/io/openaev/api/chaining/InjectExecutionStep.java`

### processOutputAndStateSync() at line 575

1. Calls `extractDataFromParsed()` at line 589 -- extracts the `parsed` JSON object from each
   output entry and normalizes into arrays keyed by output name
2. Calls `buildTypeMappingsFromInject()` at line 1709 -- maps the inject's contract output
   definitions (ContractOutputElement) to `ChainingMappedType` objects, associating each output
   key with its ContractOutputType
3. Passes extracted data and type mappings to `workflowStateService.syncState()` -- this writes
   the data into the workflow's global state pool and propagates to local states of downstream
   steps

### formatExecutionTracesToOutput() at line 1514

Converts a list of `ExecutionTrace` entities into structured output maps:
- Groups traces by agent (or uses an agentless key for injector-dispatched executions)
- Each entry contains: agent_id, parsed data (from structuredOutput), raw message text
- The output map structure feeds into both the attack path terminal view and the state sync

### buildTypeMappingsFromInject() at line 1709

Maps the inject's contract output elements to chaining-compatible types:
- Reads `ContractOutputElement` definitions from the inject's injector contract
- Each element has a `key` (output name) and `type` (ContractOutputType)
- Creates `ChainingMappedType` entries: {key, type, isFinding}
- These mappings tell the state sync system what type each output value is, so downstream
  FILTER and MAPPER conditions can match by type

---

## Dispatch for External Injectors

### RabbitMQ Dispatch

```mermaid
sequenceDiagram
    participant CE as Chaining Engine
    participant MQ as RabbitMQ
    participant SC as Sliver Connector

    CE->>MQ: ExecutableInjectDTO\n(inject content, contract, target asset data)
    MQ->>SC: openaev_injector_{injector_id}
    Note over SC: Execute on Sliver
    SC->>MQ: POST /api/injects/execution/callback/{injectId}\nstatus, message, duration
    MQ->>CE: Callback delivered
```

When the chaining engine runs a step linked to an external injector:
1. `InjectExecutionStep.run()` creates the inject and resolves targets
2. The inject is serialized as `ExecutableInjectDTO` (contains inject content, contract info,
   target asset data)
3. The DTO is published to the injector's dedicated RabbitMQ queue:
   `openaev_injector_{injector_id}` (e.g., `openaev_injector_openaev-sliver-connector`)
4. The external injector (Sliver connector) consumes the message, executes the action, and
   calls back with results

### Callback Flow

```mermaid
sequenceDiagram
    participant EI as External Injector\n(Sliver connector)
    participant BE as OpenAEV Backend

    EI->>BE: POST /api/injects/execution/callback/{injectId}\n{status, message, duration}
    Note over BE: Create ExecutionTrace
    Note over BE: @WorkflowUpdateEvent triggers event
    Note over BE: StepEventService calls update()
    Note over BE: processOutputAndStateSync()\nfeeds data into state
```

File: `openaev-api/src/main/java/io/openaev/rest/inject/service/InjectExecutionCallbackService.java`

`injectExecutionCallback()` at line 74:
1. Receives callback from external injector via `POST /api/injects/execution/callback/{injectId}`
2. Either queues via `BatchQueueService` (for batch processing) or directly calls
   `handleInjectExecutionCallback`
3. Creates `ExecutionTrace` entries from the callback data
4. Triggers the `@WorkflowUpdateEvent` AOP aspect, which publishes an update event to the
   `workflows-update` RabbitMQ queue
5. The chaining engine's `StepEventService.handleExternalUpdateEvent()` picks up the event
   and calls `InjectExecutionStep.update()`

### InjectExecutionCallback DTO

File: `openaev-model/src/main/java/io/openaev/database/model/InjectExecutionCallback.java`

Fields:
- `id`: callback identifier
- `agentId`: the agent (endpoint) that executed the action
- `injectId`: the inject this callback is for
- `injectExecutionInput`: the execution result data (status, message, duration, identifiers)
- `emissionDate`: when the callback was sent
- `retryCount`: retry tracking

Implements `Queueable` for RabbitMQ batch processing.

---

## Execution Result Building

File: `openaev-api/src/main/java/io/openaev/rest/inject/InjectExecutionResultService.java`

`injectExecutionResultPayload()`: builds the full execution result output:
- Groups execution traces by agent (or agentless key)
- Includes payload command blocks (the commands that were dispatched)
- Structures the output for display in the UI and for processing by the chaining engine

---

## Target Resolution

### InjectHelper.getInjectTeams()

File: `openaev-api/src/main/java/io/openaev/helper/InjectHelper.java`

Resolves team targets for an inject:
- For **exercises/scenarios** with `isAllTeams=true`: returns all exercise teams
- For **exercises/scenarios** with specific teams: returns the inject's linked teams
- For **atomic testing** (no exercise): falls back to the inject's own teams

Lab patch #2 (documented in `documents-purple-lab/sliver-c2-integration/06-patches.md`):
the original code called `inject.getExercise().getTeams()` unconditionally, which threw NPE
for atomic testings where exercise is null. Fixed to null-check exercise first.

---

## Attack Path Integration

```mermaid
graph LR
    A["Recon (nmap)\nPREVENTION: N/A\nDETECTION: Detected"]
    B["Exploit (SMB)\nPREVENTION: Not blocked\nDETECTION: Not detected"]
    C["Exfil (data)\nPREVENTION: N/A\nDETECTION: Detected"]

    A -- Lateral Mov --> B -- Exfiltrate --> C
```

File: `openaev-api/src/main/java/io/openaev/service/attackpath/ingestion/AttackPathExecutionIngestionService.java`

The attack path system records a visual graph of the attack chain's execution.

### onRun() at line 357

Called when a step starts running:
1. Checks that the inject belongs to a simulation (attack path is simulation-scoped)
2. Opens a new tenant-scoped transaction
3. Persists execution remediations (security control snapshots)
4. Creates `AttackPathExecution` rows for each target (asset, agent, team, person)
5. Bumps the graph version and publishes a change event for real-time UI updates

### updateTerminalView() at line 228

Called when execution traces arrive:
- Aggregates execution trace output by endpoint index
- Updates the `terminal_output` field on attack path execution rows
- Provides the raw terminal output visible in the attack path detail view

### updateExpectationByExecutionIndex() at line 262

Called when expectations resolve:
- Updates prevention/detection/vulnerability status columns on execution rows
- `resolveHighestPriorityResult()` at line 309 determines overall result
- Priority: BLOCKED > DETECTED > PARTIAL > NOT_DETECTED > PENDING

### AttackPathExecution Entity

File: `openaev-model/src/main/java/io/openaev/database/model/attackpath/AttackPathExecution.java`

Key fields:
- `simulationId`, `stepId`, `stepTemplateId`: chain context
- `contractExternalId`: the injector contract used
- `sourceKind` (INJECTOR or AGENT), `sourceAssetId`, `sourceHostname`, `sourceIp`: source info
- `agentId`, `agentName`, `agentPrivilege`: agent details
- `targetKind` (ASSET, DISCOVERED, TEAM, PERSON), `targetAssetId`, `targetKey`: target info
- `preventionStatus`, `detectionStatus`, `vulnerabilityStatus`: security outcome
- `rowVersion`: versioned for delta reads (client-side incremental updates)

Target types:
- ASSET: known endpoint in the asset inventory
- DISCOVERED: target found via payload command (IP, hostname from inject content)
- TEAM: target team
- PERSON: individual team member

---

## End-to-End Flow Summary

```
1. Workflow starts (TEMPLATE -> RUN)
2. First steps have no DEPEND_ON -> immediately READY
3. READY steps published to workflows-ready queue
4. StepEventService consumes event, calls InjectExecutionStep.run()
5. Inject created, targets resolved, dispatched via RabbitMQ (external) or direct (built-in)
6. AttackPathExecutionIngestionService.onRun() records attack path nodes
7. External injector executes, calls callback API
8. InjectExecutionCallbackService creates ExecutionTrace
9. @WorkflowUpdateEvent AOP triggers update event on workflows-update queue
10. StepEventService consumes update, calls InjectExecutionStep.update()
11. processOutputAndStateSync() feeds parsed output into WorkflowState
12. InjectExecutionStep.end() checks terminal status + expectations
13. Step transitions to END
14. Downstream steps' DEPEND_ON conditions re-evaluate -> steps become READY
15. Cycle repeats for downstream steps
```
