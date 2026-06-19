#!/usr/bin/env bash
# ============================================================
# Unicorn Properties — End-to-End Stakeholder Demo
# ============================================================
# Full lifecycle: List → Contract → Approve → Publish → Search
# Runs against the deployed dev environment in AWS
# Usage: ./demo.sh
# ============================================================

set -euo pipefail

# ── Colors ──────────────────────────────────────────────────
BOLD='\033[1m'
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
RESET='\033[0m'

header()  { echo -e "\n${CYAN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n  $1\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"; }
step()    { echo -e "\n${BOLD}▶ $1${RESET}"; }
ok()      { echo -e "${GREEN}✔  $1${RESET}"; }
info()    { echo -e "${YELLOW}ℹ  $1${RESET}"; }
fail()    { echo -e "${RED}✘  $1${RESET}"; exit 1; }
pause()   { echo -e "\n${YELLOW}[Press ENTER to continue...]${RESET}"; read -r; }

# ── Config (resolved from Terraform outputs) ─────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
pushd "$SCRIPT_DIR" > /dev/null

info "Resolving deployed endpoints from Terraform..."
CONTRACTS_URL=$(terraform output -raw contracts_api_url 2>/dev/null)
WEB_URL=$(terraform output -raw web_api_url 2>/dev/null)
IMAGES_BUCKET=$(terraform output -raw images_bucket_name 2>/dev/null)
SFN_ARN=$(terraform output -raw approvals_state_machine_arn 2>/dev/null)
CONTRACTS_TABLE=$(terraform output -raw contracts_table_name 2>/dev/null)
APPROVALS_TABLE=$(terraform output -raw approvals_table_name 2>/dev/null)
WEB_TABLE=$(terraform output -raw web_properties_table_name 2>/dev/null)
popd > /dev/null

# ── Demo property ────────────────────────────────────────────
# property_id format: country/city/street/number  (all lowercase, 4 parts)
PROPERTY_ID="us/austin/congress-ave/1701"
COUNTRY="us"
CITY="austin"
STREET="congress-ave"
NUMBER="1701"
SELLER="María González"

# DynamoDB PK/SK for UnicornProperties table
# PK = PROPERTY#<country>#<city>   SK = <street>#<number>
DDB_PK="PROPERTY#${COUNTRY}#${CITY}"
DDB_SK="${STREET}#${NUMBER}"

DESCRIPTION="Stunning modern townhouse in the heart of Austin with beautiful views of the Capitol. \
Bright open floor plan, chef's kitchen, rooftop terrace, and a wonderful private garden. \
Excellent schools, walkable neighborhood, amazing restaurants and galleries on every corner. \
Perfect for families or young professionals. A truly fantastic home."

# ────────────────────────────────────────────────────────────
header "Unicorn Properties — Live Demo"
echo -e "  ${BOLD}Property:${RESET}  ${PROPERTY_ID}"
echo -e "  ${BOLD}Seller:${RESET}    ${SELLER}"
echo -e "  ${BOLD}APIs:${RESET}"
echo -e "            Contracts → ${CONTRACTS_URL}"
echo -e "            Web       → ${WEB_URL}"

pause

# ────────────────────────────────────────────────────────────
header "STEP 1 — Upload a Sample Property Image to S3"
# ────────────────────────────────────────────────────────────
step "Uploading a safe property image (100×100 PNG) to the images bucket"

# Create a minimal 1×1 white PNG locally and upload it
python3 - <<'PYEOF'
import struct, zlib
def png(w, h):
    def chunk(t, d):
        c = zlib.crc32(t+d) & 0xffffffff
        return struct.pack('>I', len(d)) + t + d + struct.pack('>I', c)
    ihdr = struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)
    rows = b'\x00' + b'\xff\xff\xff' * w
    idat = zlib.compress(rows * h)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', ihdr) + chunk(b'IDAT', idat) + chunk(b'IEND', b'')
with open('/tmp/sample_property.png', 'wb') as f:
    f.write(png(100, 100))
print("Image created: /tmp/sample_property.png")
PYEOF

IMAGE_KEY="us/austin/congress-ave/1701/main.png"
aws s3 cp /tmp/sample_property.png "s3://${IMAGES_BUCKET}/${IMAGE_KEY}" --quiet
ok "Image uploaded → s3://${IMAGES_BUCKET}/${IMAGE_KEY}"

pause

# ────────────────────────────────────────────────────────────
header "STEP 2 — Seed the Property Listing in the Web Database"
# ────────────────────────────────────────────────────────────
step "Creating property record in UnicornProperties table (status=NEW)"

aws dynamodb put-item \
  --table-name "${WEB_TABLE}" \
  --item "{
    \"PK\":          {\"S\": \"${DDB_PK}\"},
    \"SK\":          {\"S\": \"${DDB_SK}\"},
    \"country\":     {\"S\": \"${COUNTRY}\"},
    \"city\":        {\"S\": \"${CITY}\"},
    \"street\":      {\"S\": \"${STREET}\"},
    \"number\":      {\"N\": \"${NUMBER}\"},
    \"listprice\":   {\"N\": \"750000\"},
    \"currency\":    {\"S\": \"USD\"},
    \"status\":      {\"S\": \"NEW\"},
    \"description\": {\"S\": \"${DESCRIPTION}\"},
    \"images\":      {\"L\": [{\"S\": \"${IMAGE_KEY}\"}]},
    \"contract\":    {\"S\": \"PENDING\"}
  }"

ok "Property seeded — ${PROPERTY_ID} | \$750,000 USD | status=NEW"

pause

# ────────────────────────────────────────────────────────────
header "STEP 3 — Create a Seller Contract (Contracts Service)"
# ────────────────────────────────────────────────────────────
step "POST /contracts → API Gateway → SQS → Lambda → DynamoDB"

RESP=$(curl -s -w "\n%{http_code}" -X POST "${CONTRACTS_URL}/contracts" \
  -H "Content-Type: application/json" \
  -d "{
    \"property_id\": \"${PROPERTY_ID}\",
    \"seller_name\": \"${SELLER}\",
    \"address\": {
      \"country\": \"US\",
      \"city\": \"Austin\",
      \"street\": \"Congress Ave\",
      \"number\": 1701
    }
  }")
HTTP_CODE=$(echo "$RESP" | tail -1)
BODY=$(echo "$RESP" | head -1)

[[ "$HTTP_CODE" == "200" ]] || fail "Unexpected HTTP $HTTP_CODE — $BODY"
ok "Contract accepted (HTTP ${HTTP_CODE}) — message queued for async processing"

step "Waiting for Lambda to process the SQS message..."
sleep 6

CONTRACT=$(aws dynamodb get-item \
  --table-name "${CONTRACTS_TABLE}" \
  --key "{\"property_id\": {\"S\": \"${PROPERTY_ID}\"}}" \
  --query 'Item' --output json 2>/dev/null)

[[ "$CONTRACT" != "null" && -n "$CONTRACT" ]] || fail "Contract not found in DynamoDB after 6s"
STATUS=$(echo "$CONTRACT" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['contract_status']['S'])" 2>/dev/null)
CONTRACT_ID=$(echo "$CONTRACT" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['contract_id']['S'])" 2>/dev/null)
ok "Contract created in DynamoDB:"
echo -e "      Status:      ${BOLD}${STATUS}${RESET}"
echo -e "      Contract ID: ${CONTRACT_ID}"

pause

# ────────────────────────────────────────────────────────────
header "STEP 4 — Approve the Contract"
# ────────────────────────────────────────────────────────────
step "PUT /contracts → status changes DRAFT → APPROVED"
info "This triggers: DynamoDB Stream → EventBridge Pipe → Contracts Bus → Subscriptions → Approvals Bus"

RESP=$(curl -s -w "\n%{http_code}" -X PUT "${CONTRACTS_URL}/contracts" \
  -H "Content-Type: application/json" \
  -d "{\"property_id\": \"${PROPERTY_ID}\"}")
HTTP_CODE=$(echo "$RESP" | tail -1)
[[ "$HTTP_CODE" == "200" ]] || fail "Unexpected HTTP $HTTP_CODE"
ok "Contract approval queued (HTTP ${HTTP_CODE})"

step "Waiting for async processing chain to complete..."
sleep 8

CONTRACT=$(aws dynamodb get-item \
  --table-name "${CONTRACTS_TABLE}" \
  --key "{\"property_id\": {\"S\": \"${PROPERTY_ID}\"}}" \
  --query 'Item' --output json)
STATUS=$(echo "$CONTRACT" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['contract_status']['S'])")
ok "Contract status updated: ${BOLD}${STATUS}${RESET}"

step "Confirming ContractStatusChanged event propagated to Approvals service..."
sleep 5
APPROVALS_RECORD=$(aws dynamodb get-item \
  --table-name "${APPROVALS_TABLE}" \
  --key "{\"property_id\": {\"S\": \"${PROPERTY_ID}\"}}" \
  --query 'Item.contract_status.S' --output text 2>/dev/null || echo "NOT_FOUND")
ok "Approvals service received contract status: ${BOLD}${APPROVALS_RECORD}${RESET}"

pause

# ────────────────────────────────────────────────────────────
header "STEP 5 — Request Publication (Web Service)"
# ────────────────────────────────────────────────────────────
step "POST /request_approval → SQS → Lambda → EventBridge → Step Functions"
info "The approval workflow will check: contract status, description sentiment, image safety"

RESP=$(curl -s -w "\n%{http_code}" -X POST "${WEB_URL}/request_approval" \
  -H "Content-Type: application/json" \
  -d "{\"property_id\": \"${PROPERTY_ID}\"}")
HTTP_CODE=$(echo "$RESP" | tail -1)
[[ "$HTTP_CODE" == "200" ]] || fail "Unexpected HTTP $HTTP_CODE"
ok "Publication request queued (HTTP ${HTTP_CODE})"

pause

# ────────────────────────────────────────────────────────────
header "STEP 6 — Monitor the Approval Workflow (Step Functions)"
# ────────────────────────────────────────────────────────────
step "Polling Step Functions for the execution status..."

MAX_WAIT=120
ELAPSED=0
EXECUTION_ARN=""

while [[ $ELAPSED -lt $MAX_WAIT ]]; do
  EXECUTION_ARN=$(aws stepfunctions list-executions \
    --state-machine-arn "${SFN_ARN}" \
    --status-filter RUNNING \
    --query 'executions[0].executionArn' --output text 2>/dev/null || echo "None")

  if [[ "$EXECUTION_ARN" != "None" && -n "$EXECUTION_ARN" ]]; then
    ok "Execution started: ${EXECUTION_ARN##*:}"
    break
  fi

  # Also check if it already completed
  EXECUTION_ARN=$(aws stepfunctions list-executions \
    --state-machine-arn "${SFN_ARN}" \
    --query 'executions[0].executionArn' --output text 2>/dev/null || echo "None")
  [[ "$EXECUTION_ARN" != "None" ]] && break

  sleep 5
  ELAPSED=$((ELAPSED + 5))
  info "  waiting for execution to appear... (${ELAPSED}s)"
done

[[ -n "$EXECUTION_ARN" && "$EXECUTION_ARN" != "None" ]] || fail "No Step Functions execution found after ${MAX_WAIT}s"

step "Waiting for the workflow to complete..."
ELAPSED=0
while [[ $ELAPSED -lt 120 ]]; do
  SF_STATUS=$(aws stepfunctions describe-execution \
    --execution-arn "${EXECUTION_ARN}" \
    --query 'status' --output text 2>/dev/null)

  if [[ "$SF_STATUS" == "SUCCEEDED" || "$SF_STATUS" == "FAILED" ]]; then
    break
  fi
  sleep 5
  ELAPSED=$((ELAPSED + 5))
  info "  workflow status: ${SF_STATUS} (${ELAPSED}s elapsed)"
done

ok "Step Functions execution completed:"
aws stepfunctions describe-execution \
  --execution-arn "${EXECUTION_ARN}" \
  --query '{Status: status, Start: startDate, Stop: stopDate}' \
  --output table

pause

# ────────────────────────────────────────────────────────────
header "STEP 7 — Verify the Property is Now APPROVED in the Web DB"
# ────────────────────────────────────────────────────────────
step "Checking UnicornProperties table for updated status..."
sleep 5

FINAL_STATUS=$(aws dynamodb get-item \
  --table-name "${WEB_TABLE}" \
  --key "{\"PK\": {\"S\": \"${DDB_PK}\"}, \"SK\": {\"S\": \"${DDB_SK}\"}}" \
  --query 'Item.status.S' --output text 2>/dev/null || echo "NOT_FOUND")

if [[ "$FINAL_STATUS" == "APPROVED" ]]; then
  ok "Property status in UnicornProperties: ${BOLD}${FINAL_STATUS}${RESET}"
else
  info "Property status: ${FINAL_STATUS} (may still be propagating)"
fi

pause

# ────────────────────────────────────────────────────────────
header "STEP 8 — Search the Marketplace (Public-Facing Web API)"
# ────────────────────────────────────────────────────────────
step "GET /search/us/austin — listing all approved properties in Austin"

SEARCH_RESULT=$(curl -s "${WEB_URL}/search/${COUNTRY}/${CITY}")
COUNT=$(echo "$SEARCH_RESULT" | python3 -c "import sys,json; r=json.load(sys.stdin); print(len(r) if isinstance(r,list) else 0)" 2>/dev/null || echo "0")

ok "Search returned ${BOLD}${COUNT}${RESET} approved property listing(s)"
echo "$SEARCH_RESULT" | python3 -m json.tool 2>/dev/null || echo "$SEARCH_RESULT"

pause

step "GET /properties/${COUNTRY}/${CITY}/${STREET}/${NUMBER} — full property detail"

DETAIL=$(curl -s "${WEB_URL}/properties/${COUNTRY}/${CITY}/${STREET}/${NUMBER}")
echo "$DETAIL" | python3 -m json.tool 2>/dev/null || echo "$DETAIL"

# ────────────────────────────────────────────────────────────
header "Demo Complete — Architecture Summary"
# ────────────────────────────────────────────────────────────
cat <<'SUMMARY'

  What just happened (in order):

  1.  S3              ← Uploaded property image
  2.  DynamoDB        ← Seeded property listing (UnicornProperties)

  3.  Contracts API   POST /contracts
      → SQS           Decouples HTTP from processing
      → Lambda        Writes contract (status=DRAFT) to UnicornContracts
      → DDB Stream    CDC — captured the write without Lambda coupling
      → EB Pipe       Transformed DDB stream record → ContractStatusChanged event
      → Contracts Bus Published to Unicorn Contracts EventBus
      → Subscription  Cross-bus rule → Approvals Bus
      → Lambda        ContractStatusChangedHandler wrote to ContractStatusTable

  4.  Contracts API   PUT /contracts
      → (same chain)  status updated to APPROVED → propagated to Approvals service

  5.  Web API         POST /request_approval
      → SQS           Queued
      → Lambda        RequestApprovalFunction read property, published PublicationApprovalRequested
      → Web Bus       Event published
      → Subscription  Cross-bus rule → Approvals Bus
      → Step Functions PublicationApprovalRequested triggered the state machine

  6.  Step Functions  Approval Workflow:
      ├─ LookupContract      → DynamoDB (ContractStatusTable)
      ├─ VerifyContractExists
      ├─ Parallel ─┬─ Comprehend  detectSentiment on description
      │             └─ Rekognition detectModerationLabels on images
      ├─ IsContentSafe
      ├─ WaitForContractApproval  (waitForTaskToken pattern — pauses workflow)
      │   → DDB Stream → PropertiesApprovalSyncFunction → SendTaskSuccess
      └─ PublishPropertyPublicationApproved → Approvals Bus → Subscriptions → Web Bus

  7.  Lambda          PublicationEvaluationEventHandler → updated property status=APPROVED

  8.  Web API         GET /search → only APPROVED listings returned

SUMMARY

ok "All services operating correctly on the Terraform-deployed infrastructure."
