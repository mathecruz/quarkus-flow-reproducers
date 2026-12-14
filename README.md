# Quarkus Flow reproducers

Standalone reproducers for [Quarkus Flow](https://github.com/quarkiverse/quarkus-flow) issues.
Each directory is self-contained and has its own README with setup, steps, and observed results.

| Reproducer | Summary |
|---|---|
| [relative-external-resources](relative-external-resources/) | Runner on Kubernetes: relative `input.schema` endpoints fail to resolve; schema changes in a ConfigMap are ignored |
| [initiator-identity](initiator-identity/) | Runner: the identity that started an instance is not recorded or emitted; putting it in the input breaks strict schemas |
