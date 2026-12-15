"""Receive-side authentication hints only. Never trust ARC, forwarded results or a bare sender assertion."""

import re
from collections.abc import Iterable

_RECEIVER = {
    "gmail": ("google.com",),
    "outlook": ("outlook.com", "outlook.office365.com"),
    "icloud": ("icloud.com", "me.com"),
}
_METHOD = re.compile(r"^(spf|dkim|dmarc)\s*=\s*(pass|fail|softfail|neutral|none|temperror|permerror|bestguesspass)\b")


def _matches(host: str, domains: tuple[str, ...]) -> bool:
    return any(host == d or host.endswith("." + d) for d in domains)


def authentication(provider: str, headers: Iterable[tuple[str, str]]) -> dict[str, str] | None:
    """Use only the first Authentication-Results in the receiving trace. Missing is unknown."""
    domains = _RECEIVER.get(provider)
    if not domains:
        return None
    trace = False
    result = None
    for index, (name, value) in enumerate(headers):
        name = name.lower()
        if index >= 100 or name in ("from", "subject", "date", "message-id"):
            break
        if name == "received":
            # Gmail may prepend an internal IPv6-only delivery hop. It cannot establish trust.
            if provider == "gmail" and not trace and re.match(r"^by [a-f0-9:]+:[a-f0-9:]+ with ", value.lower()):
                continue
            by = re.search(r"\bby\s+([a-z0-9.-]+)(?=\s|;|$)", value[:4096].lower())
            if not by or not _matches(by[1].rstrip("."), domains):
                break
            trace = True
            if result is not None:
                break
        if name == "authentication-results":
            if result is not None or len(value) > 8192:
                break
            result = " ".join(value.lower().split())
    if not trace or not result:
        return None

    # Skip comments and quoted values before splitting on method delimiters.
    result = re.sub(r'"(?:[^"\\]|\\.)*"', "", result)
    for _ in range(4):
        result = re.sub(r"\([^()]*\)", "", result)
    if any(c in result for c in '()"'):
        return None
    fields = [part.strip() for part in result.split(";")]
    service = fields[0]
    if provider == "outlook" and _METHOD.match(service):
        # Exchange Online often omits authserv-id. Require its composite stamp too.
        if not any(field.startswith("compauth=") for field in fields):
            return None
    else:
        if not re.fullmatch(r"[a-z0-9.-]+", service) or not _matches(service, domains):
            return None
        if provider == "gmail" and service != "mx.google.com":
            return None
        fields.pop(0)
    checks = {}
    for field in fields:
        match = _METHOD.match(field)
        if match:
            method, status = match.groups()
            # Multiple signatures are normal. A single bad signature is inconclusive.
            if method in checks and method != "dkim":
                return None
            if checks.get(method) != "pass":
                checks[method] = status
    return checks or None
