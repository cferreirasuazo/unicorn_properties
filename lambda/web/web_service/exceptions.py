import json


class PropertyNotFoundException(Exception):
    def __init__(self, message=None, status_code=None, details=None):
        super(PropertyNotFoundException, self).__init__()

        self.message = message or "No property found for the specified ID"
        self.status_code = status_code or 400
        self.details = details or {}

        self.apigw_return = {"statusCode": self.status_code, "body": json.dumps({"message": self.message})}
