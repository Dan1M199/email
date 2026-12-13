"""Registered devices and idempotent push delivery state."""
from alembic import op
import sqlalchemy as sa

revision = "91ae128cc0ff"
down_revision = "3d5b8e1c2a77"


def upgrade():
    op.create_table("push_devices",
        sa.Column("id", sa.UUID, primary_key=True),
        sa.Column("user_id", sa.UUID, sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True),
        sa.Column("token", sa.String(256), unique=True, nullable=False),
        sa.Column("environment", sa.String(16), nullable=False),
        sa.Column("secret", sa.LargeBinary, nullable=False),
        sa.Column("preferences", sa.JSON, nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("cursor", sa.BigInteger, nullable=False))
    op.create_table("push_deliveries",
        sa.Column("device_id", sa.UUID, sa.ForeignKey("push_devices.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("message_id", sa.UUID, primary_key=True),
        sa.Column("removed", sa.Boolean, nullable=False))


def downgrade():
    op.drop_table("push_deliveries")
    op.drop_table("push_devices")
