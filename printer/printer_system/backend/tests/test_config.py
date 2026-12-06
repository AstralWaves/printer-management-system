import pytest

from api.config import _normalize_database_url


@pytest.mark.parametrize(
    ("database_url", "expected"),
    [
        ("postgres://user:pass@host/db", "postgresql+psycopg://user:pass@host/db"),
        ("postgresql://user:pass@host/db", "postgresql+psycopg://user:pass@host/db"),
        ("sqlite:///./data/printos.sqlite3", "sqlite:///./data/printos.sqlite3"),
    ],
)
def test_normalize_database_url(database_url: str, expected: str) -> None:
    assert _normalize_database_url(database_url) == expected
