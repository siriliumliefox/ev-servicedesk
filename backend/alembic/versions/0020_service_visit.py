"""Add optional structured visits without changing or backfilling existing tickets."""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "0020"
down_revision: str | None = "0019"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "service_visit",
        sa.Column("id", sa.BigInteger(), sa.Identity(), primary_key=True),
        sa.Column("ticket_id", sa.BigInteger(), nullable=False, unique=True),
        sa.Column("state", sa.String(20), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("scheduled_start_at", sa.DateTime(timezone=True)),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.clock_timestamp(),
        ),
        sa.Column(
            "updated_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.clock_timestamp(),
        ),
        sa.ForeignKeyConstraint(["ticket_id"], ["ticket.id"], ondelete="RESTRICT"),
        sa.CheckConstraint(
            "state IN ('pending', 'scheduled', 'arrived', 'in_service', "
            "'ready_for_pickup', 'completed', 'cancelled')",
            name="state",
        ),
        sa.CheckConstraint("version >= 1", name="version"),
        sa.CheckConstraint(
            "(state IN ('pending', 'cancelled') AND scheduled_start_at IS NULL)"
            " OR (state NOT IN ('pending', 'cancelled') AND scheduled_start_at IS NOT NULL)",
            name="schedule",
        ),
    )
    op.execute(
        """
        CREATE FUNCTION service_visit_set_updated_at() RETURNS trigger
        LANGUAGE plpgsql AS $$
        BEGIN
            NEW.updated_at := clock_timestamp();
            IF TG_OP = 'INSERT' THEN
                NEW.created_at := NEW.updated_at;
            END IF;
            RETURN NEW;
        END;
        $$
        """
    )
    op.execute(
        "CREATE TRIGGER trg_set_updated_at BEFORE INSERT OR UPDATE ON service_visit "
        "FOR EACH ROW EXECUTE FUNCTION service_visit_set_updated_at()"
    )
    op.create_table(
        "service_visit_event",
        sa.Column("visit_id", sa.BigInteger(), primary_key=True),
        sa.Column("version", sa.Integer(), primary_key=True),
        sa.Column("actor_id", sa.BigInteger(), nullable=False),
        sa.Column("action", sa.String(20), nullable=False),
        sa.Column("state", sa.String(20), nullable=False),
        sa.Column("scheduled_start_at", sa.DateTime(timezone=True)),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.clock_timestamp(),
        ),
        sa.ForeignKeyConstraint(["visit_id"], ["service_visit.id"], ondelete="RESTRICT"),
        sa.ForeignKeyConstraint(["actor_id"], ["app_user.id"], ondelete="RESTRICT"),
    )
    op.create_index("ix_service_visit_event_actor_id", "service_visit_event", ["actor_id"])
    op.execute(
        "CREATE TRIGGER trg_service_visit_event_append_only BEFORE UPDATE OR DELETE "
        "ON service_visit_event FOR EACH ROW EXECUTE FUNCTION append_only_guard()"
    )


def downgrade() -> None:
    op.drop_table("service_visit_event")
    op.drop_table("service_visit")
    op.execute("DROP FUNCTION service_visit_set_updated_at()")
