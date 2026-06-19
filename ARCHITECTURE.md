# Architecture Overview — Unicorn Properties

## Summary

Three domain services (Contracts, Approvals, Web) communicate exclusively through events. Each service owns an isolated EventBridge custom bus and publishes only to its own bus. Cross-domain delivery is handled by a dedicated subscriptions module that bridges buses with forwarding rules.

---

## Event Flow Diagram

```
  DynamoDB        AWS Pipe          Contracts Bus        Subscriptions Module
  (contracts  ──────────────────►  contracts-eventbus  ──────────────────────┐
   table)      CDC / DynamoDB       (custom bus)         ContractStatusChanged │
               Stream + filter                           → Approvals bus       │
                                                         → Web bus             │
                                                                               │
  ┌────────────────────────────────────────────────────────────────────────────┘
  │
  │   Approvals Bus                          Web Bus
  │   approvals-eventbus                     web-eventbus
  │   ┌──────────────────────┐               ┌────────────────────────────┐
  │   │                      │               │                            │
  └──►│ ContractStatusChanged│               │ ContractStatusChanged       │
      │   → Lambda           │               │   → SQS → Lambda           │
      │                      │    Subs       │                            │
      │ PublicationApproval  ◄───────────────│ PublicationApprovalRequest │
      │  Requested           │  Web→Approval │   ed (published by Web)    │
      │   → Step Functions   │               │                            │
      │                      │    Subs       │ PublicationEvaluation      │
      │ PublicationEvaluation├──────────────►│  Completed                 │
      │  Completed           │  Approval→Web │   → Lambda                 │
      │  (published by Appr) │               │                            │
      └──────────────────────┘               └────────────────────────────┘
```

---

## Components

### 1. Custom Event Buses (one per domain)

Each service has its own isolated EventBridge custom bus. A resource-based policy on each bus restricts `PutEvents` to the owning namespace — no other service can publish directly to it.

| Bus | Terraform resource | Name pattern |
|-----|--------------------|-------------|
| Contracts | `aws_cloudwatch_event_bus.contracts` | `unicorn-contracts-eventbus-{stage}` |
| Approvals | `aws_cloudwatch_event_bus.approvals` | `unicorn-approvals-eventbus-{stage}` |
| Web | `aws_cloudwatch_event_bus.web` | `unicorn-web-eventbus-{stage}` |

**Files:** `modules/{service}/domain/main.tf`

---

### 2. AWS Pipes — Change Data Capture (CDC)

The Contracts service does **not** call `PutEvents` from application code. Instead, an EventBridge Pipe reads from the DynamoDB Streams transaction log and publishes events automatically.

This guarantees: event fires if and only if the DynamoDB write succeeded — data and events stay in sync without application-level coordination.

```
Lambda → DynamoDB → Stream → Pipe (filter + transform) → Contracts Bus
```

**Filter:** only `INSERT`/`MODIFY` events where `contract_status` is `DRAFT` or `APPROVED`.

**Input transform:** converts the raw DynamoDB stream record format into a clean event payload:
```json
{
  "property_id": "...",
  "contract_id": "...",
  "contract_status": "DRAFT",
  "contract_last_modified_on": "..."
}
```

**File:** `modules/contracts/service/main.tf` — `aws_pipes_pipe.dynamodb_to_eventbridge`

---

### 3. Subscriptions Module — Cross-Bus Routing

Services have isolated buses but need to receive events from other services. The subscriptions module creates EventBridge rules that listen on one bus and forward matching events to another bus.

Each rule needs an IAM role with `events:PutEvents` on the target bus. Failed deliveries go to a shared DLQ.

| Rule | Source bus | Event | Target bus |
|------|-----------|-------|-----------|
| `contracts_to_approvals` | Contracts | `ContractStatusChanged` | Approvals |
| `contracts_to_web` | Contracts | `ContractStatusChanged` | Web |
| `web_to_approvals` | Web | `PublicationApprovalRequested` | Approvals |
| `approvals_to_web` | Approvals | `PublicationEvaluationCompleted` | Web |

**File:** `modules/subscriptions/main.tf`

---

### 4. Service-Local Rules — Event Consumers

Once an event lands on a service's own bus (via cross-bus routing), local rules dispatch it to compute targets. Each rule matches on `source` + `detail-type`.

| Service | Event | Target type | Target |
|---------|-------|-------------|--------|
| Approvals | `PublicationApprovalRequested` | Step Functions | `approval` state machine |
| Approvals | `ContractStatusChanged` | Lambda | `contract_status_changed_handler` |
| Web | `PublicationEvaluationCompleted` | Lambda | `eval_handler` |
| Web | `ContractStatusChanged` | SQS → Lambda | `properties` queue → `property_event_handler` |

SQS is used as a buffer for `ContractStatusChanged` on the Web bus — it decouples processing rate from event arrival rate and provides backlog visibility.

**Files:** `modules/{service}/service/main.tf`

---

### 5. IAM Roles for EventBridge

Each integration requires a dedicated IAM role with minimal permissions:

| Role | Principal | Permission | Used for |
|------|-----------|-----------|---------|
| `unicorn-contracts-eventbridge-role` | `events.amazonaws.com` | `events:PutEvents` on Contracts bus | Cross-bus delivery into Contracts |
| `unicorn-approvals-eventbridge-role` | `events.amazonaws.com` | `events:PutEvents` on Approvals bus | Cross-bus delivery into Approvals |
| `unicorn-web-eventbridge-role` | `events.amazonaws.com` | `events:PutEvents` on Web bus | Cross-bus delivery into Web |
| `unicorn-approvals-eventbridge-sfn` | `events.amazonaws.com` | `states:StartExecution` | EventBridge → Step Functions |
| `unicorn-contracts-pipe-role` | `pipes.amazonaws.com` | DynamoDB Streams read + `events:PutEvents` | CDC Pipe |

---

### 6. Event Schema Registry

Each domain has a schema registry with OpenAPI 3 event schemas. This is documentation-as-infrastructure — consuming teams can discover event shapes without reading Lambda code.

| Registry | Schema | File |
|----------|--------|------|
| `{contracts_namespace}-{stage}` | `ContractStatusChanged` | `modules/contracts/service/schemas/ContractStatusChanged.json` |
| `{approvals_namespace}-{stage}` | `PublicationEvaluationCompleted` | `modules/approvals/service/schemas/PublicationEvaluationCompleted.json` |
| `{web_namespace}-{stage}` | `PublicationApprovalRequested` | `modules/web/service/schemas/PublicationApprovalRequested.json` |

Registry policies allow read-only cross-account access.

---

### 7. Dead-Letter Queues

Every event delivery path has a DLQ. Failed events are never silently dropped.

| DLQ | Receives failures from |
|-----|----------------------|
| `SubscriptionsDLQ` | All 4 cross-bus subscription rule targets |
| `ApprovalsEventBusRuleDLQ` | Approvals local rule targets (Lambda) |
| `ApprovalsServiceDLQ` | Step Functions rule target + Lambda async config |
| `UnicornWebPropertiesDLQ` | Web properties SQS queue |
| `PublicationEvaluationEventHandlerDLQ` | Web eval Lambda async config |
| `ContractsTableStreamToEventPipeDLQ` | CDC Pipe delivery failures |

---

### 8. CatchAll Rules — Observability

Every bus has a catch-all rule that routes all events to a CloudWatch Log Group. Essential for debugging event flows without needing to instrument individual Lambdas.

```
All events from any source → aws_cloudwatch_log_group.catchall
```

Each bus also has structured log delivery (ERROR + INFO) via `aws_cloudwatch_log_delivery` resources.

---

## Event Vocabulary

| Event | Publisher | Consumers |
|-------|-----------|-----------|
| `ContractStatusChanged` | Contracts (via CDC Pipe) | Approvals, Web |
| `PublicationApprovalRequested` | Web | Approvals |
| `PublicationEvaluationCompleted` | Approvals | Web |

---

## Module Structure

```
modules/
├── contracts/
│   ├── domain/       # Event bus, schema registry, EventBridge IAM role
│   └── service/      # Lambda, DynamoDB table, CDC Pipe, local rules, schemas
├── approvals/
│   ├── domain/       # Event bus, schema registry, EventBridge IAM role
│   └── service/      # Lambdas, Step Functions, local rules, schemas
├── web/
│   ├── domain/       # Event bus, schema registry, EventBridge IAM role
│   └── service/      # Lambdas, SQS queues, local rules, schemas
└── subscriptions/    # Cross-bus forwarding rules + shared DLQ
```

---

## Key Design Principles

1. **Service boundary via bus ownership** — a service can only publish to its own bus, enforced by resource-based policy
2. **CDC over application-level publish** — DynamoDB Stream + Pipe guarantees event/data consistency without distributed transactions
3. **Subscriptions as a separate concern** — cross-bus routing lives in its own module, keeping service IAM policies minimal
4. **DLQ on every path** — no silent failure; every delivery failure is inspectable
5. **Schema-first** — event contracts are declared in the registry before consumers are built
