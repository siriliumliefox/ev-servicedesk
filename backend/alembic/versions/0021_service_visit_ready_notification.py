"""One private in-app notification for a ready service visit; no legacy backfill."""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "0021"
down_revision: str | None = "0020"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

VISIT_TARGET = (
    "(type::text = 'service_visit_ready') = (service_visit_id IS NOT NULL) "
    "AND (service_visit_id IS NULL OR (target_vehicle_model_id IS NULL "
    "AND firmware_release_id IS NULL))"
)
FIRMWARE_HAS_RELEASE = "type <> 'firmware' OR firmware_release_id IS NOT NULL"
MAINTENANCE_TARGET = (
    "(type = 'maintenance') = (vehicle_id IS NOT NULL) "
    "AND (vehicle_id IS NULL) = (aggregate_type_id IS NULL)"
)

# Exact analytics_reminder_fact definition from 0013. PostgreSQL disallows changing
# a referenced column's enum OID. Rebuild this derived cache only on downgrade.
REMINDER_FACT_SQL = """
    CREATE MATERIALIZED VIEW analytics_reminder_fact AS
        SELECT f.recipient_id, f.created_on, f.vehicle_model_id,
               EXISTS (
                   SELECT 1
                   FROM notification_delivery d
                   JOIN push_token p ON p.id = d.push_token_id
                   WHERE d.notification_id = f.notification_id
                     AND p.user_id = f.user_id
                     AND d.opened_at IS NOT NULL
               ) AS opened,
               EXISTS (
                   SELECT 1
                   FROM maintenance_record m
                   WHERE m.vehicle_id = f.vehicle_id
                     AND m.performed_at BETWEEN f.created_on AND f.created_on + 30
               ) AS has_maintenance
        FROM (
            SELECT r.id AS recipient_id, r.user_id, n.id AS notification_id, n.vehicle_id,
                   (n.created_at AT TIME ZONE 'Europe/Minsk')::date AS created_on,
                   v.vehicle_model_id
            FROM notification n
            JOIN notification_recipient r ON r.notification_id = n.id
            JOIN vehicle v ON v.id = n.vehicle_id
            WHERE n.type = 'maintenance'
        ) f
    WITH DATA
"""


def upgrade() -> None:
    op.execute("ALTER TYPE notification_type ADD VALUE 'service_visit_ready'")
    op.add_column("notification", sa.Column("service_visit_id", sa.BigInteger(), nullable=True))
    op.create_foreign_key(
        "fk_notification_service_visit_id_service_visit",
        "notification",
        "service_visit",
        ["service_visit_id"],
        ["id"],
        ondelete="CASCADE",
    )
    op.create_unique_constraint(
        "uq_notification_service_visit_id", "notification", ["service_visit_id"]
    )
    # PostgreSQL may not use a freshly added enum value before COMMIT. Compare as text here.
    op.create_check_constraint(
        op.f("ck_notification_service_visit_target"), "notification", VISIT_TARGET
    )


def downgrade() -> None:
    # Cascades only the ready notifications' recipients (they never have deliveries).
    op.execute("DELETE FROM notification WHERE type::text = 'service_visit_ready'")
    op.drop_constraint(op.f("ck_notification_service_visit_target"), "notification", type_="check")
    op.drop_column("notification", "service_visit_id")
    # These expressions depend on the old enum OID. Recreate them after replacing the type.
    op.drop_index("ix_notification_published", table_name="notification")
    op.drop_constraint(op.f("ck_notification_maintenance_target"), "notification", type_="check")
    op.drop_constraint(op.f("ck_notification_firmware_has_release"), "notification", type_="check")
    op.execute("DROP MATERIALIZED VIEW analytics_reminder_fact")
    op.execute("ALTER TYPE notification_type RENAME TO notification_type_with_visit")
    op.execute("CREATE TYPE notification_type AS ENUM ('firmware', 'maintenance', 'news', 'promo')")
    op.execute(
        "ALTER TABLE notification ALTER COLUMN type TYPE notification_type "
        "USING type::text::notification_type"
    )
    op.execute("DROP TYPE notification_type_with_visit")
    op.create_check_constraint(
        op.f("ck_notification_firmware_has_release"), "notification", FIRMWARE_HAS_RELEASE
    )
    op.create_check_constraint(
        op.f("ck_notification_maintenance_target"), "notification", MAINTENANCE_TARGET
    )
    op.create_index(
        "ix_notification_published",
        "notification",
        [sa.text("created_at DESC"), sa.text("id DESC")],
        postgresql_where=sa.text("type IN ('firmware', 'news', 'promo')"),
    )

    op.execute(REMINDER_FACT_SQL)
    op.execute(
        "CREATE UNIQUE INDEX uq_analytics_reminder_fact_recipient_id "
        "ON analytics_reminder_fact (recipient_id)"
    )
    op.execute(
        "CREATE INDEX ix_analytics_reminder_fact_created_on "
        "ON analytics_reminder_fact (created_on, vehicle_model_id)"
    )
    op.execute(
        "UPDATE analytics_refresh SET refreshed_at = clock_timestamp() "
        "WHERE view_name = 'analytics_reminder_fact'"
    )
