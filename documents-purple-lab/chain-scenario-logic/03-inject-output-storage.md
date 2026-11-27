# Inject Output Storage and Parsing

> Research document: how inject outputs are stored, what data is available, and how output
> parsing enables chaining data flow.
>
> Date: 2026-11-25

---

## Overview

When an inject executes, its output (stdout, stderr, status) is stored in `ExecutionTrace`
entities. For chaining data flow to work, the raw text output must be parsed into structured
data via `OutputParser` and `ContractOutputElement` definitions. The structured output then
feeds into WorkflowState for use by downstream steps.

This document traces the output storage and parsing pipeline.

---

## ExecutionTrace Entity

File: `openaev-model/src/main/java/io/openaev/database/model/ExecutionTrace.java`

Stored in the `execution_traces` database table.

### Key Fields

| Field | Type | Purpose |
|---|---|---|
| `id` | String | Primary key |
| `tenant` | Tenant (ManyToOne) | Tenant isolation |
| `injectStatus` | InjectStatus (ManyToOne) | Reference to parent inject status |
| `agent` | String | Agent identifier (null for agentless injectors) |
| `message` | String | Raw text output from execution (stdout/stderr) |
| `time` | Instant | Timestamp of the trace |
| `status` | ExecutionTraceStatus | Trace status (SUCCESS, ERROR, WARNING, INFO) |
| `action` | ExecutionTraceAction | Trace action type |
| `identifiers` | String[] | Context identifiers (e.g., asset_id) |
| `structuredOutput` | ObjectNode (line 70-73) | JSON parsed output for chaining |

### Factory Methods

- `getNewErrorTrace()` -- creates trace with ERROR status
- `getNewSuccessTrace()` -- creates trace with SUCCESS status
- `getNewWarningTrace()` -- creates trace with WARNING status
- `getNewInfoTrace()` -- creates trace with INFO status

### The structuredOutput Field

The `structuredOutput` field (Jackson `ObjectNode`) is the critical link between inject
execution and chaining data flow. It holds typed key-value pairs extracted from raw output
by the output parser's regex rules.

Example structuredOutput value:
```json
{
  "IPv4": ["192.168.1.10", "192.168.1.20"],
  "Username": ["CORP\\admin", "CORP\\svc_backup"],
  "Port": ["445", "3389"]
}
```

```mermaid
flowchart LR
    subgraph "With structuredOutput"
        O1[Output] --> WS1[WorkflowState] --> FM1[FILTER / MAPPER\nAll work]
    end
    subgraph "Without structuredOutput"
        O2[Output] --> X["(goes nowhere)"]
        D2[Only DEPEND_ON works]
    end
```

When structuredOutput is populated, the data flows into WorkflowState via
`InjectExecutionStep.processOutputAndStateSync()` and becomes available to downstream steps
through FILTER and MAPPER conditions.

When structuredOutput is empty or null, no data enters WorkflowState and only DEPEND_ON
(sequential ordering) works for downstream steps.

---

## Output Parsing System

### ContractOutputElement Entity

File: `openaev-model/src/main/java/io/openaev/database/model/ContractOutputElement.java`

Stored in the `contract_output_elements` database table. Each element defines one parsing rule
for extracting structured data from raw output text.

| Field | Type | Purpose |
|---|---|---|
| `id` | String | Primary key |
| `outputParser` | OutputParser (ManyToOne) | Parent parser |
| `isFinding` | boolean | Whether this output constitutes a "finding" |
| `rule` | String | Regex pattern to match against raw output |
| `name` | String | Human-readable name of this output element |
| `regexGroups` | Set<RegexGroup> | Named capture groups from the regex |
| `key` | String | Output key name used in structuredOutput JSON |
| `type` | ContractOutputType | Typed category of the output |
| `tags` | tags | Metadata tags |

### How Parsing Works

```mermaid
flowchart LR
    RAW["Raw output text\nCORP\\admin\n192.168.1.10\n192.168.1.20\nPort 445/tcp open"]
    RULES["ContractOutputElement\nregex rules\n---\nUsername regex -> usernames\nIPv4 regex -> ip_addresses\nPort regex -> ports"]
    JSON["structuredOutput\n---\nusernames: CORP\\admin\nip_addresses: 192.168.1.10, .20\nports: 445"]

    RAW --> RULES --> JSON
```

1. Raw output text arrives in `ExecutionTrace.message`
2. The injector contract's linked `OutputParser` contains `ContractOutputElement` entries
3. Each element's `rule` (regex) is applied against the raw message text
4. `regexGroups` extract named values from regex matches
5. Extracted values are stored in `structuredOutput` under the element's `key` name
6. The element's `type` (ContractOutputType) tags the value for type-based condition matching

### ContractOutputType Enum (22+ types)

File: `openaev-model/src/main/java/io/openaev/database/model/ContractOutputType.java`

| Type | Description |
|---|---|
| Text | Generic text output |
| ActionOutput | Action result text |
| Number | Numeric value |
| Port | Network port number |
| PortsScan | Port scan results |
| IPv4 | IPv4 address |
| IPv6 | IPv6 address |
| Credentials | Username/password pair |
| CVE | CVE identifier |
| Username | Username |
| Email | Email address |
| Share | Network share path |
| File | File path |
| AdminUsername | Administrative username |
| Group | Group name |
| Computer | Computer/hostname |
| PasswordPolicy | Password policy details |
| Delegation | Kerberos delegation info |
| Sid | Windows SID |
| Vulnerability | Vulnerability description |
| AccountWithPasswordNotRequired | Account with no password required |
| AsreproastableAccount | AS-REP roastable account |
| KerberoastableAccount | Kerberoastable account |
| Asset | Asset reference |
| ExpectationSignature | Expectation signature for detection matching |

These types serve dual purposes:
1. **Type-based condition matching**: FILTER conditions can match by type (e.g., "any IPv4 output")
2. **Finding classification**: types like Credentials, CVE, Vulnerability mark security findings
   that appear in the attack path and kill chain visualization

---

## InjectorContract Content Structure

```mermaid
block-beta
    columns 1
    block:contract["Injector Contract"]
        columns 1
        F["Fields (input fields)\ncommand, arguments, file_path, ..."]
        E["Expectations (predefined)\nDETECTION for EDR, PREVENTION for firewall"]
        O["Output Elements (parse rules)\nregex rules -> structured output"]
    end
```

File: `openaev-api/src/main/java/io/openaev/utils/injector_contract/InjectorContractContentUtils.java`

### Contract Content JSON

Each injector contract contains a JSON content structure defining:
- **Fields**: input fields the user fills when creating an inject (command, arguments, file_path, etc.)
- **Expectations**: predefined detection/prevention expectations
- **Output elements**: ContractOutputElement definitions for parsing output

### Key Methods

- `getAllContractOutputs()` -- retrieves all ContractOutputElement entries from an injector contract
- `getDynamicInjectorContractFieldsForInject()` at line 101 -- extracts dynamic fields from
  contract content JSON (the fields shown in the UI when configuring an inject)
- `getPredefinedExpectationNodes()` -- extracts predefined expectations from contract content

---

## From Raw Output to Chaining Data -- 4-Step Pipeline

```mermaid
flowchart LR
    S1["Step 1: Callback\nPOST callback\n-> ExecutionTrace\n(message field)"]
    S2["Step 2: OutputParser\nApply regex rules\n-> structuredOutput\n(typed key-value)"]
    S3["Step 3: State Sync\nWrite to global\nWorkflowState\n-> propagate to\nlocal states"]
    S4["Step 4: Conditions\nEvaluate FILTER\nEvaluate MAPPER\n-> step READY"]

    S1 --> S2 --> S3 --> S4
```

### Step 1: Callback Creates ExecutionTrace

When an external injector calls back:
```
POST /api/injects/execution/callback/{injectId}
Body: {
  "execution_status": "SUCCESS",
  "execution_message": "CORP\\admin\n192.168.1.10\n192.168.1.20",
  "execution_duration": 1500,
  "execution_context_identifiers": ["asset-uuid-123"]
}
```

The callback handler creates an `ExecutionTrace` with:
- `message` = "CORP\\admin\n192.168.1.10\n192.168.1.20" (raw text)
- `status` = SUCCESS
- `identifiers` = ["asset-uuid-123"]

### Step 2: OutputParser Applies Regex Rules

If the injector contract has ContractOutputElements defined:
- Rule `(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})` with type=IPv4, key="ip_addresses"
- Rule `([A-Z]+\\[a-zA-Z0-9_]+)` with type=Username, key="usernames"

These are applied to the raw message, producing:
```json
{
  "ip_addresses": ["192.168.1.10", "192.168.1.20"],
  "usernames": ["CORP\\admin"]
}
```

This JSON is stored in `ExecutionTrace.structuredOutput`.

### Step 3: processOutputAndStateSync() Feeds Chaining

File: `openaev-api/src/main/java/io/openaev/api/chaining/InjectExecutionStep.java`

1. `extractDataFromParsed()` at line 589 reads the `parsed` key from formatted output,
   normalizes values into arrays by key name
2. `buildTypeMappingsFromInject()` at line 1709 creates type mappings:
   `{key: "ip_addresses", type: IPv4, isFinding: false}`
3. `workflowStateService.syncState()` writes entries to WorkflowState global pool
4. `propagateToLocalStates()` pushes values to downstream step local states

### Step 4: Downstream Conditions Evaluate

With data in WorkflowState, downstream step conditions can now evaluate:
- **FILTER** (EQ, port == "445"): checks if a specific value exists in state
- **FILTER** (IS_NOT_NULL, IPv4): checks if any IPv4 output was produced
- **MAPPER** (IPv4 -> target_ip): passes discovered IPs as input to the next step

---

## Two Processing Paths: Agent vs Injector

OpenAEV has two separate processing handlers for execution callbacks. The path taken
depends on whether the callback comes from an **agent** (implant with a registered agent
entity) or an **injector** (external connector like Sliver). They produce structured
output differently.

```mermaid
flowchart TD
    CB["POST /api/injects/execution/callback/{injectId}"]
    CHECK{"agentId present?"}

    subgraph AGENT["Agent Path (AgentExecutionProcessingHandler)"]
        A1["Read execution_message\n(raw text)"]
        A2["extractOutputParsers(inject)\nload Payload -> OutputParser -> ContractOutputElement"]
        A3["computeStructuredOutputFromOutputParsers()\napply regex rules against raw text"]
        A4["structuredOutput = regex results\n{usernames: [...], ip_addresses: [...]}"]
    end

    subgraph INJECTOR["Injector Path (InjectorExecutionProcessingHandler)"]
        I1["Read execution_output_structured\n(pre-parsed JSON string)"]
        I2["mapper.readValue(outputStructured, ObjectNode.class)\nparse JSON directly"]
        I3["structuredOutput = parsed JSON\n{usernames: [...], ip_addresses: [...]}"]
    end

    SHARED["ExecutionTrace.structuredOutput = result\n-> processOutputAndStateSync()\n-> WorkflowState\n-> downstream conditions"]

    CB --> CHECK
    CHECK -- "Yes (implant)" --> A1 --> A2 --> A3 --> A4 --> SHARED
    CHECK -- "No (connector)" --> I1 --> I2 --> I3 --> SHARED
```

### Path A: Agent (Server-Side Regex Parsing)

Used by: OpenAEV's built-in implant and any agent-based executor.

Handler: `AgentExecutionProcessingHandler`

**How it works**:
1. The agent sends `execution_message` with raw stdout/stderr text
2. The handler loads `OutputParser` + `ContractOutputElement` from the inject's Payload
3. Each ContractOutputElement's regex `rule` is applied against the raw message
4. Regex matches are assembled into a JSON `ObjectNode` (the structuredOutput)
5. The structuredOutput is stored on the ExecutionTrace and fed into WorkflowState

**Key characteristics**:
- Parsing logic defined declaratively via regex rules in the database
- Rules can be managed through the Threat Arsenal UI or API
- The connector/agent sends only raw text -- parsing happens on the server
- Requires ContractOutputElement definitions on the contract's Payload

### Path B: Injector (Connector-Side Pre-Parsed Output)

Used by: external injectors (Sliver connector, AI red-team, any external connector).

Handler: `InjectorExecutionProcessingHandler`

**How it works**:
1. The connector parses its own raw output into structured JSON
2. The connector sends the JSON as a string in `execution_output_structured`
3. The handler reads `input.getOutputStructured()` and parses it as ObjectNode
4. If null or blank, processing is skipped (no structured output)
5. The structuredOutput is stored on the ExecutionTrace and fed into WorkflowState

**Key code** (`InjectorExecutionProcessingHandler.processContext()`):
```java
String outputStructured = executionContext.input().getOutputStructured();
if (outputStructured == null || outputStructured.isBlank()) {
    return Optional.empty();  // no structured output -> skip
}
ObjectNode structuredOutput = mapper.readValue(outputStructured, ObjectNode.class);
// dispatch to output processors (findings, expectations, assets)
return Optional.of(structuredOutput);
```

**Key characteristics**:
- Parsing logic lives in the connector code (Go, Python, etc.)
- Full flexibility: connector can use any parsing strategy (regex, JSON parsing, custom logic)
- No server-side ContractOutputElement definitions needed for structured output generation
- Contract still needs `InjectorContractContentOutputElement` entries in its content JSON
  for output processors (findings extraction, expectation matching, asset creation) to work

### Callback JSON for Each Path

**Agent path** (raw text only):
```json
{
  "execution_status": "SUCCESS",
  "execution_message": "CORP\\admin\n192.168.1.10\n445/tcp open",
  "execution_duration": 1500,
  "execution_action": "complete"
}
```

**Injector path** (with pre-parsed structured output):
```json
{
  "execution_status": "SUCCESS",
  "execution_message": "CORP\\admin\n192.168.1.10\n445/tcp open",
  "execution_output_structured": "{\"usernames\":[\"CORP\\\\admin\"],\"ip_addresses\":[\"192.168.1.10\"],\"ports\":[\"445\"]}",
  "execution_duration": 1500,
  "execution_context_identifiers": ["asset-uuid-123"]
}
```

### Comparison

| Aspect | Agent Path (server-side regex) | Injector Path (connector-side parse) |
|---|---|---|
| **Who parses** | OpenAEV server | Connector (Go/Python/etc.) |
| **Parsing config** | ContractOutputElement regex rules in DB | Code in connector |
| **Config via UI** | Yes (Threat Arsenal) | No (requires connector rebuild) |
| **Flexibility** | Limited to regex | Unlimited (any parsing logic) |
| **Maintenance** | Server-side, no connector change | Connector-side, requires rebuild |
| **Contract requirements** | Payload with OutputParser + ContractOutputElements | InjectorContractContentOutputElement in contract content JSON |
| **Output processors** | Automatically dispatched | Dispatched if contract defines output element metadata |
| **For Sliver** | Would need Payload + regex rules added | Connector can parse in Go and send JSON |

### What Output Processors Need

Both paths produce the same `structuredOutput` ObjectNode. But for downstream processing
(findings, expectations, asset creation) to work, the system needs to know the **type** of
each output key. This comes from two sources depending on the path:

- **Agent path**: `ContractOutputElement.type` (from OutputParser on the Payload)
- **Injector path**: `InjectorContractContentOutputElement.type` (from `outputs` in the
  contract content JSON)

Without type metadata, the structured output is stored and fed into WorkflowState (enabling
FILTER and MAPPER conditions), but output processors (finding generation, expectation
signature matching, asset creation) will not activate.

---

## Current State for the Sliver Connector

### What is Stored

The Sliver connector callback sends:
- `execution_status`: SUCCESS or ERROR
- `execution_message`: formatted text with stdout, stderr, exit_code, PID
- `execution_duration`: milliseconds
- `execution_context_identifiers`: [asset_id]

This data is stored in `ExecutionTrace`:
- `message` field: contains the full formatted output text
- `status` field: SUCCESS or ERROR
- `identifiers`: [asset_id]

### What is NOT Stored

- `structuredOutput`: **not populated** -- the Sliver connector's injector contracts do not
  define any `ContractOutputElement` or `OutputParser`
- No regex rules exist to extract typed data from the raw output
- The raw output text is preserved in `message` but is opaque to the chaining engine

### Consequence for Chaining

```mermaid
flowchart LR
    subgraph WITH["WITH output parser"]
        W1["DEPEND_ON: OK\nFILTER: OK\nMAPPER: OK\nFull data flow"]
    end
    subgraph WITHOUT["WITHOUT parser (Sliver today)"]
        W2["DEPEND_ON: OK\nFILTER: NO\nMAPPER: NO\nSequential only"]
    end
```

Without `structuredOutput`:
- WorkflowState receives no data from Sliver inject executions
- FILTER conditions on output data: cannot evaluate (no data in state)
- MAPPER conditions passing output values: cannot map (no structured output)
- Only DEPEND_ON (sequential step ordering) works for Sliver-based chain scenarios

### Path to Enabling Data Flow

Two options to enable full chaining data flow for Sliver injects:

1. **Server-side regex (Agent path)**: add `ContractOutputElement` definitions with regex
   rules to the Sliver contracts' Payload. The server parses raw output automatically.

2. **Connector-side parsing (Injector path)**: the Sliver connector parses output in Go
   and sends it via `execution_output_structured` in the callback JSON. The server uses
   the pre-parsed JSON directly -- no regex rules needed.

Both options require no changes to the OpenAEV core. Option 2 is recommended for the
Sliver connector because it gives full parsing flexibility in Go.

See `06-dynamic-data-analysis.md` for detailed recommendations and the two processing
paths documentation.
