# Backend Patches

> All patches applied to the OpenAEV codebase for the Sliver C2 integration lab.
>
> These are **lab-only dev patches** -- not intended for production merge.
> They fix crashes and unlock EE-gated features needed to test the external injector pipeline.
>
> Date: 2026-11-24 (patches 1-8), 2026-11-25 (patch 9)

---

## Overview

| # | File | Category | Summary |
|---|---|---|---|
| 1 | `EnterpriseEditionService.java` | EE bypass | Always return license active + validated |
| 2 | `InjectHelper.java` | NPE fix | Atomic testing has no exercise |
| 3 | `InjectsExecutionJob.java` | NPE fix | External injector content has no `expectations` node |
| 4 | `AttackPathExecutionIngestionService.java` | NPE fix | External injector content has no `target_selector` node |
| 5 | `ConditionService.java` | Bug fix | DEPEND_ON not found inside AND root (see [04-test-report.md](04-test-report.md)) |
| 6 | `logback-spring.xml` | Debug | Chaining service DEBUG logging |
| 7 | `docker-compose.yml` | Infra | ES heap 2G->1G, docker profiles for optional services |
| 8 | `vite.config.ts` | Frontend | `host: true` for VM network access |
| 9 | `AssetDetail.tsx` | Frontend | Display `asset_metadata` on endpoint detail page |

---

## 1. EE Bypass -- EnterpriseEditionService.java

**File**: `openaev-api/src/main/java/io/openaev/ee/EnterpriseEditionService.java`

**Why**: The lab runs OpenAEV Community Edition. Scenarios, exercises, and the chaining engine
are EE-gated features. Without this patch, `@AccessControl(isEnterpriseEdition = true)` endpoints
return 403 and the inject pipeline cannot be tested end-to-end.

**What changed**:

```java
// --- isLicenseActive(): always return true ---
// Before:
public boolean isLicenseActive(License license) {
    return isLicenseActiveAt(license, Instant.now());
}
// After:
public boolean isLicenseActive(License license) {
    return true;
}

// --- isEnterpriseLicenseInactive(): always return false ---
// Before:
public boolean isEnterpriseLicenseInactive(License license) {
    return !isLicenseActive(license);
}
// After:
public boolean isEnterpriseLicenseInactive(License license) {
    return false;
}

// --- getEnterpriseEditionLicenseInfo() catch block: set enterprise + validated ---
// Before:
License license = new License();
license.setLicenseByConfiguration(false);
return license;
// After:
License license = new License();
license.setLicenseByConfiguration(false);
license.setLicenseEnterprise(true);
license.setLicenseValidated(true);
return license;
```

Three changes work together:
- `isLicenseActive` -> `true`: EE API endpoints pass the `AccessControlAspect` check
- `isEnterpriseLicenseInactive` -> `false`: frontend EE feature gates open
- Catch block sets `licenseEnterprise=true` + `licenseValidated=true`: when no license PEM
  exists (lab has none), the catch block fires. Without these flags the frontend
  `useEnterpriseEdition().isValidated` check hides EE UI elements.

---

## 2. NPE Fix -- InjectHelper.getInjectTeams()

**File**: `openaev-api/src/main/java/io/openaev/helper/InjectHelper.java`

**Why**: When an atomic testing is launched (`POST /api/atomic-testings/{id}/launch`), the inject
has no parent exercise. The original code called `inject.getExercise().getTeams()` unconditionally,
which throws NPE on `null.getTeams()`.

**Trigger**: Any atomic testing launch with the Sliver connector (or any external injector).

**What changed**:

```java
// Before: assumes exercise always exists
private List<Team> getInjectTeams(@NotNull final Inject inject) {
    Exercise exercise = inject.getExercise();
    if (inject.isAllTeams()) {
        exercise.getTeams().forEach(team -> Hibernate.initialize(team.getUsers()));
        return exercise.getTeams();
    } else {
        inject.getTeams().forEach(team -> Hibernate.initialize(team.getUsers()));
        return inject.getTeams();
    }
}

// After: null-safe -- atomic testing falls back to inject's own teams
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

---

## 3. NPE Fix -- InjectsExecutionJob (expectations null)

**File**: `openaev-api/src/main/java/io/openaev/scheduler/jobs/InjectsExecutionJob.java`

**Why**: The time-based scheduler resolves inject dependencies before dispatching. It reads
`inject.getContent().get("expectations")` and iterates `.elements()`. External injector contracts
(like Sliver's) do not include an `expectations` key in their content JSON -- the content is
`{"command": "whoami", "arguments": ""}`. The `.get("expectations")` returns `null`, and
`.elements()` on null throws NPE.

**Trigger**: Any time-based exercise/scenario running an inject from an external injector
(Sliver, or any custom injector whose contract content lacks `expectations`).

**What changed**:

```java
// Before: no null check -- NPE when expectations missing
StreamSupport.stream(
    Spliterators.spliteratorUnknownSize(
        injectDependency.getCompositeId().getInjectParent()
            .getContent().get("expectations").elements(), 0),
    false)

// After: null-safe -- empty list when no expectations node
JsonNode expectationsNode =
    injectDependency.getCompositeId().getInjectParent().getContent().get("expectations");
List<String> availableKeys = new ArrayList<>(
    expectationsNode == null
        ? List.of()
        : StreamSupport.stream(
                Spliterators.spliteratorUnknownSize(expectationsNode.elements(), 0), false)
            .map(jsonNode -> { ... })
            .toList());
```

---

## 4. NPE Fix -- AttackPathExecutionIngestionService (target_selector null)

**File**: `openaev-api/src/main/java/io/openaev/service/attackpath/ingestion/AttackPathExecutionIngestionService.java`

**Why**: After an inject completes, the attack path ingestion service builds execution nodes.
For non-atomic injects it reads `inject.getContent().get("target_selector").asText()`.
External injector contracts have no `target_selector` field -- NPE on `.asText()`.

**Trigger**: Any completed inject from an external injector that triggers attack path ingestion
(scenarios and exercises, not atomic testings).

**What changed**:

```java
// Before: assumes target_selector always exists
String targetSelector = inject.getContent().get("target_selector").asText();

// After: null-safe -- fall back to first asset
JsonNode targetSelectorNode = inject.getContent().get("target_selector");
if (targetSelectorNode == null) {
    if (inject.getAssets().isEmpty()) return null;
    target = inject.getAssets().getFirst().getId();
    return AttackPathIds.executionNode(inject.getId(), target, inject.getInjector().getId());
}
String targetSelector = targetSelectorNode.asText();
```

---

## 5. Bug Fix -- ConditionService (chaining engine DEPEND_ON)

**File**: `openaev-api/src/main/java/io/openaev/service/chaining/ConditionService.java`

Two bugs prevented DEPEND_ON conditions from working in the chaining engine.
Full analysis and test results are in [04-test-report.md](04-test-report.md).

**Bug A -- Recursive DEPEND_ON collection**: The conditions API wraps every DEPEND_ON inside
an AND root (linked to the step via `conditions_steps`). `checkCondition` only checked
top-level conditions for DEPEND_ON, never finding the nested child. All steps passed the
depend-on gate immediately (ran simultaneously).

```java
// Before: only top-level
List<Condition> dependOnConditions =
    conditionTemplate.stream().filter(conditionUtils::isDependOnCondition).toList();

// After: recursive extraction
List<Condition> dependOnConditions =
    conditionTemplate.stream().flatMap(c -> collectDependOnConditions(c).stream()).toList();
```

New helper:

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

**Bug B -- DEPEND_ON passthrough in filter tree**: The AND root entered the filter pass.
It recursed into the DEPEND_ON child, which has no keyTypes/key. `resolveAllFilterValues()`
returned empty, `anyMatch()` on empty stream returned false -- step permanently blocked.

```java
// Added at the top of isFilterTreeSatisfied():
if (condition.getType() == ConditionType.DEPEND_ON) {
    return true;
}
```

---

## 6. Dev Environment Changes

### logback-spring.xml

**File**: `openaev-api/src/main/resources/logback-spring.xml`

Added DEBUG logging for the chaining service package to trace step lifecycle events:

```xml
<logger name="io.openaev.service.chaining" level="DEBUG" />
```

### docker-compose.yml

**File**: `openaev-dev/docker-compose.yml`

Two changes:

1. **ES heap 2G -> 1G**: PurpleLab VM has limited RAM. Single-node dev ES works fine with 1G.

2. **Docker profiles for optional services**: The default `docker compose up -d` was starting
   test databases, pgAdmin, Kibana, XTM composer, and the Linux agent -- none needed for
   day-to-day backend development. Moved them behind profiles:

   | Profile | Services |
   |---|---|
   | `test` | test-pgsql, test-minio, test-elasticsearch, test-kibana |
   | `debug` | dev-kibana, dev-pgadmin |
   | `xtm` | xtm-composer, rsa-key-generator |
   | `agent` | linux-oaev-agent |

   Plain `docker compose up -d` now starts only the 4 core services (pgsql, elasticsearch,
   rabbitmq, minio). To start optional services: `docker compose --profile test up -d`.

### vite.config.ts

**File**: `openaev-front/vite.config.ts`

Added `host: true` to the Vite dev server config so the frontend is accessible from the
host machine (Windows) at `http://192.168.56.7:3001` instead of only `localhost:3001`.

### package.json

**File**: `openaev-front/package.json`

Trivial: added missing trailing newline (POSIX compliance).

---

## 9. Frontend -- AssetDetail Metadata Section

**File**: `openaev-front/src/admin/components/assets/asset/AssetDetail.tsx`

**Why**: The connector syncs 13-15 metadata key-value pairs per Sliver implant into
`asset_metadata` (transport, PID, UUID, filename, version, locale, etc.). The backend stores
them and returns them in the API response, but the UI had no section to display arbitrary
metadata for HOST endpoints. Only cloud assets rendered metadata fields (hardcoded
`cloud_account_id` and `cloud_resource_id`).

**What changed**: Added a full-width "Metadata" section between the Network/Asset groups row
and the Agents section. It renders a 3-column grid of all `asset_metadata` entries (key + value).
Only shown when `asset_metadata` has at least one entry.

```tsx
{asset.asset_metadata && Object.keys(asset.asset_metadata).length > 0 && (
  <SectionBlock title={t('Metadata')}>
    <Box sx={{ display: 'grid', gridTemplateColumns: 'repeat(3, 1fr)', gap: 2 }}>
      {Object.entries(asset.asset_metadata).map(([key, value]) => (
        <Box key={key}>
          <Typography variant="body2" sx={{ color: 'text.secondary', mb: 0.5 }}>
            {key}
          </Typography>
          <Typography variant="body2">{String(value ?? '-')}</Typography>
        </Box>
      ))}
    </Box>
  </SectionBlock>
)}
```

No backend changes needed -- `asset_metadata` already exists in `EndpointOverviewOutput`.

---

## Reproducing

To apply all patches from scratch, check out the base commit and apply the diff:

```bash
cd /home/ubuntu/purple-lab/openaev/openaev
git diff HEAD > /tmp/sliver-lab-patches.diff

# On a fresh checkout:
git apply /tmp/sliver-lab-patches.diff
```

To revert all patches:

```bash
git checkout -- .
```
