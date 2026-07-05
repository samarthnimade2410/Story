"""User-related Beanie document and Pydantic models."""

from beanie import Document
from pydantic import BaseModel, Field, field_validator
from datetime import datetime, timezone
from typing import Optional
import uuid
import re

class UserBase(BaseModel):
    """Common fields shared across user representations."""

    public_id: uuid.UUID = Field(default_factory=uuid.uuid4)
    username: str
    is_guest: bool = Field(default=False)
    created_at: datetime = Field(default_factory=lambda: datetime.now(timezone.utc))


class User(Document, UserBase):
    """MongoDB document representing an application user."""
    public_id: uuid.UUID = Field(default_factory=uuid.uuid4)
    hashed_password: Optional[str] = None


class UserPublic(UserBase):
    """Public-facing user profile returned by the API."""
    pass


class UserCreate(BaseModel):
    """Schema for user registration requests."""

    username: str
    password: str

    @field_validator('password')
    @classmethod
    def validate_password(cls, v: str) -> str:
        if len(v) < 8:
            raise ValueError('Password must be at least 8 characters long')
        if not re.search(r"[A-Z]", v):
            raise ValueError('Password must contain at least one uppercase letter')
        if not re.search(r"[a-z]", v):
            raise ValueError('Password must contain at least one lowercase letter')
        if not re.search(r"\d", v):
            raise ValueError('Password must contain at least one digit')
        if not re.search(r"[!@#$%^&*(),.?\":{}|<>]", v):
            raise ValueError('Password must contain at least one special character')
        return v
