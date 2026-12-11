# macOS daemon review and remediation plan

Reviewed: **2026-09-13**. Scope: the checked-in implementation, not a deployed installation.

## Executive assessment

**The macOS offload feature is not currently usable through the normal application path and is not ready for dependable unattended operation.** Three independent blockers precede actual encoding:

1. The worker entrypoint imports an `ENCODER_TEST_CACHE` symbol that no longer exists.
2. Worker and backend HTTP clients do not send the API key now required by the daemon.
3. Offload requires a VideoToolbox encoder name, but API schemas reject those names and the UI/local discovery do not offer them.

Fixing only these blockers would expose additional failures: size-target jobs can succeed with oversized outputs, incomplete responses can become successful Celery tasks, cancellation does not own the remote process, and installation does not reliably provision launchd or a matching container connection.

**Recommendation:** keep native offload explicitly experimental/disabled until the connection, lifecycle, and output-integrity gates below pass. Preserve CPU execution as the supported alternative; do not remove daemon authentication or broaden the listening interface to make a connection test pass.

This document inventories issues found in the review, not a guarantee that every possible defect has been discovered. No implementation changes are included.

## Scope, evidence, and current security baseline

Reviewed:

- `daemon/8mb-daemon.py`, `install.sh`, `uninstall.sh`, and `requirements.txt`.
- Worker dispatch, progress, completion, hardware detection, startup tests, and Celery configuration.
- Backend daemon settings/status, encoding schemas, capability caches, and relevant frontend selectors/settings.
- Compose configuration, README installation instructions, and CI/test coverage.

All source references below are **repository-root-relative** and use line numbers from this snapshot. Paths proposed in the implementation plan do not yet exist unless explicitly identified as current files.

Evidence labels:

- **Confirmed:** directly established from current source; does not imply a live production reproduction.
- **Reproduced:** additionally exercised with isolated in-memory checks/mocked dependencies during this review.
- **Conditional risk:** a concrete missing safeguard with deployment/runtime-dependent consequences; not a demonstrated exploit or live failure.

Validation performed:

- Shell syntax checks passed for both daemon scripts; daemon Python parsed successfully.
- Isolated checks reproduced missing client authentication, the worker-entrypoint import failure, incomplete-stream acceptance, size-check bypass, premature completion progress, and missing process cleanup on stream closure.
- Isolated daemon checks accepted arbitrary codec/negative numeric fields, rejected fractional FPS under installed Pydantic **2.12.5**, and showed that changing `target_size_mb` alone produces identical commands.
- Mocked missing host executables did not stop health from reporting `ok` and both VideoToolbox codecs.
- Static symlink escape and wrong API key were correctly rejected. Plist-template checks reproduced XML failure for an `&` in a path.
- Backend/configuration checks reproduced the failing save operation, configuration precedence mismatch, and acceptance of an unhealthy JSON health response as connected.
- Checks used locally available libraries and mocks, not a clean installation of repository dependency manifests. Temporary harnesses were not added as regression tests.

Not performed: dependency installation, service installation/restart, launchd/TCC tests, Docker builds/networking, Redis/Celery integration, actual FFmpeg encodes, browser tests, or a dependency advisory audit. FFmpeg, ffprobe, pytest, Docker, and ShellCheck were unavailable in the review environment's PATH/import checks. The directory is not recognized as a Git repository, so no commit identifier or Git diff/status is available.

### Important corrections to the older `REVIEW_ROADMAP.md`

Do not copy the older daemon findings forward unchanged:

- The daemon **now requires** `DAEMON_API_KEY`, `DAEMON_INPUT_ROOT`, and `DAEMON_OUTPUT_ROOT` at startup (`daemon/8mb-daemon.py:20–32`).
- `/health` and `/encode` require `X-API-Key`; the entrypoint binds **127.0.0.1**, not all interfaces (`:34–39,60–61,132–133,252–255`).
- Paths are canonicalized with `realpath` and checked against separate input/output roots (`:137–161`). Ordinary traversal/static symlink escapes are not the previously reported unrestricted read/write vulnerability.
- Worker dispatch now excludes trim and audio-only requests from offload (`worker/app/tasks.py:290–301`). These features are unsupported remotely, but are **not silently discarded** in that dispatch path.
- Backend output storage names now use task IDs (`backend-api/app/deps.py:204–208`). Remaining collision concerns below concern retries/redelivery/direct daemon requests, not the old customizable-filename collision.
- Deployment `.env` writes are now deliberately blocked; the remaining daemon settings UI still offers a save operation that cannot work.
- CI now includes Linux tests and a CPU image smoke test. It still does not exercise native macOS offload.

Residual filesystem races and referenced-media risks are discussed separately; they do not invalidate these improvements.

## Prioritized issue register

Priority is delivery urgency, not a CVSS score: **P0** blocks any supported end-to-end release; **P1** is required before reliable/safe unattended use; **P2** completes behavioral/operational parity; **P3** is polish.

| ID | Priority | Finding | Evidence |
| --- | --- | --- | --- |
| M01 | P0 | Worker entrypoint imports a removed cache symbol | Reproduced |
| M02 | P0 | No authenticated daemon client or complete credential provisioning | Confirmed; client headers reproduced |
| M03 | P0 | No selectable/accepted route to VideoToolbox offload | Confirmed |
| M04 | P1 | EOF/plain validation errors can become task success | Reproduced |
| M05 | P1 | Cancellation/disconnect/timeout do not own remote process lifetime | Confirmed; generator cleanup reproduced |
| M06 | P1 | No host admission limits, idempotency, or exclusive output ownership | Confirmed omissions; duplicate/race impact conditional |
| M07 | P1 | Target-size enforcement is bypassed | Reproduced |
| M08 | P1 | Human stderr parsing buffers progress and can exceed line limits | Reproduced parser behavior |
| M09 | P1 | Partial files are final-path writes; completion verification is weak | Confirmed; premature done-phase reproduced |
| M10 | P1 | Daemon options are insufficiently validated | Reproduced |
| M11 | P1 | Host file/process trust boundary remains too broad for untrusted media | Conditional risks |
| M12 | P1 | Health claims untested hardware readiness and performs slow inventory | Confirmed; false readiness reproduced |
| M13 | P2 | Remote runtime failure has no controlled local fallback | Confirmed |
| M14 | P2 | Encoding option semantics differ across executors | Confirmed; selected schema/command checks reproduced |
| M15 | P2 | History, result metadata, task state, and ETA are incomplete | Confirmed |
| M16 | P1 | LaunchAgent cannot reliably find Homebrew FFmpeg | Confirmed configuration gap; live failure untested |
| M17 | P1 | Installation/media-root layout does not solve TCC/shared-mount access | Conditional deployment failure |
| M18 | P1 | Container-to-loopback transport is assumed rather than supported/tested | Conditional deployment failure |
| M19 | P1 | Installer misses directory creation, XML escaping, and input validation | Confirmed; malformed plist reproduced |
| M20 | P1 | Upgrade rotates credentials and mutates the active installation in place | Confirmed |
| M21 | P1 | Secret permissions and transfer/rotation policy are incomplete | Confirmed omission; exposure conditional |
| M22 | P2 | Launch/uninstall failures are hidden; login-session semantics undocumented | Confirmed |
| M23 | P2 | Shared unbounded logs and discarded encode diagnostics impede operation | Confirmed |
| M24 | P1 | README cannot start the daemon or provision the full connection | Confirmed |
| M25 | P2 | Settings save/test/display do not describe the effective connection | Reproduced/source-confirmed |
| M26 | P2 | Daemon-status endpoint is public, permissive, and unbounded | Confirmed; abuse impact conditional |
| M27 | P2 | Capabilities can remain stale and contradict daemon status | Confirmed |
| M28 | P2 | Python/FFmpeg/dependency support contract is undefined | Confirmed |
| M29 | P2/P3 | Host telemetry is incomplete/misclassified | Confirmed |
| M30 | P1 | No automated daemon contract/install/macOS acceptance coverage | Confirmed |

## Detailed findings and proposed fixes

### M01 — Worker startup fails before daemon use

**Evidence:** `worker/app/worker.py:20–25,51–54` imports and updates `ENCODER_TEST_CACHE`; `worker/app/tasks.py:28–32` has no such symbol. Normal task discovery includes `worker.worker` (`worker/app/celery_app.py:11–16`). Importing the actual entrypoint with external services mocked reproduced `ImportError: cannot import name 'ENCODER_TEST_CACHE' from 'worker.tasks'`.

This also affects CPU/NVIDIA work. `DISABLE_STARTUP_TESTS` cannot help because the import occurs first.

**Fix:** finish the cache-ownership migration. Reconcile startup/on-demand tests with the authoritative Redis-backed capability state instead of adding an unused dictionary just to silence the import.

**Acceptance:** import the real entrypoint and discover all existing task names with startup tests disabled; test background/on-demand results reaching the same authoritative store and consumers.

### M02 — Authentication is implemented only on the server

**Evidence:** `daemon/8mb-daemon.py:20–39,60–61,132–133`; worker clients at `worker/app/tasks.py:51–58,78–81`; backend health at `backend-api/app/routers/system.py:329–332`; installer at `daemon/install.sh:49–51,86–87,109`.

Both worker requests and the backend health request omit `X-API-Key`. The installer generates a key for the host only and recommends an unauthenticated curl. Health rejection is silently classified as unavailable; even fixing health alone leaves encode unauthenticated. Current response status for missing headers can vary with the unconstrained FastAPI version; an incorrect key explicitly receives 403.

**Fix:** create one documented server-side client configuration: enabled flag, effective URL, credential source, and timeout policy. Send the header on every authenticated operation, including future cancel/status calls. Provision the same secret into backend and worker, without browser exposure. Distinguish auth failure from reachability/encoder failure. Do not forward credentials to redirected/unapproved destinations.

**Acceptance:** real ASGI contract tests for correct/missing/wrong/rotated keys on health and encode; verify container recreation preserves working credentials and logs/status/task payloads do not disclose them.

### M03 — Normal API/UI requests cannot select the offload branch

**Evidence:** offload requires `video_codec.endswith('_videotoolbox')` (`worker/app/tasks.py:288–301`). API/default/preset schemas exclude both names (`backend-api/app/models.py:20,70,84–104`). Advanced and batch filter a fixed CPU/NVENC list (`frontend/src/routes/advanced/+page.svelte:304–325,398–420`; `frontend/src/routes/batch/+page.svelte:183–201`). Detection/priorities/tests are local NVIDIA/CPU only (`worker/app/constants.py:29–49`; `worker/app/hw_detect.py:95–123`; `worker/app/startup_tests.py:290–302`).

A healthy daemon cannot make an ordinary H.264/HEVC selection offload: that branch is not chosen for generic CPU/NVENC names. Bypassing the public schema through direct task submission is not a supported user flow.

**Fix:** choose one execution contract. A minimal patch can add tested VideoToolbox IDs consistently to schemas, presets, capability reporting and selectors. Longer-term, separate codec family from execution backend/preference. Either way, advertise only validated combinations and make actual executor/fallback visible.

**Acceptance:** daemon capability fixture → available-codecs API → UI selection → saved preset → single and batch job dispatch reaches the native executor. Unavailable HEVC/H.264 and AV1 requests route predictably without advertising nonexistent native AV1 support.

### M04 — Stream exhaustion and validation errors can falsely complete jobs

**Evidence:** daemon validation returns HTTP-200 dictionaries with `error` (`daemon/8mb-daemon.py:152–162`), whereas the worker only recognizes typed events and returns normally after EOF (`worker/app/tasks.py:82–88,167–176,294–301`).

Empty responses, malformed-JSON-only responses, `{"error":"..."}`, and a log followed by EOF all returned `None` in isolated checks. Celery interprets a normal return as success, although no artifact exists and no terminal stream event was published. Event structure/content type/protocol version are not validated.

**Fix:** use explicit non-2xx preflight errors and a versioned NDJSON schema for accepted work. Require a valid terminal outcome and a verified artifact; EOF before it is failure. Define unknown-event handling, maximum line length, and bounded malformed-event tolerance. Never infer success from socket closure.

**Acceptance:** test HTTP 401/403/422/429/500, plain JSON errors, empty/truncated streams, malformed/non-object events, duplicate terminal events and invalid `done` fields. None may set ready/success without validation. One valid completion yields exactly one terminal result.

### M05 — Cancellation, disconnect, and timeout do not stop remote execution reliably

**Evidence:** `_offload_to_daemon` never calls `_is_cancelled` and opens the encode response without an explicit timeout (`worker/app/tasks.py:44–49,60–176`). The daemon launches a subprocess inside the response generator with no `finally` termination/reaping (`daemon/8mb-daemon.py:210–250`). The request has no task identity or cancel/status operation (`:47–58`).

Closing the generator after process creation did not terminate the mocked child. A worker revoke cannot directly kill a process on the host. Silent/stalled streams can occupy worker capacity indefinitely; cancellation can race with and lose to success publication. Shutdown/restart has no explicit child-drain policy.

**Fix:** assign remote jobs the existing task identity and an attempt identity. Define cancellation/status and a lease/disconnect policy. Track active children; terminate, wait, escalate to kill, and reap in guaranteed cleanup paths, including generator cancellation. Bound connect, idle-read, overall execution and graceful-shutdown time. Worker cancellation must remain observable even when no progress arrives. Define restart reconciliation rather than assuming the HTTP connection is a durable job record.

**Acceptance:** cancellation before dispatch, during progress, during silence, and immediately before completion; abrupt client loss; daemon shutdown; worker hard loss; parser/publish exceptions; timeout escalation. All terminate or reconcile within a documented bound, with no subsequent successful completion or uncontrolled writer.

### M06 — Host work is unbounded and duplicate submissions can race

**Evidence:** every `/encode` starts a process; there is no semaphore/queue/quota, task identity, idempotency key, or output lock (`daemon/8mb-daemon.py:47–58,132–250`). FFmpeg uses `-y` (`:164–165`). Celery enables late acknowledgement and rejection on worker loss (`worker/app/celery_app.py:23–24`).

A valid credential can launch arbitrary concurrent encodes regardless of container worker limits. Redelivery or a retry after an uncertain disconnect could duplicate a still-running host encode and overwrite the same task output. The duplicate execution scenario is a risk, not a reproduced live broker event.

**Fix:** bounded host admission independent of Celery concurrency; finite queue/deadline and disk/resource budget; idempotent task/attempt registration; exclusive ownership of each attempt output. Return explicit busy/retryable responses. Check free space and enforce resource/time limits rather than relying only on request-field validation.

**Acceptance:** exceed concurrency/queue limits; submit the same task twice; simulate late-ack redelivery; submit two different tasks targeting one path; disk full and client abandonment. Confirm bounded children and no concurrent writes to one artifact.

### M07 — Size-target jobs bypass their defining constraint

**Evidence:** the worker always passes a positive calculated bitrate into offload (`worker/app/tasks.py:275–281,294–300`), but only checks final size when that bitrate is absent/false (`:142–147`). The daemon accepts `target_size_mb` without using it (`daemon/8mb-daemon.py:50–51,164–208`).

An 8 MiB target accepted a mocked 20 MiB result. Direct requests specifying only a target size execute quality mode, not size-constrained encoding. Offload returns before the local size-retry machinery. The nominal 5% check also rounds to two decimal MiB before comparing and is not a strict byte limit.

**Fix:** preserve explicit `size` versus `bitrate` mode separately from derived bitrate. Centralize byte-budget calculation, overhead/tolerance policy and post-encode checks. For native VBR, use measured bounded retries or explicit CPU fallback; do not claim exact size based on `-b:v/-maxrate` alone. Keep the previous valid attempt while retrying and fail honestly if the requested limit is infeasible.

**Acceptance:** actual H.264/HEVC clips under/at/over the target; small targets, long clips, audio/no audio, bitrate minimums and retry exhaustion. Size mode never publishes success outside the agreed byte limit; fixed-bitrate mode does not incorrectly enforce a size target.

### M08 — Progress parsing is not a robust FFmpeg protocol

**Evidence:** command lacks `-progress`; daemon uses `stderr.readline()` and searches human `frame=` output (`daemon/8mb-daemon.py:164–208,222–237`). Worker then regex-parses the first timestamp in each message (`worker/app/tasks.py:93–118`).

FFmpeg human stats commonly use carriage returns, which do not terminate `readline()`. Updates can accumulate until EOF/newline; large runs can exceed the default asyncio reader limit. Both buffering and the reader exception were reproduced with synthetic CR-only output. Multiple accumulated updates produce stale first-match progress. The daemon also pipes stdout without draining it; unexpected substantial stdout would be another backpressure risk.

**Fix:** use machine-readable `-progress` on a dedicated/drained pipe and disable human stats there. Drain stderr separately into a bounded diagnostic buffer; discard unused stdout or drain it. Parse documented time units and N/A values; send structured progress instead of requiring the worker to reparse logs.

**Acceptance:** a simulated long run, fragmented records, CR-only diagnostics, large stderr/stdout, Unicode, N/A speed, silence, and normal final records. Updates arrive incrementally, memory remains bounded, and parser failure triggers child cleanup.

### M09 — Outputs are non-atomic and completion precedes verification

**Evidence:** FFmpeg writes directly to the requested final path using `-y`; failures leave partial files and `done` can report size zero if the path disappeared (`daemon/8mb-daemon.py:164–165,208,239–248`). The worker emits 100%/phase `done` before checking the output (`worker/app/tasks.py:131–147`). It checks immediate existence/nonzero size, not readability, expected media streams, or agreement with daemon-reported size.

A missing-output mock produced done-phase progress followed by an error. Host/container visibility timing is an additional untested risk; unlike the local path (`worker/app/tasks.py:1098–1116`), offload has no bounded readability wait. An existing nonempty unrelated/stale artifact is not distinguished from the result of this attempt.

**Fix:** encode into a same-filesystem, attempt-owned temporary artifact; validate size/readability/media and atomically publish the final task artifact. Enforce no-clobber/ownership rules. Reconcile host completion with bounded container visibility. Keep the task in `finalizing` until all checks pass, then publish ready/success exactly once. Define cleanup of failed/canceled/stale attempts without deleting another job's output.

**Acceptance:** failed mux, disk full, missing/empty/unreadable/stale output, delayed mount visibility, mismatched reported size, overlapping input/output roots, and replacement of a prior successful artifact. No success before validation and no accidental overwrite of input or another attempt.

### M10 — Request validation is too permissive for a host encoding API

**Evidence:** daemon schema fields have no codec enums, finite/range constraints, or model-level policy (`daemon/8mb-daemon.py:47–58`). `SUPPORTED_CODECS` is not enforced. Any non-`none`/non-`aac` audio string silently maps to `libopus` (`:199–206`). Bitrates are converted to integers and paths/FFmpeg options are assembled before the generator's exception handler (`:164–208`).

Arbitrary video/audio names and negative numeric values were accepted. Infinity/NaN or impractically large values lack explicit rejection; fractional positive bitrate can truncate to zero. Invalid audio requests can silently select the wrong encoder. Unknown fields use Pydantic's default ignore behavior, making future option drift easy to miss. Unsupported paths/numbers can become a late 500 or FFmpeg failure instead of actionable validation.

**Fix:** a shared/versioned bounded schema: tested codec/audio/container combinations, finite positive rate/dimension limits, sensible preset values, explicit FPS disable semantics, and an unambiguous size/bitrate mode. Reject unsupported fields rather than silently ignoring intent. Validate roots exist and are directories, output parents are usable, input/output identities differ, and path mapping is explicit. Return consistent structured 4xx errors before launching work.

**Acceptance:** boundary/property tests for zero/negative/NaN/infinity/huge values, unknown codecs/options, unavailable libopus, incompatible muxers, nonexistent/read-only roots, missing parent directories, and same input/output file. Invalid requests launch no process. This is **not shell injection**: `create_subprocess_exec` uses an argument list without a shell.

### M11 — Residual host trust-boundary risks need defense in depth

**Evidence:** canonical path checks occur before FFmpeg opens paths (`daemon/8mb-daemon.py:137–168`); output writes overwrite existing regular files (`:161–165`). FFmpeg runs as the login user with no application-defined filesystem/network sandbox or media protocol policy (`daemon/install.sh:69–70`; daemon command at `:164–208`).

Conditional risks:

- A process able to mutate shared roots can replace an in-root file/directory with a symlink after validation. Hard links to other accessible same-volume files are not excluded by `realpath`. These require more access than an ordinary remote API caller; no live race/hard-link exploit was attempted.
- An allowed input may be a playlist/container referencing other paths or URLs. Top-level path containment is not containment of everything a media parser opens. Exact FFmpeg demuxer/protocol behavior depends on its build and the payload; no SSRF/local-file media exploit was demonstrated.
- The daemon inherits the user's filesystem access, network access and environment, including the API-key environment variable in child processes. A parser compromise therefore has greater host impact than a confined container encode.

**Fix:** use narrowly owned data directories and generated artifact identities, reject unsafe path aliases, and design race-resistant staging/output creation. Restrict supported demuxers/protocols and networking where feasible; evaluate a least-privilege execution boundary appropriate to macOS rather than inventing an unverified sandbox guarantee. Pass a minimal child environment without the API secret. Document the trusted-local-user/shared-filesystem assumptions.

**Acceptance:** static traversal/symlink cases remain rejected; race/hard-link tests cannot overwrite an outside marker under the chosen threat model; controlled referenced-resource fixtures cannot read an outside marker or contact a test endpoint unexpectedly. Verify legitimate supported inputs still work. Any unsupported format should fail explicitly.

### M12 — Health does not mean encoder readiness

**Evidence:** health unconditionally reports `status=ok`, `platform=darwin`, and both encoder names (`daemon/8mb-daemon.py:43–66`). It does not resolve FFmpeg, initialize VideoToolbox, validate rate-control/profile support, or check media-root access. Every call may run `sysctl` (2-second timeout) and `system_profiler` (5-second timeout) (`:102–130`). Worker health timeout is one second (`worker/app/tasks.py:54`); backend timeout is three (`backend-api/app/routers/system.py:331`).

Mocks confirmed `ok` with missing host executables. A functioning but slow inventory call can exceed client timeout. This creates both false positives and false negatives.

**Fix:** separate cheap liveness, authenticated readiness, tested capabilities and cached host inventory. Validate each encoder on the actual host with a small constrained encode; record timestamp, FFmpeg version, errors and rate-control support. Distinguish unsupported platform from usable macOS. Make dispatch consult the requested tested codec, not only a status string.

**Acceptance:** missing FFmpeg, listed-but-unusable HEVC, H.264-only host, inaccessible roots, slow inventory, cold start and capability refresh. Liveness remains quick; readiness never advertises an encoder that failed initialization.

### M13 — Fallback depends on when failure occurs

**Evidence:** failed initial health skips native execution; an accepted offload returns directly and raises on remote error (`worker/app/tasks.py:288–301,167–176`). Runtime CPU fallback exists later for NVENC, not native errors (`:1007–1019`).

**Fix:** executor failures should be classified as invalid input, canceled, transient transport, unsupported hardware, or encode failure. Define one bounded retry/fallback policy. A known stopped remote initialization failure may fall back; an uncertain lost connection must be reconciled/stopped before another encoder writes. Do not emit terminal error if the task will continue with fallback.

**Acceptance:** health unavailable, codec initialization failure, bad input, auth mismatch, cancellation, mid-stream disconnect and recovered remote success. No concurrent fallback writer, no duplicate terminal events, and all options preserved.

### M14 — Feature parity is incomplete

| Feature | Current behavior and evidence | Required behavior/test |
| --- | --- | --- |
| Auto-resolution/minimum resolution | Offload returns before resolution planning and does not forward these flags (`worker/app/tasks.py:294–300,495–506`). | Resolve a shared plan before executor selection; test bitrate-starved 4K and minimum-height boundaries. |
| Maximum dimensions | `scale=W:H` is exact, not a no-upscale bounding box (`daemon/8mb-daemon.py:190–193`). One dimension can upscale; two can change coded aspect/SAR behavior. `max_height or target_resolution` also differs from local precedence. | Preserve display aspect and no-upscale semantics, valid even dimensions and consistent target precedence; test portrait, anamorphic and small sources. |
| FPS cap | API/worker accept float; daemon declares int and applies unconditional `-r` (`backend-api/app/models.py:36`; `daemon/8mb-daemon.py:58,195–197`). 29.97 is rejected under Pydantic v2; 24 fps with a 30 fps cap is raised rather than left alone. | Accept fractional caps and only reduce frame rate; test 24→30 unchanged, 60→30 and 59.94→29.97. Define VFR/unknown-FPS behavior. |
| Preset/extra quality/tune | Preset only changes `-q:v` when no bitrate is supplied, which normal offload never does; tune is not forwarded (`daemon/8mb-daemon.py:170–180`; `worker/app/tasks.py:62–74,294–300`). | Implement tested rate-controlled quality choices or state unsupported semantics. Do not imply p1/p7/extraquality differ when their commands are identical. |
| MP4 finalization | No normal faststart or requested fragmented-MP4 policy (`daemon/8mb-daemon.py:199–208`; local flags at `worker/app/tasks.py:481–488`). | Apply explicit mux policy and verify progressive download/fragmentation compatibility. |
| Hardware decoding | `force_hw_decode` is not sent; daemon configures encoding only (`worker/app/tasks.py:213,294–300`; daemon `:164–168`). | Support/validate native decode or explicitly report it unsupported; test orientation and software fallback. |
| Stream selection | Daemon leaves FFmpeg automatic selection, which can differ from the worker's probed first non-cover-art video/audio (`worker/app/utils.py:237–239`; daemon `:164–208`). | Carry selected stream IDs; test cover art, multiple video/audio and default-disposition differences. |
| Audio/container combinations | Daemon derives muxer from output extension, maps unknown audio to Opus and never verifies host libopus support (`daemon/8mb-daemon.py:199–208`). Worker normalizes MP4 Opus to AAC (`worker/app/tasks.py:263–272`), but direct requests bypass this. | One validated compatibility matrix and tested encoder availability; verify silent inputs, AAC/Opus/no audio, MP4/MKV. |
| Color/pixel format/HEVC compatibility | VT always uses `main` with no explicit pixel format, HDR/tone-map, alpha or codec-tag policy (`daemon/8mb-daemon.py:170–173`). Actual failures/appearance changes are not live-tested. | Define SDR/10-bit/HDR handling and Apple-player compatibility rather than claiming preservation. Validate 10-bit, HDR, rotation and color metadata on real media. |
| Trim and audio-only | Explicitly fall back locally (`worker/app/tasks.py:290–292`). | Keep this safe behavior until implemented. Show the actual executor/reason and test start/end/audio-only combinations; do not label them native acceleration. |

A support matrix is required even if some features intentionally remain local-only. Unsupported native options must be rejected or trigger an explicit option-preserving fallback, not silently lose meaning.

### M15 — Native completion bypasses shared history and job reporting

**Evidence:** native stats/finalization return at `worker/app/tasks.py:149–165,294–301`; normal STARTED state is later (`:363–365`), while richer stats/history are later still (`:1233–1314`). No-time/speed-only messages manufacture 50% progress (`:127–129`).

Native jobs do not enter history-writing code even when enabled, omit output probe/timing/actual-encoder metadata and fixed-bitrate result fields, and do not provide comparable ETA/state transitions. Invented 50% can mislead or move progress backward.

**Fix:** executors return an execution result into shared verification/history/publication, rather than completing Celery tasks themselves. Use started → encoding → finalizing → terminal state, observed progress or explicit unknown progress, and ETA only when measurable. Preserve existing Redis key names and event types used by the frontend.

**Acceptance:** native/local result schema parity; one history entry when enabled, none when disabled; correct actual encoder/fallback; nonfatal history-store failure; monotonic honest progress; task state visible during startup and silence; no duplicate completion after retries.

### M16 — launchd does not inherit the installer's Homebrew environment

**Evidence:** `daemon/install.sh:8–25` sources Homebrew only for the shell doing installation. The plist sets no `PATH` (`:78–88`), while the daemon launches bare `ffmpeg` (`daemon/8mb-daemon.py:164–165`).

The Python service can start and claim healthy while launchd cannot locate `/opt/homebrew/bin/ffmpeg` or `/usr/local/bin/ffmpeg`.

**Fix:** resolve a trusted executable during installation and persist an explicit FFmpeg path, or set a controlled launchd PATH. Validate it in the actual service context; account for Homebrew upgrades without depending on ephemeral cellar paths.

**Acceptance:** a short encode under a sanitized launchd environment with no inherited shell/Homebrew configuration, on supported architectures. A health-only check is insufficient.

### M17 — Relocating code is not a TCC/media-root solution

**Evidence:** installer copies code/venv to `~/.8mb.local-daemon` but uses checkout-relative uploads/outputs (`daemon/install.sh:28–35,53–54,82–85`). Compose binds those same relative directories (`docker-compose.cpu.yml:14–16`; `docker-compose.yml:14–16`). This checkout is under `~/Documents`.

macOS privacy authorization for a terminal process does not establish access for the LaunchAgent. Protected Documents/Desktop/Downloads roots, Docker file-sharing permissions, ownership differences, moving the checkout and multiple checkouts can break the host/container mapping. The single fixed installation label also means a second checkout replaces the first installation's configuration.

**Fix:** define one stable configurable media location shared explicitly by Compose and daemon, preferably outside protected user-document folders. Validate service-context read/write access and matching sentinel identity from both sides. Document TCC/file-sharing authorization where needed, and either support named instances or reject conflicting installs clearly.

**Acceptance:** fresh-account install from Documents/Downloads without pre-granted access; container-created input and daemon-created output readable on both sides; custom roots; checkout relocation; second checkout; login/restart persistence. Do not treat a symlink to a protected target as a TCC workaround.

### M18 — The container-to-host transport contract is unverified

**Evidence:** daemon binds `127.0.0.1` (`daemon/8mb-daemon.py:252–255`); CPU Compose defaults to `http://host.docker.internal:7998` and overrides that name with `host-gateway` (`docker-compose.cpu.yml:22–25`). Installer allows a custom port without configuring clients (`daemon/install.sh:45–47`).

Docker Desktop/other macOS runtimes differ in forwarding to host loopback. An ordinary VM gateway route is not automatically access to the host's loopback listener. The explicit hostname mapping may interact with runtime-specific forwarding. This review did not verify reachability, so neither universal success nor universal failure is asserted.

**Fix:** select/document tested runtimes and a private transport that preserves host isolation. Test the runtime-provided hostname mapping before overriding it. If a non-loopback bind is necessary, make it explicit with authentication, firewall rules and transport confidentiality appropriate to the network; do not default blindly to `0.0.0.0`. Show the matching URL when selecting a nondefault port.

**Acceptance:** authenticated health and encode **from the container**, not just host curl; default/custom ports; supported runtime matrix; unrelated LAN host denied by default. Verify credentials never cross an untrusted plaintext route.

### M19 — Installer preflight/plist generation fails on ordinary edge cases

**Evidence:** `daemon/install.sh:46–47,57–95` writes directly into `~/Library/LaunchAgents` without creating it, inserts unescaped paths/port into XML, and validates neither numeric port/range nor available bind address. No explicit macOS/Python-version preflight exists.

A new account may have no LaunchAgents directory. `&` in a path makes an invalid plist; nonnumeric port passes XML generation then fails at `int(...)`; zero can choose an undiscoverable ephemeral port. Startup may fail after installation has already mutated files.

**Fix:** preflight platform, supported Python, Homebrew/FFmpeg capabilities, roots and port. Create/validate directories. Generate plist using `plistlib`, validate before activation, and report actionable readiness failure for bind conflicts. Support predictable noninteractive configuration instead of requiring an unvalidated prompt.

**Acceptance:** absent LaunchAgents directory; paths with spaces/`&`/`<`; invalid/out-of-range/occupied port; missing Python/broken venv; permission failures; non-macOS or unsupported sudo/session context. Failed validation must not damage an existing install.

### M20 — Upgrade is neither transactional nor configuration-stable

**Evidence:** files and existing venv are modified before stopping the service (`daemon/install.sh:34–43`); every run generates a new key and resets to the default port unless re-entered (`:46–50`); plist is replaced before unload/bootstrap (`:60–105`).

An upgrade invalidates client credentials, can leave mixed runtime/dependency files, and has no rollback if install or activation fails. Moving/reinstalling from another checkout also silently changes roots.

**Fix:** preserve effective configuration and secret by default; make key rotation and root migration explicit. Stage a versioned replacement/venv, validate, drain or reject active work, switch atomically, verify authenticated readiness, and roll back on failure. Define supported uninstall/reinstall and broken-venv recovery.

**Acceptance:** repeated install retains custom port/key/roots; injected dependency/bootstrap/readiness failures preserve or restore the old working version; explicit rotation updates both clients; active jobs follow a documented drain/cancel policy.

### M21 — Secret lifecycle and permissions are not enforced

**Evidence:** key is printed to stdout and embedded in a plist created using inherited umask (`daemon/install.sh:33,49–51,60–87`); no explicit restrictive permissions are applied. Client credential distribution is absent.

With umask 022, a new plist is normally 0644. Whether another user can read it depends on parent-directory access; the installer should not rely on that accident. Terminal/session capture can retain the displayed credential.

**Fix:** owner-only secret storage and appropriate directory permissions, including correction of existing permissions; deliberate secure transfer into container-side secret configuration; no routine secret logging; explicit rotation/revocation. Prefer a dedicated secret file/credential mechanism over browser-editable settings. Use constant-time comparison as small defense in depth, not as a substitute for the larger fixes.

**Acceptance:** install/reinstall under umask 022 yields protected secret files; another account cannot read the key; diagnostics redact credentials; mismatched/rotated keys fail clearly; failed installs leave no secret-bearing temporary files.

### M22 — Service control can report success without a running/stopped service

**Evidence:** installer suppresses unload/bootstrap errors, falls back to legacy `load -w`, and claims running without readiness (`daemon/install.sh:97–109`). Uninstaller labels every `bootout` failure as not running, then removes files and announces completion regardless (`daemon/uninstall.sh:11–27`).

A wrong launchd domain, permission problem, bind failure or immediately crashing service is not distinguished from absence. Uninstall can remove files for a still-loaded service. The implementation is a **per-user LaunchAgent**, not a boot-time system daemon; GUI login, logout, SSH/headless and sleep/wake behavior are not defined. A permanent startup error with KeepAlive can produce repeated restart attempts.

**Fix:** use a consistent documented launchd domain and modern control operations, distinguish job-not-found from real errors, verify readiness, and stop/reap before removal. Return nonzero on incomplete cleanup. Document supported login/session behavior; retain user media and shared Homebrew dependencies. Provide actionable status/log/restart instructions.

**Acceptance:** running/stopped/absent jobs, wrong domain, permission errors, immediate crashes, logout/relogin, SSH without GUI session, sleep/wake and uninstall during an encode. Repeated uninstall is safe; failures are visible and do not claim success.

### M23 — Logging is both insufficient and operationally unsafe

**Evidence:** daemon discards all FFmpeg stderr without `frame=` and reports only exit code on failure (`daemon/8mb-daemon.py:228–245`). LaunchAgent logs use fixed global `/tmp/8mb.local-daemon.*.log` names and have no retention policy (`daemon/install.sh:89–92`; `daemon/uninstall.sh:8–9,24–25`).

Actual missing encoder/profile/muxer/TCC errors can disappear. Multiple users share log paths; one uninstall targets those same names. Unbounded logs consume disk; preexisting path ownership/symlink behavior requires runtime validation rather than assumptions.

**Fix:** retain a bounded sanitized stderr tail with task/attempt correlation, and use per-user application logs with rotation/retention. Distinguish startup/auth/path/capacity/codec/timeout failures. Avoid logging secrets or unnecessarily exposing host paths through public progress.

**Acceptance:** actionable diagnostics for unavailable FFmpeg, denied root, invalid codec and mux failure; bounded log size under a long/noisy encode; two independent user installs; one uninstall cannot delete another's logs.

### M24 — Documentation and Compose do not form an executable setup procedure

**Evidence:** `README.md:90–99` runs nonexistent `python main.py` and omits all three mandatory daemon environment variables, the installer, key provisioning, matching roots and authenticated checks. CPU Compose mounts `./.env:/app/.env` unconditionally (`docker-compose.cpu.yml:19`), despite the README calling `.env` optional (`README.md:40`).

Correcting only the Python filename still fails startup. A missing source `.env` can become a directory under short-form bind semantics, breaking later configuration/secret provisioning. General README container test instructions also target tests not copied into runtime images (`README.md:79–84`; `Dockerfile.cpu:95–97`; `Dockerfile:108–110`).

**Fix:** document one complete supported installation, CPU Compose selection, shared data/secret setup, effective URL, authenticated health and actual encode, diagnostics, upgrades and uninstall. Choose an explicit `.env`/secret-file contract that does not create accidental directories. State supported native features and limitations honestly.

**Acceptance:** execute documentation verbatim from a clean supported Mac with no `.env` or LaunchAgents directory; complete one offloaded job and download. Commands must use actual entrypoints/service names and runnable test locations.

### M25 — Connection settings UI cannot save and tests the wrong configuration

**Evidence:** `update_daemon_port` calls the deliberately disabled `write_env_file` (`backend-api/app/settings_manager.py:130–132,446–455`); route/UI still expose save (`backend-api/app/routers/settings.py:285–297`; `frontend/src/routes/settings/+page.svelte:292–305,767–780`). Health prefers process `DAEMON_URL` over the displayed `DAEMON_PORT` (`backend-api/app/routers/system.py:309–322`); the worker only reads `DAEMON_URL` (`worker/app/tasks.py:289`). CPU Compose supplies `DAEMON_URL` by default.

The UI colon-splits host/port, misparsing full URLs and IPv6; some fallback defaults use 8000 rather than 7998. Test Connection sends no edited values and probes the active server setting instead (`frontend/src/routes/settings/+page.svelte:173–191,270–299`). Save always fails; even re-enabling writes would not automatically update the worker environment.

**Fix:** retain read-only deployment configuration and replace the broken editor with canonical effective URL, source/override explanation, restart instructions, and “Test active configuration.” If runtime editing is deliberately required later, design secure shared persistence/reload first. Use a URL parser, not string splitting.

**Acceptance:** environment/file precedence, absent/default settings, custom port, full HTTPS URL and bracketed IPv6; displayed/tested/worker URL agree. No successful test implies unsaved values were tested. Read-only policy has no misleading save button.

### M26 — Status probing has weak security, resource and readiness semantics

**Evidence:** public endpoint `backend-api/app/routers/system.py:304–352` probes a configured URL without auth dependency, follows normal urllib redirect behavior, reads the entire response and exposes URL/raw exception/host inventory. Any parsed JSON object results in `connected=true`; `enabled` is always true. Home labels connected status “HW Accel” (`frontend/src/routes/+page.svelte:98–101,449–452`).

A mocked `{"status":"failed","codecs":[]}` still reports connected. Repeated callers can trigger concurrent outbound probes and expensive host inventory. Response size/redirect/destination policy is absent. Arbitrary public target selection is **not established** because deployment writes are currently disabled; SSRF risk would grow if editing were restored.

**Fix:** explicit disabled/configured/reachable/authenticated/ready states; versioned health validation; authenticated detailed diagnostics; sanitized URLs/errors; bounded body/time/redirect policy; coalesced/rate-limited cached checks. Ensure future credential-bearing requests never follow an unapproved redirect. Show “hardware ready” only when tested native capabilities support it.

**Acceptance:** disabled mode performs no request; empty/failed/malformed/incompatible health is not encode-ready; large/slow/redirecting responses remain bounded; anonymous detailed diagnostics do not probe or disclose secrets; status UI reflects the correct state.

### M27 — Capability caches lack freshness/invalidation

**Evidence:** `backend-api/app/deps.py:60–89` returns cached hardware with `preferred` without an age check; system capability caching is also unbounded. Availability/system routes consume separate cached paths (`backend-api/app/routers/system.py:84–88,127–135,225–234`). Daemon status does not invalidate them and encoder retesting does not explicitly refresh all consumers.

**Fix:** one timestamped tested-capability snapshot with bounded TTL and configuration/test invalidation. Keep current reachability distinct from last-known capability; do not silently present stale data as live. Account for worker processes and daemon restart rather than only one backend process cache.

**Acceptance:** daemon starts/stops or changes encoder support after a cached preferred response; selectors, diagnostics and dispatch converge within a documented interval. Explicit retest refreshes the relevant state; failures display unknown/stale status.

### M28 — Supported runtime/dependencies are not reproducible

**Evidence:** three daemon dependencies have open-ended minimum versions (`daemon/requirements.txt:1–4`). Installer accepts whichever `python3`/FFmpeg is on PATH and reuses any existing venv without checking compatibility (`daemon/install.sh:20–25,37–43`).

An existing FFmpeg is not evidence of usable VideoToolbox/libopus. Unbounded dependency upgrades can change schema/auth/ASGI behavior; a Homebrew Python upgrade can invalidate a venv. No specific vulnerable dependency/CVE is asserted by this review.

**Fix:** declare supported macOS/architecture/Python/FFmpeg versions, tested dependency constraints or a reproducible lock strategy, and an upgrade/advisory process. Validate runtime/encoder features and rebuild incompatible venvs transactionally. Keep clean-install CI separate from developer-environment success.

**Acceptance:** minimum/current supported versions, unsupported Python, missing/unusable VT, missing Opus and stale interpreter/venv. Fresh installs resolve a tested dependency set and fail clearly when unsupported.

### M29 — Host telemetry is not a faithful capability description

**Evidence:** `psutil` is not in daemon requirements. Without it, memory is omitted and physical cores are reported using `os.cpu_count()` (`daemon/8mb-daemon.py:68–89`). All detected GPUs are labeled `apple_silicon`, including discrete/Intel names (`:91–96,116–130`); only the first English text match is retained. Platform is hardcoded `darwin` (`:65`).

**Fix:** either declare/install the telemetry dependency or expose unknown values truthfully. Cache structured host inventory, classify actual hardware, enumerate supported GPUs where useful, and distinguish hardware identity from a tested VideoToolbox encoder. Clarify whether Intel Macs are supported rather than accidentally claiming Apple Silicon for them.

**Acceptance:** clean venv without optional telemetry, Intel/discrete/Apple Silicon fixtures, failed/localized inventory output and unsupported platform. Unknown does not become a fabricated core count/hardware type.

### M30 — The feature has no regression/release gate

**Evidence:** only four `worker/tests/test_*.py` files were found, none exercising the native contract. `.github/workflows/ci.yml:13–33,62–79` runs Linux worker tests and checks container FFmpeg binaries; no daemon requirements/install/ASGI/macOS job exists.

**Fix:** add the layered test plan below, including real worker-entrypoint import and API-to-worker eligibility rather than only isolated helper tests. Keep destructive installer tests mocked/isolated and reserve real launchd/TCC/runtime checks for a controlled Mac acceptance environment.

**Acceptance:** CI catches the current authentication, schema, EOF, size-mode, subprocess cleanup, malformed plist and missing PATH defects. Release evidence includes actual VideoToolbox file-size/compatibility results and container-to-host operation on supported macOS runtimes.

## Adjacent API concerns that also affect daemon jobs

These are shared application issues, not defects in the native daemon's API-key check. They should not be overlooked when declaring a daemon-backed deployment protected, but broad application remediation is outside this document's implementation scope.

- **Configured Basic authentication can resolve incorrectly:** `.env` fallback reads enabled/user but obtains password only from process environment (`backend-api/app/auth.py:16–26,36–38`). An isolated check accepted an empty password when credentials existed only in the file. Use one consistent fail-closed configuration source and test file/environment precedence.
- **Queue clearing and SSE are not protected by the optional auth policy:** `backend-api/app/routers/compress.py:107–145` and `backend-api/app/routers/stream.py:22–38,121–130` lack authentication dependencies. Protect mutations/streams consistently; authorized queue cancellation must also stop the native process via M05. If no-login mode is intentional, document its LAN-wide effects rather than presenting it as authenticated.
- **The frontend lacks a supported login path when auth is enabled:** the backend omits the browser Basic challenge and normal UI calls do not supply credentials (`backend-api/app/auth.py:30–42`; `frontend/src/routes/+layout.svelte:1–6`; `frontend/src/lib/api.ts:38–42,134–139`). Test an actual fresh-browser workflow, not only authenticated curl.
- **Origin checks use substring matching:** `backend-api/app/main.py:44–52`. Compare parsed origins exactly. The predicate weakness was checked; an exploit against a browser deployment was not demonstrated.

## Proposed target design

Keep this proportionate: this is one host executor, not a second general-purpose job platform. Share planning and completion in the worker, and give the host just enough job identity/state to own its processes safely.

```mermaid
flowchart TD
    A[Validated API request] --> B[Shared encode plan and explicit size mode]
    B --> C{Tested executor supports plan?}
    C -->|Native| D[Authenticated idempotent host submission]
    C -->|Local or unsupported native option| E[Local executor]
    D --> F[Bounded process and structured progress]
    F --> G[Attempt artifact and execution result]
    E --> G
    G --> H[Shared verification and bounded retry policy]
    H --> I[Atomic artifact publication]
    I --> J[History, ready state and one terminal event]
```

Cross-cutting requirements:

- Preserve existing `job:<task_id>`, `progress:<task_id>`, `cancel:<task_id>` and `ready:<task_id>` integration contracts unless a coordinated migration is explicitly planned.
- Add protocol/version, task ID, attempt ID, resolved encode plan and explicit encoding mode. Bound event/body sizes. Keep credentials outside request/job metadata.
- Capability negotiation describes supported **options/combinations**, not just a hardcoded encoder list.
- Local fallback is an explicit classified outcome; uncertain remote ownership must be reconciled first.
- Define whether disconnect cancels immediately or leaves a lease-bound resumable job. Either is viable if cancellation, deduplication and restart handling are tested; unmanaged indefinite execution is not.
- No browser-editable secret or arbitrary execution argument endpoint. Native encoding should remain a narrow private worker service.

## Delivery plan and release gates

### Phase 0 — Establish a truthful baseline

**Issues:** M01, M24, M30; prerequisite to all later phases.

1. Add failing entrypoint-import, authenticated contract, codec eligibility, incomplete-stream and size-mode regression tests.
2. Finish cache migration so the actual worker starts.
3. Mark native offload experimental/explicitly disabled by default until its gates pass; correct the invalid README entrypoint and mandatory-env documentation without promising full readiness.
4. Record supported macOS/runtime/architecture candidates and the intended size-limit policy.

**Exit gate:** real worker task discovery works; known failing daemon contracts have regression coverage; ordinary CPU operation remains available. This is not a native-feature release gate.

### Phase 1 — Make installation and the private connection work

**Issues:** M02, M16–M22, M24–M26, M28. Installation and shared-client work can proceed in parallel with disjoint file ownership.

1. Define canonical URL/enabled/secret configuration and server-side authenticated client behavior.
2. Fix launchd executable resolution, plist serialization, prerequisites, permissions and readiness reporting.
3. Establish matching stable media roots and the supported container-to-host transport; implement safe upgrade/rollback and uninstall.
4. Replace misleading connection editing with effective read-only configuration and authenticated diagnostics.
5. Provision both clients and document a reproducible clean installation.

**Exit gate:** on a clean supported Mac, install/reinstall/uninstall work; authenticated health and a controlled native test encode work from the container; secrets remain private; the default service is not reachable from an unrelated LAN host; failures are actionable. Do not expose normal UI dispatch until lifecycle/size gates pass.

### Phase 2 — Own processes, resources and artifacts

**Issues:** M04–M06, M08–M11, M23; depends on authenticated transport.

1. Version the request/event protocol and enforce bounded schema/path validation.
2. Add task/attempt identity, bounded admission, duplicate handling and explicit cancellation/status/lease behavior.
3. Implement guaranteed subprocess cleanup, deadlines, machine progress and bounded diagnostics.
4. Stage attempt-owned outputs, validate them, publish atomically and clean failed work safely.
5. Add filesystem/media-input defense-in-depth checks appropriate to the documented threat model.

**Exit gate:** cancellation, worker loss, daemon restart, duplicate submission, silence, malformed streams, saturation and disk failure leave no uncontrolled process/writer and never become false success. Output identity remains safe across retries.

### Phase 3 — Restore encoding correctness and shared completion

**Issues:** M07, M09, M13–M15; depends on Phase 2 artifact/lifecycle guarantees.

1. Resolve one encode plan before dispatch; separate size mode from derived bitrate.
2. Share verification, byte-limit retries, fallback, history and final publication between executors.
3. Implement or explicitly route unsupported resolution/FPS/audio/mux/preset/decode/stream options locally.
4. Validate real VideoToolbox bitrate behavior, output compatibility and metadata on representative media.

**Exit gate:** actual H.264/HEVC outputs meet the agreed byte policy or fail/fall back honestly; native/local option semantics and result/history contracts agree; no success before verification; trim/audio-only remain safe and explicit.

### Phase 4 — Enable discoverable native acceleration

**Issues:** M03, M12, M25–M27, M29; can develop against mocked capability contracts earlier, but enable only after Phases 2–3.

1. Add host encoder validation and timestamped capability results.
2. Align API/default/preset schemas, availability, UI selectors and dispatch.
3. Show configured/reachable/authenticated/ready/encoding/fallback states accurately.
4. Finish telemetry accuracy and cache invalidation.

**Exit gate:** a user selects a supported native codec through the normal UI, runs single and batch jobs, sees honest progress/executor, obtains verified files and history, and receives an understandable fallback when support disappears.

### Phase 5 — Operational acceptance and release

**Issues:** M17–M18, M20, M22, M28, M30 plus all prior gates.

1. Add CI gates below and perform real macOS/runtime acceptance.
2. Exercise load, long encodes, sleep/wake, logout/relogin, upgrade rollback, worker/daemon loss and key rotation.
3. Execute documentation verbatim and publish the support/limitation matrix with tested versions.
4. Audit dependency advisories and schedule repeat capability/runtime checks on upgrades.

**Exit gate:** no unresolved P0/P1 findings; P2 deferrals are explicitly unsupported/disabled behaviors rather than silent mismatches; evidence includes real native encoding, not only syntax/mocks.

## Regression and acceptance test backlog

These are **proposed** test locations, not files created by this review.

| Proposed test area | Key cases | Environment |
| --- | --- | --- |
| `worker/tests/test_worker_import.py` | Actual entrypoint import/task registration/cache ownership | Linux/macOS with service dependencies mocked |
| `daemon/tests/test_api_contract.py` | Keys, schema/ranges, error status, paths, capability/version negotiation | FastAPI ASGI tests; no sockets/FFmpeg required |
| `daemon/tests/test_process_lifecycle.py` | Cancel, disconnect, timeout, shutdown, parser failure, kill/reap, admission | Controlled fake subprocesses plus short real child-process tests |
| `daemon/tests/test_artifacts.py` | Duplicates, attempt ownership, atomic publication, failure cleanup, aliases/races | Isolated temporary filesystems; never user media |
| `worker/tests/test_daemon_client.py` | Auth headers, bounded transport, malformed/EOF streams, cancellation, fallback classification | Mock HTTP/Redis/task context |
| `worker/tests/test_daemon_completion.py` | Explicit size mode, byte limit/retry, delayed visibility, shared history/results | Fake executor/artifact fixtures |
| Backend/frontend contract tests | Accepted selectable codecs, effective URL, read-only settings, truthful status/cache refresh | API tests and browser/component tests |
| `daemon/tests/test_install.py` | Missing dirs, XML paths, ports, PATH, secret modes, config preservation, rollback/uninstall errors | Fake HOME and mocked brew/pip/launchctl; avoid real account mutation |
| Native encoder acceptance | H.264/HEVC; small/large/portrait/rotated/anamorphic/VFR/10-bit/HDR/multistream; audio/container/options; actual target bytes | Supported real Mac with FFmpeg/VideoToolbox |
| Host/container acceptance | Auth, shared media identity, TCC, runtime forwarding, login/sleep/restart, load and duplicate delivery | Controlled Docker Desktop/other explicitly supported runtime on macOS |

CI should install the daemon's tested dependency set, check both scripts, run the actual entrypoint/ASGI/client contract tests, and require Linux CPU regression coverage. A hosted macOS test can validate dependency/encoder availability, but should not be mistaken for a GUI LaunchAgent/TCC/Docker acceptance environment.

## Decisions needed before implementation

1. **Support scope:** Apple Silicon only, or tested Intel Macs too? Which macOS versions and container runtimes?
2. **Connection model:** verified loopback forwarding or another explicitly private host transport? How are credentials provisioned/rotated?
3. **Execution selection:** explicit VideoToolbox IDs as the minimal solution, or codec family plus execution preference?
4. **Size promise:** strict maximum bytes or a documented tolerance? What happens when native rate control cannot meet it?
5. **Remote lifecycle:** disconnect-cancels versus lease-bound resumable jobs; restart/redelivery behavior and local fallback policy.
6. **Option scope:** which native features are implemented now and which intentionally execute locally? In particular HDR/10-bit, quality presets, hardware decode and fragmented MP4.
7. **Installation scope:** one per-user instance or named instances; supported GUI-login versus headless/always-on behavior; stable media location.

The immediate fixes should not wait for every product decision: worker import, authenticated requests, truthful errors, bounded process cleanup, strict completion verification and clear installation diagnostics are necessary under either design.
