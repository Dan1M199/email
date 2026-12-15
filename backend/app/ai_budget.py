"""Shared Paper Mail spending ceiling. No prompts or mail are stored in the usage ledger."""
from sqlalchemy import func, select

from .db import sessionmaker
from .models import AIUsage, utcnow

# Tenths of a microdollar per token. Standard, uncached calls only.
# https://platform.claude.com/docs/en/about-claude/pricing
RATES = {"claude-haiku-5-5": (1, 5), "claude-sonnet-5-5": (20, 100)}
UNITS_PER_CENT = 100_000


class BudgetReached(Exception):
    pass


def cost(model, inputs, outputs, long_prompt=None):
    if model not in RATES:
        raise BudgetReached("No verified price for this model")
    if model == "claude-haiku-5-5" and (inputs > 100_000 if long_prompt is None else long_prompt):
        return inputs * 5 + outputs * 25
    incoming, outgoing = RATES[model]
    return inputs * incoming + outputs * outgoing


async def reserve(settings, feature, model, prompt, limit):
    # Upper bound for text inputs, plus envelope/tool overhead. Keep the reservation
    # if a stream breaks and we cannot establish what was billed.
    inputs = len(prompt.encode()) + 2048
    async with sessionmaker()() as session:
        await session.execute(select(func.pg_advisory_xact_lock(0x41534B)))
        month = utcnow().replace(day=1, hour=0, minute=0, second=0, microsecond=0)
        long_prompt = AIUsage.input_tokens > 100_000
        rows = await session.execute(select(AIUsage.model, AIUsage.feature, long_prompt, func.sum(AIUsage.input_tokens),
                                            func.sum(AIUsage.output_tokens))
                                     .where(AIUsage.created_at >= month)
                                     .group_by(AIUsage.model, AIUsage.feature, long_prompt))
        spent = ask_tokens = 0
        for name, task, long_request, incoming, outgoing in rows:
            spent += cost(name, incoming, outgoing, long_request)
            if task.startswith("ask-"):
                ask_tokens += incoming + outgoing
        if spent + cost(model, inputs, limit) > settings.ai_monthly_cents * UNITS_PER_CENT:
            raise BudgetReached
        if feature.startswith("ask-") and ask_tokens + inputs + limit > settings.ask_monthly_tokens:
            raise BudgetReached
        usage = AIUsage(feature=feature, model=model, input_tokens=inputs, output_tokens=limit)
        session.add(usage)
        await session.commit()
        return usage


async def settle(usage, actual):
    async with sessionmaker()() as session:
        usage.input_tokens = actual.input_tokens
        usage.output_tokens = actual.output_tokens
        session.add(usage)
        await session.commit()
