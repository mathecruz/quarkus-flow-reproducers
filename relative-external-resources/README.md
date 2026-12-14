# Reproducer: relative external resources with the Flow Runner on Kubernetes

Reproduces the feature request "resolve relative external resources (e.g. `input.schema`) against the
workflow file, and define schema reload behavior" with the released runner image on kind.

## Setup

| | |
|---|---|
| Image | `quay.io/quarkiverse/quarkus-flow-runner:1.4.0-minimal` |
| Cluster | any kind cluster; image is loaded with `kind load` into `KIND_CLUSTER` (default: from the current `kind-*` kubectl context) |
| Namespace | `flow-spike` (override with `NS=...`) |
| Workflows | ConfigMap `spike-workflows`, whole-volume mount at `/deployments/workflows` |
| Runner config | defaults (`follow-symlinks=false`, watcher interval 5s) |

```
workflows/order-relative.yaml   input.schema.resource.endpoint: order-input.json
workflows/order-absolute.yaml   input.schema.resource.endpoint: file:///deployments/workflows/order-input.json
workflows/order-input.json      v1 schema: orderId required
workflows/order-input-v2.json   v2 schema: orderId + customerId required (used by S3, not in the initial ConfigMap)
```

```bash
./reproduce.sh all     # up, layout, s1, s2, s3
./reproduce.sh down    # delete the namespace
```

## Results (2026-12-14)

### S1: relative endpoint fails registration — reproduced

```
ERROR [WorkflowDefinitionRuntimeLoader] Failed to load workflow definition from /deployments/workflows/..2026_12_14_18_46_54.554468550/order-relative.yaml ...
Caused by: java.io.IOException: Cannot load resource with path: order-input.json from classpath
	at io.serverlessworkflow.impl.resources.ClasspathResource.open(ClasspathResource.java:34)
INFO  [WorkflowDefinitionRuntimeLoader] Workflow Definitions loaded for Optional[/deployments/workflows]:
[spike:order-absolute:1.0.0]

POST /q/flow/exec/spike/order-relative/1.0.0  ->  HTTP 404  Workflow version 'spike:order-relative:1.0.0' not found
```

The schema sits next to the workflow, but the runner registers the workflow without its path, so the
SDK resource loader falls back to the classpath.

### S2 (control): absolute `file://` endpoint works

```
POST order-absolute {"orderId":"o-1"}  ->  HTTP 200 COMPLETED
POST order-absolute {}                 ->  HTTP 400 "required property 'orderId' not found"
```

### S3: schema change in the ConfigMap is ignored, silently — reproduced

- `order-input.json` switched to v2 (`customerId` required); kubelet projected it into the pod after ~60-70s.
- `POST order-absolute {"orderId":"o-2"}` → **HTTP 200**: the v1 schema is still enforced.
- No log line mentions the schema change.

## Side findings

1. **The runner registers workflows from kubelet's timestamped directory, which is deleted on the next update.**
   ConfigMap entries are symlinks into a `..<timestamp>/` directory. With the default `follow-symlinks=false`
   the runner skips the symlinks and loads the real files, so the source path is
   `/deployments/workflows/..2026_12_14_18_46_54.554468550/order-relative.yaml`.
   After an update kubelet writes a new directory, swaps `..data`, and deletes the old one:
   ```
   before: ..2026_12_14_18_46_54.554468550/   ..data -> ..2026_12_14_18_46_54.554468550
   after:  ..2026_12_14_18_48_13.2084290276/  ..data -> ..2026_12_14_18_48_13.2084290276
   ```
   Resolving relative resources against the parent of the registered file would point at a directory
   that no longer exists after the next update. The visible path (`/deployments/workflows/order-input.json`)
   never changes; only its symlink target does, so change detection must compare content or the real path.

2. **Non-workflow `.json` files are parsed as workflows.** `order-input.json` fails with
   `required property 'document' not found` at startup and on every watcher poll. Any schema packaged
   next to workflows produces this error.

3. **The file watcher retries failing files every poll after a ConfigMap update.** The new `..<timestamp>/`
   paths look like new files. Files that fail to register are not recorded, so the watcher retries them
   every 5s and logs a WARN each time (12 WARNs in 30s for 2 files, until restart):
   ```
   WARN [WorkflowFileWatcher] unexpected error processing /deployments/workflows/..2026_12_14_18_48_13.2084290276/order-relative.yaml: java.io.IOException: Cannot load resource with path: order-input.json from classpath
   WARN [WorkflowFileWatcher] unexpected error processing /deployments/workflows/..2026_12_14_18_48_13.2084290276/order-input.json: required property 'document' not found
   ```

4. **With `follow-symlinks=true` every file is scanned three times** — via the top-level symlink, `..data/`
   and `..<timestamp>/`. Duplicates are skipped by workflow id, but failures are logged 3x (startup reported
   "6 workflow definition(s) failed" for 2 bad files). Reproduce with
   `kubectl -n flow-spike set env deploy/flow-runner QUARKUS_FLOW_RUNNER_SOURCE_FOLLOW_SYMLINKS=true`.
