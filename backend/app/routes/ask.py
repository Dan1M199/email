"""Ask (A3/C9). Stream progress immediately, release claims only after verification."""
import asyncio
import json
import logging
from zoneinfo import ZoneInfo

from fastapi import APIRouter
from fastapi.responses import StreamingResponse
from sqlalchemy import select

from ..ai_budget import BudgetReached
from ..ask import answer
from ..ask.search import AskRequest, SPEND, read, scope, search, terms
from ..db import sessionmaker
from ..models import Account, Message, utcnow
from ..security import AppSettings, CurrentUser

router = APIRouter(prefix="/v1", tags=["ask"])
log = logging.getLogger(__name__)


def event(name, data):
    return f"event: {name}\ndata: {json.dumps(data)}\n\n"


async def events(req, user_id, settings):
    ai = (req.cloud_ai and settings.ask_ai_enabled and settings.ai_client == "anthropic"
          and bool(settings.anthropic_api_key) and settings.ask_monthly_tokens > 0)
    notice = None
    spending = req.is_question and SPEND.search(req.context)
    yield event("plan", {"intent": "aggregate" if spending else "answer" if req.is_question else "search"})
    rows, truncated = await search(req, user_id, settings)
    selected = rows[:8]
    prompt = {"question": req.question, "previous": req.previous if req.context != req.question else "",
              "today": utcnow().astimezone(ZoneInfo(req.tz)).date().isoformat()}
    if req.is_question and ai and not spending and (not rows or len(rows) > 8):
        candidates = [[i, r.received_at.date().isoformat(), r.from_name[:80], r.subject[:150],
                       r.snippet[:250]] for i, r in enumerate(rows)]
        try:
            plan = await answer.generate(settings, "ask-rank", answer.RANK, dict(prompt, candidates=candidates),
                                         answer.Plan, 400)
            picks = list(dict.fromkeys(i for i in plan.selected if 0 <= i < len(rows)))
            if picks:
                selected = [rows[i] for i in picks]
            elif plan.keywords:
                wider, _ = await search(req, user_id, settings, terms(" ".join(plan.keywords)))
                if wider:
                    rows = wider
                    selected = rows[:8]
        except BudgetReached:
            ai = False
        except Exception as exc:
            log.warning("Ask ranking unavailable (%s)", type(exc).__name__)
    if spending:
        selected = rows[:20]
    ids = [str(row.id) for row in rows[:20]]
    if not req.is_question:
        yield event("final", {"kind": "results" if ids else "not_found", "matches": ids})
        return
    if ids and not ai and not spending and not answer.can_extract(req.context):
        yield event("final", {"kind": "results", "matches": ids,
                              "notice": "AI is off. Here are matching emails."})
        return
    if selected:
        yield event("sources", {"ids": [str(row.id) for row in selected]})
    gate = asyncio.Semaphore(4)
    docs = [d for d in await asyncio.gather(*(read(row, req, user_id, settings, gate) for row in selected)) if d]
    result = None
    if spending:
        result = answer.total(req.context, docs, truncated or len(rows) > len(docs))
    elif docs:
        if ai:
            try:
                proposal = await answer.generate(settings, "ask-answer", answer.SYSTEM,
                                                 dict(prompt, messages=docs), answer.Answer, 1200)
                result = answer.verified(proposal, docs)
            except BudgetReached:
                notice = "AI budget reached. Searching your mail directly."
            except Exception as exc:
                log.warning("Ask model unavailable (%s)", type(exc).__name__)
                notice = "AI is unavailable. Searching your mail directly."
        else:
            notice = "AI is off. Searching your mail directly."
        if notice:
            result = answer.direct(req.context, docs)
    # Recheck after slow I/O: disconnected accounts and trashed messages cannot be citations.
    async with sessionmaker()() as session:
        current = await session.scalars(select(Message.id).join(Account).where(
            *scope(req, user_id), Message.id.in_([r.id for r in rows])))
        valid = {str(key) for key in current}
    matches = [str(r.id) for r in rows if str(r.id) in valid][:20]
    if result and all(s["message_id"] in valid for s in result["sources"]):
        matches = list(dict.fromkeys([s["message_id"] for s in result["sources"]] + matches))[:20]
        yield event("final", dict(result, matches=matches, notice=notice))
    else:
        yield event("final", {"kind": "not_found", "matches": matches[:3], "notice": notice})


@router.post("/ask")
async def ask(req: AskRequest, user: CurrentUser, settings: AppSettings):
    async def stream():
        try:
            async with asyncio.timeout(35):
                async for part in events(req, user.id, settings):
                    yield part
        except Exception as exc:
            log.warning("Ask failed (%s)", type(exc).__name__)
            yield event("error", {"code": "unavailable"})

    return StreamingResponse(stream(), media_type="text/event-stream",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})
