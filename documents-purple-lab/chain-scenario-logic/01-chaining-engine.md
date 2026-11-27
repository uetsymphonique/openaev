# Chaining Engine Architecture

> Research document: how the OpenAEV chaining engine works -- conditions, dependencies, evaluation logic.
>
> Date: 2026-11-25

---

## Overview

The chaining engine is a queue-based step execution engine that orchestrates multi-step attack
scenarios (chain scenarios) in OpenAEV. It uses RabbitMQ for event-driven step dispatch and a
condition system to control execution ordering, data-based branching, and dynamic data flow
between steps.

Key components:
- **Steps**: individual actions in a chain (currently only inject execution)
- **Workflows**: containers for chains of steps with shared state
- **Conditions**: rules that gate step transitions (dependencies, filters, mappers)
- **WorkflowState**: global and local state stores holding output values from inject executions

---

## Step Lifecycle

```mermaid
stateDiagram-v2
    TEMPLATE: TEMPLATE\nStep definition exists
    READY: READY\nQueued for execution
    RUN: RUN\nExecuting inject
    END_STATE: END\nDone

    TEMPLATE --> READY: Conditions met
    READY --> RUN: Dispatch inject
    RUN --> END_STATE: Execution complete\n+ expectations resolved
```

| State | Meaning |
|---|---|
| TEMPLATE | Step definition exists but workflow has not started |
| READY | Conditions met, step is queued for execution |
| RUN | Step is actively executing (inject dispatched) |
| END | Execution complete, all expectations resolved |

Key code:
- `StepService.createStepTemplate()` at `openaev-api/src/main/java/io/openaev/service/chaining/StepService.java:56` -- creates step template with auto-link conditions
- `StepService.createInjectStepTemplateIdempotent()` at line 108 -- idempotent step creation for AI-driven runs, uses hash-based deduplication
- `StepEventService.handleReadyStepEvent()` at `openaev-api/src/main/java/io/openaev/service/chaining/StepEventService.java:74` -- consumes ready events from RabbitMQ queue, runs steps with tenant scoping
- `StepEventService.handleExternalUpdateEvent()` -- processes external updates (inject callbacks)

Tenant isolation: uses `TenantScopedTransaction` for v2 tenant isolation and `TenantContext` for v1.

## Workflow Lifecycle

```mermaid
stateDiagram-v2
    TEMPLATE --> RUN
    RUN --> STOP: Manual stop
    RUN --> END_STATE: All steps completed
```

- TEMPLATE: workflow definition with step templates
- RUN: workflow executing, steps transitioning through their lifecycle
- STOP: workflow manually stopped
- END: all steps completed

**WorkflowState** provides global and local state stores. Per ADR-011, state is append-only --
values are added but never removed during a workflow run.

---

## Condition System

The condition system is the core of chain scenario logic. It determines when and how steps
execute based on three categories of conditions.

### ConditionService (~1700 lines)

File: `openaev-api/src/main/java/io/openaev/service/chaining/ConditionService.java`

#### checkCondition() at line 652

The main evaluation entry point. Evaluates three condition categories **sequentially**:

1. **DEPEND_ON**: step dependency gates (step B waits for step A to complete)
2. **FILTER**: data-based conditions against workflow state pools (global/local)
3. **MAPPER**: value mapping between steps for dynamic data flow

Each category must pass for the step to proceed.

#### Condition Tree Construction

`createConditionTree()` at line 59: creates a condition tree from EventInput payload using BFS
traversal. The conditions API wraps conditions inside AND/OR root nodes, linked to steps via
the `conditions_steps` join table.

### Condition Types (ConditionType enum)

| Type | Category | Purpose |
|---|---|---|
| DEPEND_ON | Dependency | Step B waits for step A to reach END |
| AND | Logical | All children must be satisfied |
| OR | Logical | At least one child must be satisfied |
| EQ | Comparison | Equality check |
| NEQ | Comparison | Inequality check |
| IS_NULL | Null check | Value is null |
| IS_NOT_NULL | Null check | Value is not null |
| GT | Comparison | Greater than |
| GTE | Comparison | Greater than or equal |
| LT | Comparison | Less than |
| LTE | Comparison | Less than or equal |
| IN | Set | Value in set |
| NIN | Set | Value not in set |
| MAPPER | Data flow | Maps output from one step to input of another |

### Condition Evaluation Flow

```mermaid
flowchart TD
    A[checkCondition] --> B{1. DEPEND_ON\nAll prerequisites in END?}
    B -- NO --> STAY1[Step stays in current state]
    B -- YES --> C{2. FILTER\nCondition tree vs WorkflowState?}
    C -- NO --> STAY2[Step stays in current state]
    C -- YES --> D{3. MAPPER\nRetrieve source values,\ninject into step input}
    D -- FAIL --> STAY3[Step stays in current state]
    D -- OK --> E[Step becomes READY\nPublished to workflows-ready queue]
```

### Three Condition Categories in Detail

#### 1. DEPEND_ON (Step Dependencies)

- Controls execution ordering between steps
- Value field contains the step template ID of the prerequisite step
- Step B with DEPEND_ON on step A will only proceed when step A reaches END
- Multiple DEPEND_ON conditions can exist (all must be satisfied)

Extraction: `collectDependOnConditions()` recursively extracts DEPEND_ON from nested AND/OR
trees. This is needed because the conditions API wraps every DEPEND_ON inside an AND root.

```mermaid
graph TD
    AND["AND (root, linked to step via conditions_steps)"]
    DEP["DEPEND_ON (value = step_template_id_of_step_A)"]
    AND --> DEP
```

#### 2. FILTER (Data-Based Conditions)

- Evaluates against WorkflowState (global and local state pools)
- Uses key + keyTypes to match against state entries
- Supports nested AND/OR trees for complex logic
- Lazy context loading: `evaluateFilterConditions()` at line 791 loads state only when needed

Evaluation: `isFilterTreeSatisfied()` at line 835 recursively walks the condition tree:
- AND node: all children must pass
- OR node: at least one child must pass
- DEPEND_ON node: passthrough (always true in filter context)
- Leaf node: resolve values from state and evaluate with the leaf condition operator

Leaf evaluation: `ConditionUtils.evaluateLeafCondition()` at
`openaev-api/src/main/java/io/openaev/utils/ConditionUtils.java:80` handles EQ, NEQ, GT, etc.

#### 3. MAPPER (Value Mapping)

- Maps output from a completed step into the input fields of a downstream step
- `prepareInputsForStepExecution()` at line 1170: builds execution batches from MAPPER conditions
- Retrieves source values from WorkflowState using the MAPPER's key and keyTypes
- Injects mapped values into the downstream step's inject content before execution

### Condition Utilities

File: `openaev-api/src/main/java/io/openaev/utils/ConditionUtils.java`

- `isMapperCondition()` at line 21: checks ConditionType.MAPPER
- `isDependOnCondition()` at line 38: checks ConditionType.DEPEND_ON
- `isFilterCondition()` at line 48: everything except MAPPER and DEPEND_ON
- `evaluateLeafCondition()` at line 80: leaf condition evaluation (EQ, NEQ, GT, etc.)
- `matchesAnyLeafCondition()` at line 136: recursive matching for correlated values

### Condition Entity Model

File: `openaev-model/src/main/java/io/openaev/database/model/Condition.java`

Fields:
- `id`: primary key
- `tenant`: tenant reference
- `workflowId`: parent workflow
- `key`: the state key to evaluate against
- `keyTypes`: List<PrimitiveType> -- typed key categories
- `type`: ConditionType enum
- `mappingType`: MappingType enum (for MAPPER conditions)
- `value`: the comparison value or referenced step template ID
- `caseSensitive`: boolean for string comparisons
- `name`, `description`: human-readable metadata
- `conditionSteps`: join table linking conditions to steps
- `conditionChildren`: recursive tree structure for AND/OR grouping
- `creationDate`: timestamp

---

## Queue Architecture

```mermaid
flowchart TD
    subgraph Ready Path
        A1[Condition met\nstep READY] --> Q1[workflows-ready\nqueue - RabbitMQ]
        Q1 --> S1[StepEventService\nhandleReadyStep\n-> run]
    end
    subgraph Update Path
        A2[Inject callback\narrives] --> Q2[workflows-update\nqueue - RabbitMQ]
        Q2 --> S2[StepEventService\nhandleExtUpdate\n-> update]
    end
```

File: `openaev-api/src/main/java/io/openaev/service/chaining/QueueChainingService.java`

Two RabbitMQ queues manage step events:

| Queue | Purpose |
|---|---|
| `workflows-ready` | Step ready events (step conditions met, dispatch for execution) |
| `workflows-update` | External update events (inject callbacks, status changes) |

Methods:
- `readyStep()`: publishes step ready event to workflows-ready queue
- `updateStep()`: publishes external update event to workflows-update queue

### StepDelayQueue

DB-persisted delay queue for time-based conditions. Polled by `QueueChainingJob` scheduler.
Used when a step has a time delay before it should execute (e.g., "wait 5 minutes after
step A completes").

### WorkflowUpdateEvent AOP

Annotation-based bridge from inject lifecycle changes back into the chaining engine.
When an inject's status changes (via callback, timeout, etc.), the `@WorkflowUpdateEvent`
AOP aspect fires and publishes an update event to the workflows-update queue. This triggers
re-evaluation of conditions for downstream steps.

---

## Kill Chain Resolution

```mermaid
flowchart TD
    subgraph "Step B Conditions"
        AND --> DEP["DEPEND_ON(Step A)"]
        AND --> EQ["EQ(key=Port, value=445)"]
    end
    DEP --> R["AttackPathKillChainResolver\nresolve()"]
    EQ --> R
    R --> G["Attack Path Graph Edge\nStep A --> Step B\ndata flow: Port"]
```

File: `openaev-api/src/main/java/io/openaev/service/attackpath/AttackPathKillChainResolver.java`

`resolve()` at line 36 extracts two things from a step's conditions:
- **dependsOn**: list of step template IDs from DEPEND_ON conditions (the prerequisites)
- **consumedFindingKeys**: list of ConsumedFindingKeyDTO from FILTER leaf conditions (the data
  keys the step consumes)

`collectConsumedKeys()` recursively walks the condition tree collecting every leaf that carries
a key type. This information is used to build the visual kill chain / attack path graph,
showing data flow relationships between steps.

---

## Known Bug Fix (Lab Patch #5)

Two bugs in `ConditionService.java` prevented DEPEND_ON from working in chain scenarios.
Documented in `documents-purple-lab/sliver-c2-integration/06-patches.md`.

**Bug A -- Recursive DEPEND_ON collection**: The conditions API wraps every DEPEND_ON inside an
AND root (linked to the step via `conditions_steps`). `checkCondition()` only checked top-level
conditions for DEPEND_ON, never finding the nested child. Result: all steps passed the
depend-on gate immediately (ran simultaneously instead of sequentially).

Fix: `collectDependOnConditions()` recursively extracts DEPEND_ON from any depth in the tree.

**Bug B -- DEPEND_ON passthrough in filter tree**: The AND root entered the filter evaluation
pass. It recursed into the DEPEND_ON child, which has no keyTypes/key.
`resolveAllFilterValues()` returned empty, `anyMatch()` on empty stream returned false --
step permanently blocked (would never run).

Fix: `isFilterTreeSatisfied()` returns true when it encounters a DEPEND_ON node (passthrough).

---

## Summary

The chaining engine provides a complete framework for designing logic paths in chain scenarios:

| Capability | Mechanism |
|---|---|
| Sequential execution | DEPEND_ON conditions |
| Conditional branching | FILTER conditions with AND/OR trees |
| Dynamic data passing | MAPPER conditions + WorkflowState |
| Time-based delays | StepDelayQueue + QueueChainingJob |
| Parallel execution | No DEPEND_ON between steps (run concurrently) |
| Attack path tracking | AttackPathExecutionIngestionService + kill chain resolution |
