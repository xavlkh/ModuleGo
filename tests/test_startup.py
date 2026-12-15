"""Startup behaviour when PostgreSQL is unavailable."""

import psycopg2
import pytest

import app as app_module


def _fail_db_init(monkeypatch, error):
    monkeypatch.setattr(app_module, 'use_sqlite_reviews', lambda: False)
    monkeypatch.setattr(app_module, 'use_postgres', lambda: True)

    def fail(_app):
        raise error

    monkeypatch.setattr(app_module, '_init_pg_db', fail)


def test_create_app_serves_when_postgres_is_unreachable(monkeypatch, caplog):
    _fail_db_init(monkeypatch, psycopg2.OperationalError('connection refused'))

    created = app_module.create_app()

    assert created is not None
    assert 'PostgreSQL unavailable at startup' in caplog.text


def test_create_app_still_propagates_non_database_errors(monkeypatch):
    _fail_db_init(monkeypatch, RuntimeError('unexpected'))

    with pytest.raises(RuntimeError, match='unexpected'):
        app_module.create_app()
