"""
OpenVPN WebUI - Authentication Module
Simple token-based auth (stdlib only). In-memory session store.
"""

import os
import hashlib
import secrets
import time
from functools import wraps

ADMIN_PASSWORD = os.environ.get("WEBUI_PASSWORD", "admin")
TOKEN_TTL = int(os.environ.get("WEBUI_TOKEN_TTL", "86400"))  # 24h default

# In-memory token store: {token: expiry_timestamp}
_tokens = {}


def generate_token():
    """Generate a random session token."""
    return secrets.token_hex(32)


def verify_password(password):
    """Check if the provided password matches."""
    # Constant-time-ish comparison
    return secrets.compare_digest(password, ADMIN_PASSWORD)


def create_session():
    """Create a new session, return token."""
    token = generate_token()
    _tokens[token] = time.time() + TOKEN_TTL
    # Clean up expired tokens
    _cleanup()
    return token


def validate_token(token):
    """Check if a token is valid. Returns True/False."""
    if not token:
        return False
    expiry = _tokens.get(token)
    if expiry is None:
        return False
    if time.time() > expiry:
        del _tokens[token]
        return False
    return True


def revoke_token(token):
    """Revoke/invalidate a token."""
    _tokens.pop(token, None)


def _cleanup():
    """Remove expired tokens."""
    now = time.time()
    expired = [t for t, e in _tokens.items() if now > e]
    for t in expired:
        del _tokens[t]
