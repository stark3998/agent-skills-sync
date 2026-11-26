class StoreError(Exception):
    pass


class NotFound(StoreError):
    pass


class Conflict(StoreError):
    """Document with this id already exists."""


class PreconditionFailed(StoreError):
    """ETag mismatch (optimistic concurrency)."""


class StoreUnavailable(StoreError):
    """The database is throttling, unreachable or refusing our credential (maps to 503 `storage_unavailable`)."""
