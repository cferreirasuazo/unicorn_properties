# Unicorn Properties

A serverless, event-driven property management platform built on AWS using Terraform. It demonstrates microservices best practices with decoupled services communicating via EventBridge, with Lambda compute, DynamoDB persistence, and Step Functions for approval orchestration.

## Architecture Overview

```
┌──────────────────────────────────────────────────────────────────────────┐
│                         Unicorn Properties Platform                       │
│                                                                          │
│  ┌──────────────────┐    ┌──────────────────┐    ┌──────────────────┐   │
│  │  Contracts Svc   │    │  Approvals Svc   │    │    Web Svc       │   │
│  │                  │    │                  │    │                  │   │
│  │  API GW → SQS    │    │  Step Functions  │    │  API GW → SQS    │   │
│  │  Lambda → DDB    │    │  Lambda × 3      │    │  Lambda × 3      │   │
│  │  DDB Stream      │    │  DDB (status)    │    │  DDB (props)     │   │
│  │  EventBridge     │    │  EventBridge     │    │  EventBridge     │   │
│  │  Pipe (CDC)      │    │                  │    │                  │   │
│  └────────┬─────────┘    └────────┬─────────┘    └────────┬─────────┘   │
│           │                       │                       │              │
│    unicorn-contracts-bus   unicorn-approvals-bus   unicorn-web-bus       │
│           │                       │                       │              │
│           └───────────────────────┼───────────────────────┘              │
│                                   │                                      │
│                      ┌────────────┴────────────┐                        │
│                      │  Subscriptions Module    │                        │
│                      │  (Cross-bus routing)     │                        │
│                      └─────────────────────────┘                        │
└──────────────────────────────────────────────────────────────────────────┘
```

## Services

### Contracts Service

Manages property contracts. Accepts `POST` (create) and `PUT` (approve) requests via API Gateway, processes them asynchronously through SQS, and persists to DynamoDB. Uses an **EventBridge Pipe** for Change Data Capture (CDC): DynamoDB stream changes are transformed and published as `ContractStatusChanged` events.

**Resources:** API Gateway → SQS → Lambda → DynamoDB → (stream) → Pipe → EventBridge bus

### Approvals Service

Orchestrates the property publication approval workflow using Step Functions. Listens for `PublicationApprovalRequested` events, runs the approval state machine (checks contract status, sentiment, images), and publishes `PublicationEvaluationCompleted` when done.

Uses the **task token pattern**: if the contract isn't yet approved, the state machine pauses by storing a Step Functions task token in DynamoDB. A DynamoDB stream trigger resumes the workflow when the contract is approved.

**Resources:** EventBridge rule → Step Functions → Lambda × 3 → DynamoDB (with streams)

### Web Service

Manages property listings. Handles property CRUD via API Gateway, syncs status from contract events, and triggers the approval workflow when a property is ready.

**Resources:** API Gateway → SQS → Lambda (property handler + search + approval requester) → DynamoDB

### Subscriptions

Bridges the three independent event buses via EventBridge rules:

| Source Bus | Event | Target Bus |
|---|---|---|
| contracts | `ContractStatusChanged` | approvals |
| contracts | `ContractStatusChanged` | web |
| web | `PublicationApprovalRequested` | approvals |
| approvals | `PublicationEvaluationCompleted` | web |

## Business Flow

```
1. POST /contracts  →  Contract created (status: DRAFT)
                       ContractStatusChanged emitted
                       → Web: property set to UNDER_CONTRACT
                       → Approvals: contract status recorded

2. POST /web/properties  →  Property listing created (status: NEW)
                            PublicationApprovalRequested emitted
                            → Approvals: Step Functions starts

3. Step Functions runs:
   ├── Contract approved?  →  YES: continue
   │                          NO: pause (task token stored), wait...
   ├── Sentiment check
   ├── Image validation
   └── PublicationEvaluationCompleted emitted (APPROVED | DECLINED)
       → Web: property status updated

4. PUT /contracts  →  Contract approved (status: APPROVED)
                      ContractStatusChanged emitted
                      → Approvals: DynamoDB stream resumes paused Step Functions
```

## Data Models

### UnicornContracts table

| Key | Type | Notes |
|---|---|---|
| `property_id` | PK (String) | e.g. `PROPERTY#us#austin#congress-ave#1701` |
| `contract_id` | String | UUID |
| `contract_status` | String | `DRAFT` \| `APPROVED` \| `CANCELLED` \| `CLOSED` \| `EXPIRED` |
| `seller_name` | String | |
| `address` | Map | country, city, street, number |

### ContractStatusTable table

| Key | Type | Notes |
|---|---|---|
| `property_id` | PK (String) | |
| `contract_id` | String | |
| `contract_status` | String | |
| `sfn_wait_approved_task_token` | String | Step Functions task token (if paused) |

### UnicornProperties table

| Key | Type | Notes |
|---|---|---|
| `PK` | Partition Key | `PROPERTY#{country}#{city}` |
| `SK` | Sort Key | `street#{number}` |
| `property_id` | String | Full `country/city/street/number` path |
| `status` | String | `NEW` \| `UNDER_CONTRACT` \| `APPROVED` \| `CANCELLED` \| `EXPIRED` |
| `seller_name` | String | |
| `description` | String | |
| `address` | Map | |
| `images` | List | S3 URLs |

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.9
- [AWS CLI](https://aws.amazon.com/cli/) configured with appropriate credentials
- Python 3.13 (for Lambda function builds)

## Getting Started

### 1. Configure AWS credentials

```bash
aws configure
# or export AWS_PROFILE=your-profile
```

### 2. Initialize Terraform

```bash
terraform init
```

### 3. Create a workspace

```bash
terraform workspace new dev
terraform workspace select dev
```

### 4. Deploy

```bash
terraform apply -var="stage=dev" -var="region=us-east-1"
```

### Workspace commands

```bash
terraform workspace list          # List all workspaces (* marks current)
terraform workspace new dev       # Create a new workspace
terraform workspace select prod   # Switch to an existing workspace
terraform workspace show          # Show current workspace
terraform workspace delete dev    # Delete a workspace (must not be current)
```

## Project Structure

```
unicorn_properties/
├── main.tf                    # Root module: provider + module wiring
├── variables.tf               # Stage, region, log retention, is_prod
├── outputs.tf                 # Exports bus names/ARNs, table names, function ARNs
├── locals.tf                  # Common resource tags
├── terraform.tfvars           # Default values (stage=dev, region=us-east-1)
│
├── modules/
│   ├── shared/
│   │   ├── namespaces/        # SSM params for service namespace identifiers
│   │   └── images/            # S3 bucket for property images
│   ├── contracts/
│   │   ├── domain/            # Event bus, schema registry, IAM role
│   │   └── service/           # API GW, SQS, Lambda, DynamoDB, Pipe
│   ├── approvals/
│   │   ├── domain/            # Event bus, schema registry, IAM role
│   │   └── service/           # Step Functions, Lambda × 3, DynamoDB
│   ├── web/
│   │   ├── domain/            # Event bus, schema registry, IAM role
│   │   └── service/           # API GW, SQS, Lambda × 3, DynamoDB
│   └── subscriptions/         # Cross-bus EventBridge routing rules
│
└── lambda/
    ├── contracts/             # contract_event_handler.py
    ├── approvals/             # contract_status_changed_event_handler.py
    │                          # wait_for_contract_approval_function.py
    │                          # properties_approval_sync_function.py
    └── web/                   # property_event_handler.py
                               # property_search_function.py
                               # request_approval_function.py
                               # publication_evaluation_event_handler.py
```

## Configuration

| Variable | Default | Description |
|---|---|---|
| `stage` | `local` | Deployment stage (`local`, `dev`, `prod`) |
| `region` | `us-east-1` | AWS region |
| `log_retention_days` | `3` | CloudWatch log retention |
| `is_prod` | `false` | Enables production-grade settings |

## AWS Services Used

| Service | Purpose |
|---|---|
| API Gateway | HTTP REST APIs for contracts and web services |
| Lambda | Serverless compute for all business logic |
| DynamoDB | NoSQL persistence (contracts, contract status, properties) |
| DynamoDB Streams | Change Data Capture to trigger downstream processing |
| EventBridge | Event buses for inter-service communication |
| EventBridge Pipes | CDC pipeline: DynamoDB stream → event transformation → bus |
| EventBridge Schema Registry | Typed event schemas shared across services |
| Step Functions | Approval workflow orchestration |
| SQS | Async decoupling between API Gateway and Lambda |
| S3 | Property images storage |
| SSM Parameter Store | Runtime configuration (namespace identifiers, bucket names) |
| CloudWatch | Centralized logging and metrics |
| X-Ray | Distributed tracing |
| IAM | Fine-grained access control per service |

## Lambda Dependencies

All Lambda functions use [AWS Lambda Powertools for Python](https://docs.powertools.aws.dev/lambda/python/latest/) for structured logging, custom metrics, and X-Ray tracing.

```
aws-lambda-powertools==3.25.0
boto3==1.42.68
aws-xray-sdk==2.15.0
```

## Architecture Patterns

- **Event-Driven Microservices** — services communicate exclusively through events, never direct calls
- **Change Data Capture (CDC)** — DynamoDB stream + EventBridge Pipe for reliable event publishing
- **Async API** — API Gateway writes to SQS; Lambda processes asynchronously (no synchronous coupling)
- **Saga with Task Token** — Step Functions pauses on external state by storing a task token in DynamoDB
- **Dead-Letter Queues** — all async processing paths have DLQs to capture failures
- **Schema Registry** — EventBridge schema registry with generated Python bindings for type-safe event handling
- **Cross-Bus Routing** — dedicated subscriptions module decouples routing from service logic
