# Reproducer: the runner does not record who started a workflow instance

Reproduces the feature request "record the identity that started a workflow instance and emit it in
structured logging" with the released runner image on Docker.

## Setup

| | |
|---|---|
| Image | `quay.io/quarkiverse/quarkus-flow-runner:1.4.0-minimal` |
| Auth | API key `invoker` with role `flow-invoker` → principal `api-key:invoker` ([config/application.properties](config/application.properties)) |
| Structured logging | image defaults: enabled, `include-workflow-payloads=false` |
| Port | `18081` (override with `PORT=...`) |

```
workflows/order-strict.yaml   input.schema: {orderId} with additionalProperties: false
workflows/order-open.yaml     no input schema; reads .workflowdata.orderId (v1-style wrapper)
```

```bash
./reproduce.sh all     # up, s1, s2, s3
./reproduce.sh down    # remove the container
```

## Results (2026-12-14)

### S1: authenticated start — the started event has no identity

```
POST /q/flow/exec/repro/order-strict/1.0.0  (Authorization: Bearer <invoker key>)  {"orderId":"o-1"}  ->  HTTP 200

{"instanceId":"01M9V0YN9QN3VCDBY563S7M9RD","workflowNamespace":"repro","workflowName":"order-strict",
 "startTime":1.7972770460802228E9,"eventType":"io.serverlessworkflow.workflow.started.v1",
 "workflowVersion":"1.0.0","timestamp":1.7972770460802228E9,"status":"RUNNING"}
```

The caller was authenticated as `api-key:invoker`, but nothing in the event (or the response) says so.

### S2: putting the user in the input breaks strict input schemas

```
POST order-strict  {"workflowdata":{"orderId":"o-2"},"initiatorEntity":"alice"}  ->  HTTP 400

property 'workflowdata' is not defined in the schema and the schema does not allow additional properties
property 'initiatorEntity' is not defined in the schema and the schema does not allow additional properties
required property 'orderId' not found
```

### S3: without a schema the workaround is accepted, but the user is still not emitted

```
POST order-open  {"workflowdata":{"orderId":"o-3"},"initiatorEntity":"alice"}  ->  HTTP 200

{"instanceId":"01M9V0YPEQH94HF0FZY2HHQ4RD","workflowNamespace":"repro","workflowName":"order-open",
 "startTime":1.797277047256568E9,"eventType":"io.serverlessworkflow.workflow.started.v1",
 "workflowVersion":"1.0.0","timestamp":1.797277047256568E9,"status":"RUNNING"}
```

The runner image sets `quarkus.flow.structured-logging.include-workflow-payloads=false`, so the input —
and the client-asserted `initiatorEntity` in it — is not in the event.
