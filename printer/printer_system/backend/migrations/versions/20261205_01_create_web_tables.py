"""Create web authentication and audit tables.

Revision ID: 20261205_01
Revises:
"""
from alembic import op
import sqlalchemy as sa

revision = "20261205_01"
down_revision = None
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "users",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("username", sa.String(length=64), nullable=False),
        sa.Column("posix_username", sa.String(length=64), nullable=False),
        sa.Column("email", sa.String(length=254), nullable=True),
        sa.Column("password_hash", sa.String(length=256), nullable=False),
        sa.Column("role", sa.String(length=16), nullable=False),
        sa.Column("active", sa.Boolean(), nullable=False),
        sa.Column("failed_login_attempts", sa.Integer(), nullable=False),
        sa.Column("locked_until", sa.Integer(), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint("role IN ('admin', 'staff', 'guest')", name="ck_users_role"),
    )
    op.create_index("ix_users_username", "users", ["username"], unique=True)
    op.create_index("ix_users_posix_username", "users", ["posix_username"], unique=True)
    op.create_index("ix_users_role", "users", ["role"])

    op.create_table(
        "login_sessions",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("user_id", sa.Integer(), nullable=False),
        sa.Column("token_hash", sa.String(length=64), nullable=False),
        sa.Column("csrf_token", sa.String(length=64), nullable=False),
        sa.Column("expires_at", sa.Integer(), nullable=False),
        sa.Column("revoked_at", sa.Integer(), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], ondelete="CASCADE"),
    )
    op.create_index("ix_login_sessions_user_id", "login_sessions", ["user_id"])
    op.create_index("ix_login_sessions_token_hash", "login_sessions", ["token_hash"], unique=True)
    op.create_index("ix_login_sessions_expires_at", "login_sessions", ["expires_at"])

    op.create_table(
        "web_audit_events",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("user_id", sa.Integer(), nullable=True),
        sa.Column("action", sa.String(length=64), nullable=False),
        sa.Column("details", sa.Text(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], ondelete="SET NULL"),
    )
    op.create_index("ix_web_audit_events_user_id", "web_audit_events", ["user_id"])
    op.create_index("ix_web_audit_events_action", "web_audit_events", ["action"])

    op.create_table(
        "scheduling_runs",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("user_id", sa.Integer(), nullable=False),
        sa.Column("algorithm", sa.String(length=16), nullable=False),
        sa.Column("time_quantum", sa.Integer(), nullable=False),
        sa.Column("average_waiting_time", sa.Float(), nullable=False),
        sa.Column("average_turnaround_time", sa.Float(), nullable=False),
        sa.Column("average_response_time", sa.Float(), nullable=False),
        sa.Column("context_switches", sa.Integer(), nullable=False),
        sa.Column("result_json", sa.Text(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["user_id"], ["users.id"], ondelete="CASCADE"),
    )
    op.create_index("ix_scheduling_runs_user_id", "scheduling_runs", ["user_id"])
    op.create_index("ix_scheduling_runs_algorithm", "scheduling_runs", ["algorithm"])


def downgrade() -> None:
    op.drop_index("ix_scheduling_runs_algorithm", table_name="scheduling_runs")
    op.drop_index("ix_scheduling_runs_user_id", table_name="scheduling_runs")
    op.drop_table("scheduling_runs")
    op.drop_index("ix_web_audit_events_action", table_name="web_audit_events")
    op.drop_index("ix_web_audit_events_user_id", table_name="web_audit_events")
    op.drop_table("web_audit_events")
    op.drop_index("ix_login_sessions_expires_at", table_name="login_sessions")
    op.drop_index("ix_login_sessions_token_hash", table_name="login_sessions")
    op.drop_index("ix_login_sessions_user_id", table_name="login_sessions")
    op.drop_table("login_sessions")
    op.drop_index("ix_users_role", table_name="users")
    op.drop_index("ix_users_posix_username", table_name="users")
    op.drop_index("ix_users_username", table_name="users")
    op.drop_table("users")
