"""account nickname

Revision ID: 7c1e2f9a4b10
Revises: 0208b7db0841
Create Date: 2026-12-09 10:00:00
"""
from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op


revision: str = '7c1e2f9a4b10'
down_revision: str | None = '0208b7db0841'
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column('accounts', sa.Column('nickname', sa.String(length=64), nullable=True))


def downgrade() -> None:
    op.drop_column('accounts', 'nickname')
