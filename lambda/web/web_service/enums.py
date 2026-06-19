from enum import Enum


class PropertyStatus(Enum):
    NEW = 1
    UNDER_CONTRACT = 2
    APPROVED = 3
    CANCELLED = 4
    EXPIRED = 5
