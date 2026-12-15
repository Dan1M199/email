"""Cache receive-side mail authentication outcomes alongside downloaded messages."""
import sqlalchemy as sa
from alembic import op

revision = "d13e716fc8ba"
down_revision = "b9429d18c5ea"


def upgrade():
    op.add_column("messages", sa.Column("authentication", sa.JSON(), nullable=True))


def downgrade():
    op.drop_column("messages", "authentication")
