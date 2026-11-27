# Sliver C2 Integration

> Integration of [Sliver](https://github.com/BishopFox/sliver) C2 framework with
> OpenAEV (Breach & Attack Simulation) via an external Go connector.
>
> Status: Phase 1-3 (MVP) complete, E2E verified 2026-11-24. Phase 4 (agent sync) complete 2026-11-25.

---

## Documents

| # | File | Content |
|---|---|---|
| 1 | [01-environment.md](01-environment.md) | Lab topology, OpenAEV services, Sliver server build/run, listeners, implants, troubleshooting |
| 2 | [02-connector.md](02-connector.md) | Injector pattern, connector build/config/run, 5 contracts, chaining mode, atomic testing, roadmap |
| 3 | [03-api-reference.md](03-api-reference.md) | 21 API pitfalls by category, contract_id deep dive, quick reference table |
| 4 | [04-test-report.md](04-test-report.md) | ConditionService bugs + fixes, test v3 (partial), v4 (CMD chain), v5 (mixed contracts via scenario launch) |
| 5 | [05-api-cookbook.md](05-api-cookbook.md) | Step-by-step curl examples: atomic testing, chaining scenario, time-based scenario, time-based exercise, chaining exercise, cleanup, cheat sheet |
| 6 | [06-patches.md](06-patches.md) | All backend patches: EE bypass, 3 NPE fixes, chaining engine DEPEND_ON fix, dev environment changes |

## Scripts

| File | Purpose |
|---|---|
| [scripts/validate-cookbook.sh](scripts/validate-cookbook.sh) | End-to-end validation of all 5 cookbook modes (atomic testing, chaining scenario, time-based scenario, time-based exercise, chaining exercise) with cleanup |

## Architecture

```
  OpenAEV (Java/Spring)         sliver-connector (Go)         Sliver Server
  --------------------         ----------------------         -------------
  POST /api/injectors  ------> Register + get RabbitMQ info
  RabbitMQ queue       ------> Subscribe, receive injects
                                Parse contract + content
                                Match asset -> session  -----> gRPC: Execute/PSH/ASM/SLD/SHC
                                                        <----- Response (stdout, exit_code)
  PUT callback         <------ Report result
  Chaining engine              (next step unlocked)

  Agent sync (Phase 4):
  POST /agentless/upsert <----- Events stream (real-time)  <-- gRPC: Events()
  (endpoint created/      <----- Poll loop (60s heartbeat)  <-- gRPC: GetSessions/GetBeacons
   updated in OpenAEV)           Ifconfig (per session)     <-- gRPC: Ifconfig()
```

## Contracts

| Contract ID | Sliver RPC | MITRE | Content key fields |
|---|---|---|---|
| `openaev_sliver_execute_cmd` | `Execute` | T1059.003 | `command`, `arguments` |
| `openaev_sliver_execute_psh` | `Execute` (powershell) | T1059.001 | `script` |
| `openaev_sliver_execute_assembly` | `ExecuteAssembly` | T1620 | `file_path`, `arguments`, `process` |
| `openaev_sliver_sideload` | `Sideload` | T1620 | `file_path`, `entry_point`, `arguments`, `process` |
| `openaev_sliver_shellcode` | `ExecuteShellcode` | T1620 | `file_path`, `pid`, `rwx_pages` |

## Scope

**Done (Phase 1-3)**:
- Sliver mTLS connection
- OpenAEV injector registration + RabbitMQ consumer
- 5 contract dispatch (CMD, PSH, ASM, SLD, SHC) with auto-Donut
- Callback result reporting
- Chaining engine DEPEND_ON fix + E2E verification

**Done (Phase 4)**:
- Agent sync: sessions + beacons -> OpenAEV endpoints via agentless/upsert API
- Real-time Events stream + 60s poll heartbeat
- Per-session Ifconfig RPC for rich IP/MAC data
- Instance ID keying (multiple implants per host supported)

**Not started (Phase 5)**:
- Additional contracts (upload, download, shell)
- MinIO logo upload for injector
