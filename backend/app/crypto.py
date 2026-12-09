"""Token vault: provider tokens and message bodies are encrypted at rest (SPEC A2, A3)."""

from functools import lru_cache

from cryptography.fernet import Fernet, InvalidToken

from .config import get_settings


@lru_cache
def _fernet() -> Fernet:
    return Fernet(get_settings().token_vault_key.encode())


def encrypt(value: str | None) -> bytes | None:
    if value is None:
        return None
    return _fernet().encrypt(value.encode())


def decrypt(value: bytes | None) -> str | None:
    if value is None:
        return None
    try:
        return _fernet().decrypt(value).decode()
    except InvalidToken as error:  # wrong key or corrupted row
        raise RuntimeError("Token vault could not decrypt a value; check TOKEN_VAULT_KEY") from error
