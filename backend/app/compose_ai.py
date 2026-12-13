"""Write with AI (SPEC C7, states 5 and 6): drafts an email body from what the user asked for, streamed.

Claude runs here, never in the app (A3). Without an Anthropic key the route answers 503 "ai_not_configured";
AI_CLIENT=fake (APP_ENV=dev only) streams a canned draft so the compose screen can be built and tested first.
"""

import asyncio
import logging
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Literal

from .config import Settings

log = logging.getLogger(__name__)

Tone = Literal["friendly", "formal", "short", "detailed"]
Refine = Literal["shorter", "warmer", "formal"]

TONES: dict[str, str] = {
    "friendly": "Warm and natural, like a colleague who gets along with the reader.",
    "formal": "Polite and professional, no slang, complete sentences.",
    "short": "As brief as it can be while still clear: two to four short sentences.",
    "detailed": "Thorough: cover every point the user mentioned, with the context the reader needs.",
}
REFINES: dict[str, str] = {
    "shorter": "Make the previous draft noticeably shorter. Keep every request and fact in it.",
    "warmer": "Make the previous draft warmer and friendlier without adding new content.",
    "formal": "Make the previous draft more formal and professional without adding new content.",
}

# Context limits: the newest thread messages first, each cut to this many characters.
THREAD_MESSAGES = 3
THREAD_CHARS = 6000
MAX_TOKENS = 2048

SYSTEM = """You write email bodies for the owner of a personal mail app, in their voice.

Write only the body of the email: a greeting line, the message, and a short sign-off with the sender's first \
name. No subject line, no signature block, no quoted text, no placeholders like [Name], no commentary before \
or after. Plain text only: no Markdown, no bullet symbols unless the user asked for a list. Separate paragraphs \
with one blank line.

Use facts only from the user's request, the email being replied to, and the current draft. Never invent dates, \
numbers, names or commitments. If the user's request is to rewrite, fix or change the current draft, return the \
whole rewritten draft. Otherwise write the email they asked for, keeping anything already in the current draft \
that still belongs."""


class AINotConfigured(Exception):
    """No Anthropic key yet."""


@dataclass
class DraftRequest:
    prompt: str
    tone: str
    sender_name: str
    sender_email: str
    recipients: list[str]
    subject: str
    existing_body: str = ""
    # (from, date, text) of the thread's messages, oldest first.
    thread: list[tuple[str, str, str]] = field(default_factory=list)
    refine: str | None = None
    previous_draft: str | None = None


def user_message(request: DraftRequest) -> str:
    parts = [
        f"Sender: {request.sender_name or request.sender_email} <{request.sender_email}>",
        f"To: {', '.join(request.recipients) or '(not chosen yet)'}",
        f"Subject: {request.subject or '(none yet)'}",
        f"Tone: {TONES.get(request.tone, TONES['friendly'])}",
    ]
    for sender, date, text in request.thread[-THREAD_MESSAGES:]:
        parts.append(f"<email_being_replied_to from=\"{sender}\" date=\"{date}\">\n{text[:THREAD_CHARS]}\n</email_being_replied_to>")
    if request.existing_body.strip():
        parts.append(f"<current_draft>\n{request.existing_body.strip()}\n</current_draft>")
    if request.refine and request.previous_draft:
        parts.append(f"<previous_draft>\n{request.previous_draft.strip()}\n</previous_draft>")
        parts.append(f"<user_request>\n{request.prompt.strip()}\n</user_request>")
        parts.append(REFINES[request.refine])
    else:
        parts.append(f"<user_request>\n{request.prompt.strip()}\n</user_request>")
    return "\n\n".join(parts)


async def stream_draft(request: DraftRequest, settings: Settings) -> AsyncIterator[str]:
    """Yields the draft's text as it's written. Raises AINotConfigured before yielding if there's no key."""
    if settings.ai_client == "fake":
        if not settings.is_dev:
            raise RuntimeError("AI_CLIENT=fake is only allowed with APP_ENV=dev")
        async for piece in _fake(request):
            yield piece
        return
    if not settings.anthropic_api_key:
        raise AINotConfigured
    import anthropic

    client = anthropic.AsyncAnthropic(api_key=settings.anthropic_api_key)
    # A3: compose assist runs on the smart model. Short emails: low effort keeps the first words quick.
    # Server-side fallback keeps a classifier false positive from failing the draft.
    async with client.beta.messages.stream(
        model=settings.ai_model_smart,
        max_tokens=MAX_TOKENS,
        system=SYSTEM,
        messages=[{"role": "user", "content": user_message(request)}],
        output_config={"effort": "low"},
        betas=["server-side-fallback-2026-07-01"],
        fallbacks="default",
    ) as stream:
        async for text in stream.text_stream:
            yield text
        final = await stream.get_final_message()
    if final.stop_reason == "refusal":
        raise RuntimeError("the model declined to write this draft")
    # TODO(spec): log tokens per feature to `ai_usage` (A3 guardrails) once that table exists (M5).


async def _fake(request: DraftRequest) -> AsyncIterator[str]:
    """A plausible draft built from the request, streamed a word at a time."""
    first = request.recipients[0].split("@")[0].split(" ")[0].split(".")[0].title() if request.recipients else ""
    sender_first = (request.sender_name or request.sender_email.split("@")[0]).split(" ")[0].title()
    ask = request.prompt.strip().rstrip(".") or "Just checking in"
    ask = ask[0].upper() + ask[1:]
    body = f"{ask}."
    if request.refine == "shorter" or request.tone == "short":
        body = ask.split(",")[0] + "."
    elif request.refine == "warmer" or request.tone == "friendly":
        body = f"{ask}. Thanks so much, I really appreciate it."
    elif request.refine == "formal" or request.tone == "formal":
        body = f"I wanted to let you know: {ask[0].lower() + ask[1:]}. Please let me know if you have any questions."
    text = f"Hi {first},\n\n{body}\n\nThanks,\n{sender_first}" if first else f"Hi,\n\n{body}\n\nThanks,\n{sender_first}"
    for index, word in enumerate(text.split(" ")):
        yield word if index == 0 else " " + word
        await asyncio.sleep(0.02)
