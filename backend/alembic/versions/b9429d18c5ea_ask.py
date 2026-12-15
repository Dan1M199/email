"""Ask search indexes and token accounting."""
from alembic import op
import sqlalchemy as sa

revision = "b9429d18c5ea"
down_revision = "91ae128cc0ff"


def upgrade():
    op.create_table("ask_chunks",
        sa.Column("message_id", sa.UUID, sa.ForeignKey("messages.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("ordinal", sa.Integer, primary_key=True),
        sa.Column("terms", sa.ARRAY(sa.BigInteger), nullable=False))
    op.create_index("ix_ask_terms", "ask_chunks", ["terms"], postgresql_using="gin")
    op.create_table("ai_usage",
        sa.Column("id", sa.BigInteger, primary_key=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, index=True),
        sa.Column("feature", sa.String(32), nullable=False),
        sa.Column("model", sa.String(128), nullable=False),
        sa.Column("input_tokens", sa.Integer, nullable=False),
        sa.Column("output_tokens", sa.Integer, nullable=False))
    op.execute("""CREATE INDEX ix_ask_mail ON messages USING gin ((
        setweight(to_tsvector('english', subject), 'A') ||
        setweight(to_tsvector('english', from_name || ' ' || translate(from_email, '@.', '  ')), 'B') ||
        setweight(to_tsvector('english', snippet), 'C')
    )) WHERE in_inbox AND NOT gone AND NOT is_trashed AND snoozed_until IS NULL""")


def downgrade():
    op.drop_index("ix_ask_mail", table_name="messages")
    op.drop_table("ai_usage")
    op.drop_table("ask_chunks")
