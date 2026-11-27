# Expectations System

> Research document: the expectations/detection verification system in OpenAEV and its role
> in chain scenario execution.
>
> Date: 2026-11-25

---

## Overview

The expectations system verifies whether security products (SIEM, EDR, firewalls) properly
detect or prevent attack actions executed during a simulation. Each inject can have
expectations attached that define the expected security outcome. The chaining engine uses
expectation resolution as a gate for step completion -- a step does not reach END state until
all its expectations are resolved.

---

## Expectation Types

| Type | Purpose |
|---|---|
| PREVENTION | Security platform should block/prevent the action |
| DETECTION | Security platform should detect/alert on the action |
| MANUAL | Requires human operator verification |

File: `openaev-api/src/main/java/io/openaev/expectation/ExpectationType.java`

---

## BaseInjectExpectation

The base entity class for all inject expectations. Each expectation links an inject to a
security platform and defines the expected outcome.

Key fields:
- Inject reference: the inject this expectation belongs to
- Security platform: the security product expected to respond
- Team/user targets: who the expectation applies to
- Expected score: the expected result score
- Actual score: the observed result score (populated after verification)
- Expiration time: when the expectation times out if not resolved

---

## Expectation Lifecycle in Chain Scenarios

```mermaid
flowchart TD
    A["Create Inject\nExpectations created\n(from contract or manual)"]
    B["Execute\nInject sent to target\nvia Sliver/built-in"]
    C["Collect security signals\nSIEM, EDR, Firewall\ncheck for matching alerts"]
    D{"Resolve Expectation\nActual score >= Expected?"}
    E["Resolved"]
    F["Expired (timeout)"]
    G["Step -> END\nOnly when:\n1. Execution done\n2. All expectations resolved"]

    A --> B --> C --> D
    D -- YES --> E --> G
    D -- TIMEOUT --> F --> G
```

### 1. Expectation Creation

Expectations are created when an inject is instantiated:

**From contract predefined expectations**:
- `InjectorContractContentUtils.getPredefinedExpectationNodes()` extracts predefined
  expectations from the injector contract's content JSON
- When an inject is created from a contract with predefined expectations, those expectations
  are automatically created
- Example: a contract for "lateral movement via SMB" might predefine a DETECTION expectation
  for the EDR platform

**From manual configuration**:
- Users can add expectations through the UI when creating or editing an inject
- This allows testing specific detection scenarios per inject

**For external injectors (Sliver)**:
- External injector contracts typically do NOT include an `expectations` node in their
  content JSON
- The Sliver connector's contracts have no predefined expectations
- Expectations can still be added manually through the UI after creating the inject

### 2. Inject Executes

The inject dispatches to the target (via built-in executor or external injector).
Execution traces record the outcome (success, error, output).

### 3. Security Platform Collection

Security platform collectors gather signals:
- SIEM: searches for alerts matching the inject's attack pattern
- EDR: checks for blocks, quarantines, process terminations
- Firewall: checks for connection blocks

Collectors match signals to expectations based on:
- Timing: signal within the expectation's time window
- Signature: signal matches the expected pattern (ExpectationSignature ContractOutputType)
- Target: signal relates to the expected target asset/user

### 4. Expectation Resolution

`InjectExpectationTraceService` matches collector signals to expectations:
- Each signal updates the expectation's actual score
- When actual score meets or exceeds expected score, the expectation is "resolved"
- Unresolved expectations expire after their timeout period

### 5. Impact on Step END State

`InjectExecutionStep.end()` at line 640 in
`openaev-api/src/main/java/io/openaev/api/chaining/InjectExecutionStep.java`:

Two conditions must be met for a step to reach END:

1. **Terminal execution status**: all execution traces have reached a terminal state
   (SUCCESS, ERROR, etc.) -- the inject itself has finished running
2. **All expectations resolved**: every PREVENTION, DETECTION, and MANUAL expectation
   linked to this inject has either:
   - Been resolved (actual score determined)
   - Expired (timeout reached)

Only when BOTH conditions are satisfied does the step transition to END.

### 6. Downstream Impact

When a step reaches END:
- Downstream steps with DEPEND_ON conditions on this step re-evaluate
- If all dependencies are met, downstream steps become READY
- The chain continues

---

## Attack Path Integration

File: `openaev-api/src/main/java/io/openaev/service/attackpath/ingestion/AttackPathExecutionIngestionService.java`

### Expectation Results in Attack Path

```mermaid
graph TD
    subgraph NODE["Attack Path Execution Node"]
        TITLE["Inject: Lateral Movement via SMB\nTarget: WORKSTATION-01"]
        PREV["PREVENTION\nStatus: Not blocked\n(NOT_DETECTED)"]
        DET["DETECTION\nStatus: Detected\n(DETECTED)"]
        TERM["Terminal Output:\nnet use \\\\target\\C$ /user:admin pass123\nThe command completed successfully."]
    end
```

Result priority: BLOCKED > DETECTED > PARTIAL > NOT_DETECTED > PENDING

`updateExpectationByExecutionIndex()` at line 262:
- Called when expectations resolve
- Updates three status columns on `AttackPathExecution` rows:
  - `preventionStatus`: result of PREVENTION expectations
  - `detectionStatus`: result of DETECTION expectations
  - `vulnerabilityStatus`: result of vulnerability-related expectations

`resolveHighestPriorityResult()` at line 309:
- Determines the overall result when multiple expectations exist for the same execution
- Priority ordering: BLOCKED > DETECTED > PARTIAL > NOT_DETECTED > PENDING
- The highest-priority result is used for the status column

### Security Platform Collectors in Attack Path

`AttackPathExecutionCollector` entity:
- Tracks per-collector results for each attack path execution node
- Records which security platform detected/prevented the action
- Feeds into the attack path visualization showing prevention/detection coverage

The attack path UI (`ExecutionResultTerminalPanel.tsx` at
`openaev-front/src/admin/components/simulations/simulation/attack_path/`) displays:
- Terminal output from the inject execution
- Security platform results grouped by bucket (prevention, detection, vulnerability)
- Collector type classification (generic vs. specific platform types)

---

## Expectations and External Injectors

### Lab Patch Context

Lab patch #3 (documented in `documents-purple-lab/sliver-c2-integration/06-patches.md`):

The time-based scheduler (`InjectsExecutionJob`) reads
`inject.getContent().get("expectations")` and iterates `.elements()` to resolve inject
dependencies. External injector contracts (like Sliver's) do not include an `expectations`
key -- their content is `{"command": "whoami", "arguments": ""}`. The `.get("expectations")`
returns null, and `.elements()` on null throws NPE.

Fix: null-check `expectationsNode` and treat null as empty list.

### Implications for Chain Scenarios with Sliver

Without predefined expectations on Sliver contracts:
- Steps containing Sliver injects only need terminal execution status to reach END
- No PREVENTION/DETECTION verification happens automatically
- Steps complete faster (no waiting for security platform signals)

If detection verification is desired:
- Add expectations manually in the UI when creating the inject
- Or add predefined expectations to the Sliver contract definitions
- The existing verification pipeline works regardless of injector type -- the expectations
  just need to be created

### For Purple Team Use Cases

```mermaid
flowchart LR
    subgraph A["Attack-only chain"]
        A1["Expectations: EMPTY\nStep ENDs when\nexecution completes\nSimple and fast"]
    end
    subgraph B["Purple Team chain"]
        B1["Expectations:\nDETECTION per step\nStep waits for\ncollector signals\nbefore proceeding"]
    end
    subgraph C["Resilience testing"]
        C1["Expectations:\nPREVENTION per step\nIf blocked, step\nstill ENDs (records\nprevention status)\nchain can branch"]
    end
```

The expectations system is designed for purple team exercises where both attack execution
AND detection verification matter. For chain scenarios focused on adversary emulation:

- **Attack-only chains** (no detection testing): leave expectations empty, steps END when
  execution completes. This is simpler and faster.
- **Purple team chains** (attack + detection): add DETECTION expectations to verify that
  security tools see each step. Steps wait for collector signals before proceeding.
- **Resilience testing**: add PREVENTION expectations to verify that security tools block
  specific steps. If blocked, the step still reaches END (with prevention status recorded)
  and the chain can branch based on the outcome.

---

## Summary

| Aspect | Detail |
|---|---|
| Purpose | Verify security product detection/prevention of attack actions |
| Types | PREVENTION, DETECTION, MANUAL |
| Step gate | Step does not END until all expectations resolved or expired |
| Chaining impact | Expectations delay downstream step execution |
| External injectors | No predefined expectations; can add manually |
| Attack path | Expectation results shown per execution node |
| Purple team | Enables combined attack + detection verification chains |
