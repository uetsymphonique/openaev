# Scenario Builder UI (Frontend)

> Research document: frontend components for building chain scenario logic paths in OpenAEV.
>
> Date: 2026-11-25

---

## Overview

The chain scenario logic builder is a visual editor built with React Flow. It provides a
canvas-based interface for designing attack chains: adding action nodes (injects), creating
event edges (conditions), and configuring data flow between steps.

Location: `openaev-front/src/admin/components/chaining/logic/`

The directory contains 36 files implementing the visual graph editor, condition configuration
UI, and output linking.

---

## UI Layout Overview

```mermaid
flowchart TD
    subgraph Canvas["Logic Builder Canvas"]
        A["Action A (CMD)\nnmap..."]
        B["Action B (CMD)\nsmbclient"]
        C["Action C (PSH)\n{ip}"]
        D["Action D (Assembly)\nMimikatz"]

        A -- DEPEND_ON --> B
        B -- MAPPER --> C
        A -- "FILTER(Port==445)" --> D
    end

    subgraph Drawer["Side Drawer: Action Configuration"]
        CFG["Title: SMB Enumeration\nContract: openaev_sliver_execute_cmd\nTargets: WORKSTATION-01\nContent: command = smbclient -L //{ip}\n---\nOutput Links:\n{ip} <-- Action A :: IPv4"]
    end
```

## Component Architecture

### Main Components

#### Logic.tsx
- Main logic view component
- Renders the React Flow canvas with action nodes and event edges
- Entry point for the visual chain builder
- Manages the overall graph state (nodes, edges, selections)

#### LogicGraph.tsx
- React Flow graph rendering component
- Handles node/edge rendering, zoom, pan, and interaction events
- Delegates to custom node and edge components in `chaining_flow/`

#### layout.ts
- Layout algorithms for auto-positioning nodes and edges
- Computes node positions based on dependency relationships
- Prevents visual overlap in complex chains

---

## Type Definitions

### types.ts

Key interfaces used throughout the logic builder:

**ActionDetailData**: inject configuration data for creating/updating an action
```typescript
{
  inject_title: string;
  inject_injector_contract: string;
  inject_injector?: string;
  inject_assets: string[];
  inject_asset_groups: string[];
  inject_teams: string[];
  inject_all_teams: boolean;
  inject_documents: InjectDocumentInput[];
  inject_content: Record<string, unknown>;
  inject_field_links: Record<string, FieldLink>;
  contract_fields: ContractElement[];
}
```

**ActionMeta**: extended node metadata stored in React state for form pre-population
```typescript
{
  inject_title: string;
  inject_description: string;
  inject_injector_contract?: string;
  inject_injector?: string;
  inject_payload_type?: string;
  inject_payload_collector_type?: string;
  inject_content: Record<string, unknown>;
  inject_attack_patterns_ids: string[];
  inject_kill_chain_phase_ids: string[];
  inject_assets: string[];
  inject_asset_objects: EndpointOutput[];
  inject_asset_groups: string[];
  inject_teams: string[];
  inject_all_teams: boolean;
  inject_documents: InjectDocumentInput[];
  step_condition_ids: string[];
  step_conditions: MapperConditionRow[];
  step_output_types: string[];
  contract_fields: ContractElement[];
}
```

Notable fields:
- `step_conditions`: MAPPER condition rows linking this step's inputs to upstream outputs
- `step_output_types`: the ContractOutputType values this step's contract produces
- `inject_field_links`: maps input field names to source step/output key pairs

**EventMeta**: event (condition tree) metadata
```typescript
{
  eventId: string;
  formData: EventFormData;
}
```

### primitive-types.ts
- Frontend primitive type definitions used in condition configuration
- Aligns with backend PrimitiveType for type-safe condition key matching

---

## Drawer Components (drawer/)

Side drawer for configuring actions (injects) in the chain.

### ConfigureActionDetail

```mermaid
graph TD
    subgraph DRAWER["ACTION CONFIGURATION"]
        T["Title and description"]
        IC["Select injector contract\nSliver CMD / Sliver PSH / ..."]
        TGT["Select targets\nassets, asset groups, teams"]
        CT["Content (fields from contract)\nCommand / Arguments"]
        LINKS["Field output links\n{ip} <- Action A :: IPv4\n{user} <- Action B :: Username"]
        ATK["Attack patterns (MITRE ATT&CK)"]
    end
```

- Main drawer component for editing an action's (inject's) details
- Renders the inject configuration form with sections for:
  - Title and description
  - Injector contract selection (which injector and which contract to use)
  - Target selection (assets, asset groups, teams)
  - Content fields (dynamic fields from the contract: command, arguments, file_path, etc.)
  - Field output links (MAPPER connections to upstream step outputs)
  - Attack patterns and kill chain phase association

### AddActionList
- List of available actions (injects) that can be added to the chain
- Filtered by injector type and contract availability
- Shows contract name, injector name, and platform compatibility
- User selects a contract to add a new action node to the canvas

### FieldOutputLink
- UI for linking output fields between steps
- Allows mapping output from step A to input of step B
- Visual representation of MAPPER conditions

The `FieldLink` type tracks:
- Source step: which upstream step produces the output
- Source output key: which output key from the source step
- Target field: which input field on the current step receives the value

When a user creates a FieldOutputLink:
1. The UI shows available output types from upstream steps (via OutputProvidersContext)
2. User selects source step + output key
3. User selects the target input field on the current step
4. This creates a MAPPER condition in the backend condition tree

---

## Event Components (events/)

UI components for configuring conditions (events) between steps.

### EventCreationForm

```mermaid
graph TD
    subgraph EVENT["CREATE EVENT (CONDITIONS)"]
        ROOT["Type: AND"]
        C1["Condition 1: DEPEND_ON\nStep A: nmap scan"]
        C2["Condition 2: EQ\nKey: Port, Value: 445"]
        C3["Condition 3: IS_NOT_NULL\nKey: IPv4"]
        ADD["+ Add condition / + Add sub-group"]
        ROOT --> C1
        ROOT --> C2
        ROOT --> C3
    end
```

- Form for creating and editing events (condition trees)
- Supports AND/OR grouping and condition type selection
- Each event represents a set of conditions that gate a step's execution
- The form builds the condition tree structure that maps to the backend Condition entity

### EventConditionRow
- Single condition row in the event form
- Renders:
  - Key selector: which WorkflowState key to evaluate
  - Condition type dropdown: EQ, NEQ, GT, GTE, LT, LTE, IN, NIN, IS_NULL, IS_NOT_NULL
  - Value input: the comparison value
- For DEPEND_ON type: shows step dependency selector (pick which upstream step to wait for)

### ConditionGroupBuilder
- UI for building nested AND/OR condition groups
- Visual tree builder that maps to the backend Condition entity tree structure
- Users can nest groups: AND(condition1, OR(condition2, condition3))
- Each level adds a logical operator node with child conditions

---

## Flow Components (chaining_flow/)

React Flow custom nodes and edges for the visual graph.

### Custom Nodes

**ActionNode**: represents a step (inject) in the chain
- Shows inject title, injector type icon, execution status indicator
- Click to open the ConfigureActionDetail drawer
- Drag to reposition on the canvas
- Connection handles for creating edges (conditions) between nodes

### Custom Edges

**ConditionEdge**: represents conditions between steps
- Shows condition summary on the edge label (e.g., "DEPEND_ON Step A" or "IPv4 IS_NOT_NULL")
- Click to edit the condition configuration
- Color/style indicates condition type (dependency, filter, mapper)

---

## Output Providers

```mermaid
flowchart TD
    SA["Step A\nContract outputs: IPv4, Username"]
    CTX["OutputProvidersContext computes:\nStep B can access IPv4 and Username from Step A"]
    SB["Step B\nFieldOutputLink shows available outputs"]
    SEL["User selects:\nIPv4 from Step A -> target_ip field on Step B"]
    MAP["Backend creates MAPPER condition from this link"]

    SA --> CTX --> SB --> SEL --> MAP
```

### OutputProvidersContext.tsx
- React context providing available outputs from upstream steps
- Computed from the graph topology: for each step, tracks all reachable upstream steps and
  their output types
- Used by FieldOutputLink to show which outputs are available for MAPPER conditions

### useOutputProviders.ts
- Hook for consuming the output provider context
- Returns available output types for a given step based on its upstream dependencies
- Each output type comes from the ContractOutputType enum of upstream steps' contracts
- Example: if Step A uses a contract that outputs IPv4 and Username, Step B can link to those

---

## UI-to-Backend Mapping

| UI Concept | Backend Entity/Field |
|---|---|
| Action (canvas node) | Step entity + linked Inject |
| Event (canvas edge) | Condition tree (AND/OR root with DEPEND_ON/FILTER leaves) |
| Field Link | MAPPER condition (key=source output, value=target field, mappingType) |
| Output Type badge | ContractOutputType from inject's injector contract |
| Step dependency arrow | DEPEND_ON condition (value = step template ID of upstream step) |
| Condition group | AND/OR Condition with conditionChildren |
| Condition row | Leaf Condition (EQ, NEQ, GT, etc.) with key, keyTypes, value |

---

## Logic Path Design Workflow in UI

### 1. Add Actions
User adds action nodes to the canvas by selecting injector contracts from the AddActionList.
Each action represents an inject that will be dispatched during the chain execution.

### 2. Configure Actions
For each action, user opens the ConfigureActionDetail drawer to set:
- Target assets/teams
- Content fields (command text, arguments, file paths, etc.)
- Attack patterns (MITRE ATT&CK technique references)

### 3. Create Events (Conditions)
User creates conditions between actions by drawing edges or using the event creation form:

**Simple dependency**: Step B depends on Step A completing
- Creates a DEPEND_ON condition with Step A's template ID as value

**Data-based branching**: Step B runs only if Step A's output matches criteria
- Creates a FILTER condition tree (e.g., AND(DEPEND_ON(A), EQ(Port, "445")))
- Step B runs only after Step A completes AND port 445 was found

**Dynamic data passing**: Step A's output feeds into Step B's input
- Creates a MAPPER condition via FieldOutputLink
- Maps source output key (e.g., IPv4 from Step A) to target field (e.g., target_ip on Step B)
- When Step B runs, the mapped value is injected into its inject content

### 4. Save and Execute
The visual graph is persisted as:
- Step templates with inject configuration
- Condition trees linking steps
- WorkflowState configuration for the workflow

When the workflow runs, the chaining engine evaluates the saved conditions to determine
execution order and data flow.

---

## Relationship to Backend Components

```mermaid
flowchart LR
    subgraph FE["Frontend (React Flow)"]
        LG[LogicGraph canvas]
        AN[ActionNode]
        CE[ConditionEdge]
        FOL[FieldOutputLink]
        OPC[OutputProvidersContext]
        ECF[EventCreationForm]
    end
    subgraph BE["Backend (Java)"]
        WF[Workflow entity]
        SI[Step + Inject]
        CT[Condition tree]
        MC[MAPPER condition]
        COT[ContractOutputType]
        COND[Condition entity]
    end
    LG <--> WF
    AN <--> SI
    CE <--> CT
    FOL <--> MC
    OPC <--> COT
    ECF <--> COND
```

The frontend builds the visual representation. The backend stores the entity model and
executes the chain via the chaining engine (ConditionService, StepService, QueueChainingService).
