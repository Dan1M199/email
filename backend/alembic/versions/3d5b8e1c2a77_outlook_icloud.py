"""outlook and icloud: provider sync state, longer provider ids

Revision ID: 3d5b8e1c2a77
Revises: 7c1e2f9a4b10
Create Date: 2026-12-10 12:00:00
"""
from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op


revision: str = '3d5b8e1c2a77'
down_revision: str | None = '7c1e2f9a4b10'
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column('accounts', sa.Column('sync_state', sa.JSON(), nullable=True))
    op.alter_column('accounts', 'snooze_label_id', type_=sa.Text(), existing_type=sa.String(length=128))
    # iCloud IDs carry the mailbox name.
    op.alter_column('messages', 'provider_id', type_=sa.Text(), existing_type=sa.String(length=128))


def downgrade() -> None:
    op.alter_column('messages', 'provider_id', type_=sa.String(length=128), existing_type=sa.Text())
    op.alter_column('accounts', 'snooze_label_id', type_=sa.String(length=128), existing_type=sa.Text())
    op.drop_column('accounts', 'sync_state')
