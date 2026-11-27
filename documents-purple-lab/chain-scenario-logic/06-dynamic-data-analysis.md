# Dynamic Data Flow Analysis: Can OpenAEV Chain Inject Outputs?

> Synthesis document: analysis of whether OpenAEV supports dynamic data passing between
> injects in chain scenarios, with specific findings for the Sliver connector.
>
> Date: 2026-11-25

---

## Executive Summary

OpenAEV's chaining engine **fully supports** dynamic data flow between injects in a chain
scenario. The mechanism is production-ready in the codebase and covers three logic path
patterns: sequential dependency (DEPEND_ON), conditional branching (FILTER), and dynamic data
passing (MAPPER). These can be combined to build complex attack chains where recon output
drives subsequent exploitation steps.

However, for external injectors like the Sliver connector, the data flow pipeline is
**incomplete** because the connector does not define output parsing rules
(ContractOutputElements). This means only sequential ordering (DEPEND_ON) works today. The
gap is fixable without any changes to the OpenAEV core -- only the injector contract
definitions need output parser configuration.

---

## The Complete Data Flow Path

```mermaid
flowchart TD
    A["Inject A executes on target"] --> B["External injector callback\n(stdout/stderr text)"]
    B --> C["ExecutionTrace created\nmessage: raw text\nstructuredOutput: parsed JSON"]
    C --> D["InjectExecutionStep.update()"]
    D --> E["processOutputAndStateSync()"]
    E --> E1["extractDataFromParsed()\nnormalize into arrays by key"]
    E --> E2["buildTypeMappingsFromInject()\nmap to ChainingMappedType"]
    E1 --> F["workflowStateService.syncState()"]
    E2 --> F
    F --> F1["Create/update global state pool"]
    F --> F2["propagateToLocalStates()\nfind downstream steps"]
    F1 --> G["Downstream step local state updated"]
    F2 --> G
    G --> H["checkCondition() re-evaluates"]
    H --> H1["DEPEND_ON: step A END -> passes"]
    H --> H2["FILTER: state has matching value"]
    H --> H3["MAPPER: extract value, build input"]
    H1 --> I["prepareInputsForStepExecution()\nbuild execution batches"]
    H2 --> I
    H3 --> I
    I --> J["Inject B runs with data from Inject A"]
```

---

## Three Logic Path Patterns

### Pattern 1: Sequential Dependency (DEPEND_ON Only)

The simplest pattern. Step B waits for Step A to complete before executing.

**Mechanism**:
- Step B has a DEPEND_ON condition with value = Step A's template ID
- When Step A reaches END state, the DEPEND_ON gate opens
- Step B becomes READY and is dispatched for execution

**Data flow**: none. Steps execute in order but do not exchange data.

**Use case**: linear attack chains where order matters but each step is independent.
Example: establish persistence (Step A) -> wait -> perform discovery (Step B).

**Works with Sliver**: yes, fully functional today.

### Pattern 2: Conditional Branching (DEPEND_ON + FILTER)

Step B runs only if Step A's output data matches specific criteria.

**Mechanism**:
- Step B has DEPEND_ON on Step A AND one or more FILTER conditions
- After Step A ends, its parsed output is in WorkflowState
- FILTER conditions evaluate against the state values
- Step B becomes READY only if DEPEND_ON passes AND all FILTER conditions pass

**Condition operators available**: EQ, NEQ, GT, GTE, LT, LTE, IN, NIN, IS_NULL, IS_NOT_NULL

**Grouping**: FILTER conditions can be nested in AND/OR trees for complex logic.

**Use case**: branching chains based on recon results.
Example:
```mermaid
flowchart TD
    A["Step A: port scan"]
    B["Step B: SMB enumeration"]
    C["Step C: RDP brute force"]
    D["Step D: web exploitation"]

    A -- "FILTER(Port == 445)" --> B
    A -- "FILTER(Port == 3389)" --> C
    A -- "FILTER(Port == 80)" --> D
```

**Works with Sliver**: NOT today (requires ContractOutputElement definitions to populate
structuredOutput). Once output parsing is configured, this pattern works.

### Pattern 3: Dynamic Data Passing (DEPEND_ON + MAPPER)

Output values from Step A flow into Step B's input fields.

**Mechanism**:
- Step B has DEPEND_ON on Step A AND MAPPER conditions
- MAPPER conditions define: source key -> target field
- `prepareInputsForStepExecution()` retrieves source values from WorkflowState
- Values are injected into Step B's inject content before execution

**Use case**: true attack chain simulation where discovery feeds exploitation.
Example:
```mermaid
flowchart LR
    A["Step A: net user /domain\nOutput: Usernames"]
    B["Step B: Kerberoasting\nInput: target_user = {from Step A}"]

    A -- "MAPPER(Username -> target_user)" --> B
```

**Works with Sliver**: NOT today (same gap -- requires output parsing rules).

### Combined Pattern: Full Chain

All three patterns can be combined on a single step:
- DEPEND_ON: ordering (wait for prerequisite)
- FILTER: conditional gate (proceed only if criteria met)
- MAPPER: data transfer (pass values into input fields)

Example full chain:
```mermaid
flowchart TD
    S1["Step 1: nmap -sS 192.168.1.0/24\nOutput: IPv4, Port"]
    S2["Step 2: SMB enumeration\nMAPPER: IPv4 -> target_hosts\nOutput: Share, Hostname"]
    S3["Step 3: Exfiltrate data\nMAPPER: Share -> target_path"]

    S1 -- "DEPEND_ON + FILTER(Port IN [445,139])" --> S2
    S2 -- "DEPEND_ON + MAPPER(Share -> target_path)" --> S3
```

---

## Key Components in the Pipeline

### 1. Output Generation (External Injector Side)

The external injector (Sliver connector) executes the action and reports results:

```
POST /api/injects/execution/callback/{injectId}
{
  "execution_status": "SUCCESS",
  "execution_message": "<stdout/stderr text>",
  "execution_duration": 1500,
  "execution_context_identifiers": ["asset-uuid"]
}
```

The raw output text in `execution_message` is the input to the parsing pipeline.

### 2. Output Storage (ExecutionTrace)

File: `openaev-model/src/main/java/io/openaev/database/model/ExecutionTrace.java`

| Field | Contents |
|---|---|
| `message` (String) | Raw text output from execution |
| `structuredOutput` (ObjectNode, line 70-73) | Parsed JSON output for chaining |

The `message` field is always populated. The `structuredOutput` field requires
ContractOutputElement parsing rules to be populated.

### 3. Output Parsing (ContractOutputElement)

File: `openaev-model/src/main/java/io/openaev/database/model/ContractOutputElement.java`

Each element defines: regex rule, output key name, ContractOutputType, regex capture groups.
22 typed output categories available (ContractOutputType enum) covering network data (IPv4,
IPv6, Port), identity data (Username, Credentials, Email), security findings (CVE,
Vulnerability), and Active Directory data (Computer, Group, Sid, Delegation, Kerberoastable).

### 4. State Synchronization (WorkflowStateService)

File: `openaev-api/src/main/java/io/openaev/service/chaining/WorkflowStateService.java`

- `syncState()` at line 36: creates global state entries from structured output
- `propagateToLocalStates()` at line 69: pushes state to downstream steps
- `findStepsWithMatchingConditions()` at line 132: matches output key types to conditions

### 5. Condition Evaluation (ConditionService)

File: `openaev-api/src/main/java/io/openaev/service/chaining/ConditionService.java`

- `checkCondition()` at line 652: sequential evaluation of DEPEND_ON, FILTER, MAPPER
- `isFilterTreeSatisfied()` at line 835: recursive filter tree evaluation
- `prepareInputsForStepExecution()` at line 1170: builds execution batches from MAPPER

---

## Current State for Sliver Connector

### What Works Now

| Capability | Status | Notes |
|---|---|---|
| Sequential chains (DEPEND_ON) | Working | Step ordering verified in lab |
| Step lifecycle transitions | Working | TEMPLATE -> READY -> RUN -> END |
| Execution traces | Working | Raw output stored in message field |
| Attack path visualization | Working | Execution nodes created with source/target |
| Callback processing | Working | External injector callbacks handled correctly |

### What is Missing for Data Flow

| Component | Status | Impact |
|---|---|---|
| ContractOutputElement definitions | Missing | No regex rules for Sliver output |
| OutputParser configuration | Missing | No parser linked to Sliver contracts |
| structuredOutput population | Blocked | Never populated without parsing rules |
| WorkflowState data from Sliver | Blocked | No data enters state pools |
| FILTER conditions on Sliver output | Blocked | Cannot evaluate (no data) |
| MAPPER conditions from Sliver output | Blocked | Cannot map (no structured output) |

### Root Cause

The 5 Sliver contracts (`openaev_sliver_execute_cmd`, `openaev_sliver_execute_psh`,
`openaev_sliver_execute_assembly`, `openaev_sliver_sideload`, `openaev_sliver_shellcode`)
are registered without any `ContractOutputElement` definitions. The connector currently sends
raw text output but defines no rules for parsing that text into typed structured data.

---

## Recommendations

### Option A: Add ContractOutputElements to Sliver Contracts (Recommended)

For each Sliver contract, define regex rules that parse common security tool output patterns.

**Example for `openaev_sliver_execute_cmd` contract**:

| Output Key | Regex Rule | Type | Description |
|---|---|---|---|
| `ipv4_addresses` | `(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})` | IPv4 | Extract IP addresses |
| `hostnames` | `([A-Za-z0-9][-A-Za-z0-9]{0,62}(?:\.[A-Za-z]{2,})+)` | Computer | Extract hostnames |
| `usernames` | `([A-Z]+\\[a-zA-Z0-9_.]+)` | Username | Extract DOMAIN\user |
| `ports` | `(\d+)/(?:tcp\|udp)\s+open` | Port | Extract open ports (nmap format) |
| `shares` | `\\\\[^\s]+\\[^\s]+` | Share | Extract UNC share paths |
| `emails` | `[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}` | Email | Extract email addresses |

These can be added in two ways:

1. **Via OpenAEV API**: the injector contract API supports adding output elements to existing
   contracts (would need investigation of exact API endpoints for contract output management)

2. **Via connector registration**: modify the Sliver connector's contract registration to
   include output element definitions in the contract JSON

**Advantages**:
- No changes to OpenAEV core code
- Enables all three logic path patterns (DEPEND_ON + FILTER + MAPPER)
- Type-based matching works with existing condition infrastructure
- Output types align with the 22 ContractOutputType categories

**Considerations**:
- Generic regex rules may produce false positives (e.g., version numbers matching port regex)
- Different tools produce different output formats (nmap vs. net user vs. powershell)
- May want contract-specific parsers rather than one generic set

### Option B: Generic Text Output Element

Add a single ContractOutputElement with type=Text that captures all stdout as one value.

**Configuration**:
| Output Key | Regex Rule | Type |
|---|---|---|
| `raw_output` | `([\s\S]+)` | Text |

**Advantages**:
- Simplest to implement
- Ensures output enters WorkflowState
- Downstream FILTER conditions can use EQ/IN on the full text

**Disadvantages**:
- No type-based matching (everything is Text)
- FILTER conditions limited to string matching on raw output
- Less precise MAPPER data flow (whole output, not extracted values)

### Option C: Per-Tool Custom Output Parsers

Build specific parsers for specific tool chains used in purple team exercises.

**Example: nmap recon -> SMB attack chain**:

For the nmap step contract:
| Output Key | Regex Rule | Type |
|---|---|---|
| `open_ports` | `(\d+)/tcp\s+open\s+(\S+)` | PortsScan |
| `target_hosts` | `Nmap scan report for (\S+)` | Computer |

For the SMB enum step contract:
| Output Key | Regex Rule | Type |
|---|---|---|
| `shares` | `\\\\(\S+)\\(\S+)\s+Disk` | Share |
| `users` | `Account:\s+(\S+)` | Username |

**Advantages**:
- Most precise extraction
- Type-safe data flow between specific tool pairs
- Minimal false positives

**Disadvantages**:
- Requires a parser per tool/command combination
- Does not scale to arbitrary commands
- More maintenance effort

### Option D: Connector-Side Parsing (execution_output_structured)

The connector parses its own output in Go and sends the structured result directly in the
callback JSON via the `execution_output_structured` field.

**How it works**:

OpenAEV has two separate processing handlers. The injector callback path
(`POST /api/injects/execution/callback/{injectId}`, no agentId) uses
`InjectorExecutionProcessingHandler`, which reads `execution_output_structured`
directly instead of applying server-side regex:

```java
// InjectorExecutionProcessingHandler.processContext()
String outputStructured = executionContext.input().getOutputStructured();
if (outputStructured == null || outputStructured.isBlank()) {
    return Optional.empty();
}
ObjectNode structuredOutput = mapper.readValue(outputStructured, ObjectNode.class);
```

The connector sends:
```json
{
  "execution_status": "SUCCESS",
  "execution_message": "CORP\\admin\n192.168.1.10\n445/tcp open",
  "execution_output_structured": "{\"usernames\":[\"CORP\\\\admin\"],\"ip_addresses\":[\"192.168.1.10\"],\"ports\":[\"445\"]}",
  "execution_duration": 1500,
  "execution_context_identifiers": ["asset-uuid-123"]
}
```

```mermaid
flowchart LR
    subgraph GO["Connector (Go)"]
        RAW["Raw stdout:\nCORP\\admin\n192.168.1.10"]
        PARSE["Go parser\n(regex, json.Unmarshal,\ncustom logic)"]
        JSON["JSON string:\n{usernames: [...],\nip_addresses: [...]}"]
        RAW --> PARSE --> JSON
    end
    subgraph JAVA["OpenAEV (Java)"]
        FIELD["execution_output_structured\n= JSON string"]
        OBJ["ObjectNode\n= parsed JSON"]
        WS["WorkflowState\n+ output processors"]
        FIELD --> OBJ --> WS
    end
    JSON --> FIELD
```

**Advantages**:
- Full parsing flexibility in Go (not limited to regex)
- No server-side ContractOutputElement or OutputParser definitions needed
- Connector controls what gets extracted and how
- Can handle complex output formats (JSON tools, multi-section output, nested structures)
- Changes to parsing logic deploy with the connector, not via API calls

**Disadvantages**:
- Parsing logic is in Go code, not configurable via UI
- Requires connector rebuild for parser changes
- Contract content still needs `outputs` entries (InjectorContractContentOutputElement)
  for output processors (findings, expectations, assets) to activate

**Contract content requirement**:

Even with connector-side parsing, the contract content JSON should declare its output
types so that output processors know what to do with each key:

```json
{
  "fields": [ ... ],
  "outputs": [
    {"type": "IPv4", "field": "ip_addresses", "isMultiple": true, "isFindingCompatible": false},
    {"type": "Username", "field": "usernames", "isMultiple": true, "isFindingCompatible": false},
    {"type": "Port", "field": "ports", "isMultiple": true, "isFindingCompatible": false}
  ]
}
```

Without this, the structured output still flows into WorkflowState (enabling FILTER and
MAPPER), but finding generation, expectation signature matching, and asset discovery
processors will not activate.

### Recommended Approach

Two complementary strategies, depending on the use case:

**For the Sliver connector specifically**: use **Option D** (connector-side parsing).
The connector already has the raw output in Go and can parse it before sending the callback.
This gives full flexibility without needing server-side regex configuration:

1. Add a Go parser that extracts common patterns (IPv4, Username, Computer, Port, Share)
2. Send the result via `execution_output_structured` in the callback JSON
3. Add `outputs` entries to the contract content JSON for output processor activation
4. Test with: whoami -> MAPPER(Username) -> net user {username}

**For built-in injectors or generic contracts**: use **Option A** (server-side regex).
Server-side parsing is better when the parsing rules should be managed via the UI or when
multiple different connectors share the same contract definitions.

For specialized chains (nmap, BloodHound, Mimikatz), **Option C** (per-tool parsers) can
complement either approach -- the connector can have specialized Go parsers for known tools.

No changes to OpenAEV core code are needed for any option. The entire pipeline from
structured output through WorkflowState to MAPPER condition evaluation is already
implemented and functional.

### Two Processing Paths in OpenAEV

For reference, OpenAEV dispatches callbacks through two separate handlers:

```mermaid
flowchart TD
    CB["POST callback"]
    CHECK{"agentId?"}

    subgraph AGENT["Agent Path"]
        direction LR
        A1["execution_message (raw text)"]
        A2["Server-side regex\n(OutputParser +\nContractOutputElement)"]
        A3["structuredOutput"]
        A1 --> A2 --> A3
    end

    subgraph INJ["Injector Path"]
        direction LR
        I1["execution_output_structured\n(pre-parsed JSON)"]
        I2["JSON.parse()"]
        I3["structuredOutput"]
        I1 --> I2 --> I3
    end

    WS["WorkflowState + Output Processors"]

    CB --> CHECK
    CHECK -- "Yes" --> A1
    CHECK -- "No" --> I1
    A3 --> WS
    I3 --> WS
```

| Aspect | Agent Path | Injector Path |
|---|---|---|
| Handler | AgentExecutionProcessingHandler | InjectorExecutionProcessingHandler |
| Input field | execution_message | execution_output_structured |
| Parsing | Server-side regex (ContractOutputElement) | Connector pre-parsed JSON |
| Config via UI | Yes (Threat Arsenal / Payload) | No (connector code) |
| Used by | Built-in implant | External connectors (Sliver, etc.) |

---

## Architecture Diagram

```mermaid
flowchart TD
    SA["Step A (CMD)\nexecute 'whoami'"]
    ET["ExecutionTrace\nmessage: CORP\\admin\nstructuredOutput:\n{usernames: [CORP\\admin]}"]
    COE["ContractOutputElement\nrule: regex\nkey: usernames\ntype: Username"]
    WS["WorkflowState\nGlobal pool:\nUsername = [CORP\\admin]\nPropagated to Step B local state"]
    MAP["MAPPER Condition\nsource key: usernames\nsource type: Username\ntarget field: target_user"]
    SB["Step B (CMD)\nexecute with\n{username} input"]

    SA --> ET
    COE --> ET
    ET --> WS
    WS --> MAP
    MAP --> SB
```

---

## Conclusion

OpenAEV provides a complete, production-ready framework for designing logic paths in chain
scenarios with dynamic data flow between injects. The three patterns (sequential, conditional,
data-passing) cover all common adversary emulation chain topologies.

For the Sliver connector specifically, the gap is narrow and well-defined: add
ContractOutputElement definitions to the existing contracts. Once output parsing rules are
in place, the full power of the chaining engine -- including data-driven branching and
value passing between steps -- becomes available for Sliver-based purple team exercises.

| Question | Answer |
|---|---|
| Can OpenAEV store inject output? | Yes -- ExecutionTrace.message (always) and structuredOutput (with parsing rules) |
| Can OpenAEV parse inject output? | Yes -- ContractOutputElement regex rules extract typed data |
| Can OpenAEV pass data between injects? | Yes -- MAPPER conditions + WorkflowState |
| Can OpenAEV branch based on output? | Yes -- FILTER conditions with AND/OR trees |
| Does this work for Sliver today? | Only DEPEND_ON (sequential). FILTER/MAPPER need output parsing rules. |
| What needs to change? | Two options: (A) add ContractOutputElement server-side, or (D) connector parses and sends via execution_output_structured. No core code changes. |
