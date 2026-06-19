import os
from datetime import datetime, timezone

import boto3
from boto3.dynamodb.conditions import Attr
from botocore.exceptions import ClientError

from aws_lambda_powertools.logging import Logger
from aws_lambda_powertools.metrics import Metrics, MetricUnit
from aws_lambda_powertools.tracing import Tracer
from aws_lambda_powertools.utilities.data_classes import event_source, SQSEvent
from aws_lambda_powertools.utilities.typing import LambdaContext

from web_service.enums import PropertyStatus

if (SERVICE_NAMESPACE := os.environ.get("SERVICE_NAMESPACE")) is None:
    raise EnvironmentError("SERVICE_NAMESPACE environment variable is undefined")
if (DYNAMODB_TABLE := os.environ.get("DYNAMODB_TABLE")) is None:
    raise EnvironmentError("DYNAMODB_TABLE environment variable is undefined")

logger: Logger = Logger()
tracer: Tracer = Tracer()
metrics: Metrics = Metrics()

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(DYNAMODB_TABLE)  # type: ignore

# Maps contract status values to the corresponding property status.
_CONTRACT_TO_PROPERTY_STATUS = {
    "DRAFT": PropertyStatus.UNDER_CONTRACT.name,
    "APPROVED": PropertyStatus.APPROVED.name,
    "CANCELLED": PropertyStatus.CANCELLED.name,
    "CLOSED": PropertyStatus.EXPIRED.name,
    "EXPIRED": PropertyStatus.EXPIRED.name,
}


def _parse_pk_sk(property_id: str) -> tuple[str, str]:
    """Split a property_id of the form 'PROPERTY#country#city#street#number' into (PK, SK).

    PK is the first three '#'-delimited segments; SK is everything after.
    Example: 'PROPERTY#us#austin#congress-ave#1701' → ('PROPERTY#us#austin', 'congress-ave#1701')
    """
    parts = property_id.split("#", 3)
    if len(parts) < 4:
        raise ValueError(f"Invalid property_id format: '{property_id}'")
    pk = "#".join(parts[:3])
    sk = parts[3]
    return pk, sk


@metrics.log_metrics(capture_cold_start_metric=True)  # type: ignore
@logger.inject_lambda_context
@tracer.capture_method
@event_source(data_class=SQSEvent)
def lambda_handler(event: SQSEvent, context: LambdaContext):
    for record in event.records:
        http_method = record.message_attributes.get("HttpMethod", {}).get("stringValue")

        if http_method == "POST":
            create_property(record.json_body)
        elif http_method == "PUT":
            update_property(record.json_body)
        elif http_method is None:
            # Message from EventBridge → SQS (ContractStatusChanged envelope)
            body = record.json_body
            handle_contract_status_changed(body.get("detail", {}))
        else:
            raise Exception(f"Unable to handle HttpMethod {http_method}")


@tracer.capture_method
def create_property(event: dict) -> None:
    """Create a new property listing with status NEW.

    Execution logic:
        If property does not exist or status is CANCELLED / EXPIRED
        → create/replace record with status = NEW
        else
        → log and skip (property already active)
    """
    address = event["address"]
    pk = f"PROPERTY#{address['country']}#{address['city']}"
    sk = f"{address['street']}#{address['number']}"
    property_id = f"{pk}#{sk}"

    current_date = datetime.now(timezone.utc).isoformat()
    property_item = {
        "PK": pk,
        "SK": sk,
        "property_id": property_id,
        "seller_name": event["seller_name"],
        "address": address,
        "description": event.get("description", ""),
        "status": PropertyStatus.NEW.name,
        "created_at": current_date,
        "last_modified_at": current_date,
    }

    logger.info({"Creating property": property_item, "From event": event})

    try:
        response = table.put_item(
            Item=property_item,
            ConditionExpression=Attr("PK").not_exists()
            | Attr("status").is_in([PropertyStatus.CANCELLED.name, PropertyStatus.EXPIRED.name]),
        )
        logger.info(f'var:response - "{response}"')

        tracer.put_annotation(key="PropertyStatus", value=property_item["status"])
        metrics.add_metric(name="PropertyCreated", unit=MetricUnit.Count, value=1)

    except ClientError as e:
        code = e.response["Error"]["Code"]
        if code == "ConditionalCheckFailedException":
            logger.info(f"Property {property_id} already has an active listing — skipping create.")
        else:
            raise e


@tracer.capture_method
def update_property(event: dict) -> None:
    """Update an existing property listing's description or address.

    Execution logic:
        If property exists and status is NEW or UNDER_CONTRACT
        → apply the update
        else
        → log and skip
    """
    logger.info({"Updating property": event})

    pk, sk = _parse_pk_sk(event["property_id"])

    update_parts = []
    expr_values: dict = {":m": datetime.now(timezone.utc).isoformat()}
    expr_names: dict = {}

    if "description" in event:
        update_parts.append("description=:d")
        expr_values[":d"] = event["description"]

    if "address" in event:
        update_parts.append("address=:a")
        expr_values[":a"] = event["address"]

    update_parts.append("last_modified_at=:m")
    update_expression = "set " + ", ".join(update_parts)

    call_kwargs: dict = {
        "Key": {"PK": pk, "SK": sk},
        "UpdateExpression": update_expression,
        "ConditionExpression": Attr("PK").exists()
        & Attr("status").is_in([PropertyStatus.NEW.name, PropertyStatus.UNDER_CONTRACT.name]),
        "ExpressionAttributeValues": expr_values,
        "ReturnValues": "UPDATED_NEW",
    }
    if expr_names:
        call_kwargs["ExpressionAttributeNames"] = expr_names

    try:
        response = table.update_item(**call_kwargs)
        logger.info(f'var:response - "{response}"')
        tracer.put_annotation(key="PropertyId", value=event["property_id"])

    except ClientError as e:
        code = e.response["Error"]["Code"]
        if code == "ConditionalCheckFailedException":
            logger.exception(f"Unable to update property {event['property_id']} — not found or status not editable.")
        elif code == "ResourceNotFoundException":
            logger.exception(f"Property {event['property_id']} not found.")
        else:
            raise e


@tracer.capture_method
def handle_contract_status_changed(detail: dict) -> None:
    """React to a ContractStatusChanged event and update the property status accordingly."""
    property_id = detail.get("property_id")
    contract_status = detail.get("contract_status")

    if not property_id or not contract_status:
        logger.warning({"Skipping malformed ContractStatusChanged event": detail})
        return

    new_property_status = _CONTRACT_TO_PROPERTY_STATUS.get(contract_status)
    if not new_property_status:
        logger.warning(f"Unknown contract status '{contract_status}' — no property update performed.")
        return

    logger.info({"ContractStatusChanged": detail, "NewPropertyStatus": new_property_status})

    pk, sk = _parse_pk_sk(property_id)

    try:
        response = table.update_item(
            Key={"PK": pk, "SK": sk},
            UpdateExpression="set #status=:s, last_modified_at=:m",
            ConditionExpression=Attr("PK").exists(),
            ExpressionAttributeNames={"#status": "status"},
            ExpressionAttributeValues={
                ":s": new_property_status,
                ":m": datetime.now(timezone.utc).isoformat(),
            },
            ReturnValues="UPDATED_NEW",
        )
        logger.info(f'var:response - "{response}"')

        tracer.put_annotation(key="PropertyStatus", value=new_property_status)
        metrics.add_metric(name="PropertyStatusUpdated", unit=MetricUnit.Count, value=1)

    except ClientError as e:
        code = e.response["Error"]["Code"]
        if code == "ConditionalCheckFailedException":
            logger.exception(f"Property {property_id} not found — cannot update status from contract event.")
        else:
            raise e
