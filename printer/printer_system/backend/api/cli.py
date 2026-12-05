import argparse
import getpass
import json
import os
import subprocess
import sys

from sqlalchemy import select

from api.bridge import run_bridge
from api.db import SessionLocal
from api.models import User
from api.security import hash_password


def create_user(username: str, role: str) -> None:
    if os.name != "posix" or os.geteuid() != 0:
        raise SystemExit("Run this provisioning command as root on the Linux CUPS host.")
    password = getpass.getpass("Web password (12+ characters): ")
    if len(password) < 12:
        raise SystemExit("Password must contain at least 12 characters.")
    confirmation = getpass.getpass("Confirm password: ")
    if password != confirmation:
        raise SystemExit("Passwords do not match.")

    account = run_bridge("account-exists", username)
    if not account.get("exists"):
        raise SystemExit(f"Create the POSIX account '{username}' before provisioning web access.")

    with SessionLocal() as db:
        if db.scalar(select(User.id).where(User.username == username)):
            raise SystemExit(f"Web account '{username}' already exists.")
        run_bridge("set-role", username, role)
        user = User(
            username=username,
            posix_username=username,
            password_hash=hash_password(password),
            role=role,
        )
        db.add(user)
        db.commit()
    print(f"Provisioned web account '{username}' with role '{role}'.")


def main() -> None:
    parser = argparse.ArgumentParser(description="Provision web access for existing Linux print users.")
    subparsers = parser.add_subparsers(dest="command", required=True)
    create = subparsers.add_parser("create-user")
    create.add_argument("username")
    create.add_argument("role", choices=("admin", "staff", "guest"))
    args = parser.parse_args()
    if args.command == "create-user":
        try:
            create_user(args.username, args.role)
        except Exception as exc:
            print(f"Provisioning failed: {exc}", file=sys.stderr)
            raise SystemExit(1) from exc


if __name__ == "__main__":
    main()
