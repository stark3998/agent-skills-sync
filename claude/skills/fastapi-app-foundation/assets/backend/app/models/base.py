"""Shared model primitives. Domain models live in sibling modules (users, trips, itinerary, ...)."""

from __future__ import annotations

import uuid
from datetime import UTC, datetime
from enum import StrEnum
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from pydantic import BaseModel, ConfigDict, Field

#: What `ZoneInfo(name)` raises for a name that isn't a usable time zone: `ZoneInfoNotFoundError` (unknown key),
#: `ValueError` (absolute or `..` paths, NUL bytes, tzdata files that aren't zones) and `OSError`. With the `tzdata`
#: wheel installed (python-dateutil requires it), a tzdata directory such as "US" or "Europe" raises
#: IsADirectoryError, and a name too long for the file system raises ENAMETOOLONG.
ZONE_ERRORS: tuple[type[Exception], ...] = (ZoneInfoNotFoundError, ValueError, OSError)


def utc_now() -> datetime:
    return datetime.now(UTC)


def load_zone(name: str | None) -> ZoneInfo | None:
    """The time zone called `name`, or None when `name` is empty or isn't a time zone RoadTrip knows. Never raises:
    use it for every time zone name that comes from a request, a stored doc, the AI or an outside service."""
    if not name:
        return None
    try:
        return ZoneInfo(name)
    except ZONE_ERRORS:
        return None


def new_id(prefix: str = "") -> str:
    raw = uuid.uuid4().hex[:20]
    return f"{prefix}_{raw}" if prefix else raw


class Role(StrEnum):
    viewer = "viewer"
    editor = "editor"
    owner = "owner"

    @property
    def rank(self) -> int:
        return {"viewer": 1, "editor": 2, "owner": 3}[self.value]

    def at_least(self, other: Role) -> bool:
        return self.rank >= other.rank


class Doc(BaseModel):
    """Base for every stored document. `_etag` is kept out of the model and handled by the store layer."""

    model_config = ConfigDict(extra="allow", populate_by_name=True)

    id: str
    type: str
    createdAt: datetime = Field(default_factory=utc_now)
    updatedAt: datetime = Field(default_factory=utc_now)

    def to_doc(self) -> dict:
        return self.model_dump(mode="json", exclude_none=False)


class TripDoc(Doc):
    tripId: str
    createdBy: str | None = None
