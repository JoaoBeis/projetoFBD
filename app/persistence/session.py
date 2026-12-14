"""Ligação ao SQL Server (pyodbc) e helpers de leitura/escrita.

Padrão da Aula 7: uma ligação por operação, parâmetros sempre via "?" (nunca
concatenar valores no SQL) e a ligação fechada com contextlib.closing
(o "with" do pyodbc faz commit/rollback mas NÃO fecha a ligação).
"""
import configparser
import functools
import re
from contextlib import closing
from decimal import Decimal
from pathlib import Path

import pyodbc

CONF_FILE = Path(__file__).parent.parent / "conf.ini"


# ------------------------------------------------------------------------------
# Configuração (app/conf.ini)
# ------------------------------------------------------------------------------
@functools.cache
def _config() -> configparser.ConfigParser:
    assert CONF_FILE.exists(), "Ficheiro app/conf.ini não encontrado"
    config = configparser.ConfigParser()
    config.read(CONF_FILE, encoding="utf-8")
    return config


@functools.cache
def conn_string() -> str:
    db = _config()["database"]
    return (
        f"DRIVER={{{db.get('driver', 'SQL Server')}}};"
        f"SERVER={db['server']};"
        f"DATABASE={db['name']};"
        f"UID={db['username']};"
        f"PWD={db['password']};"
        f"TrustServerCertificate=yes;"
    )


def secret_key() -> str:
    """Chave de sessão do Flask ([app] secret_key)."""
    return _config().get("app", "secret_key", fallback="dev-only-change-me")


def admin_usernames() -> set[str]:
    """Perfil admin = lista de usernames em [app] admins (separados por vírgulas)."""
    raw = _config().get("app", "admins", fallback="")
    return {u.strip().lower() for u in raw.split(",") if u.strip()}


# ------------------------------------------------------------------------------
# Ligação e helpers
# ------------------------------------------------------------------------------
def create_connection():
    return pyodbc.connect(conn_string())


def _value(v):
    """DECIMAL -> float para os templates (formatação "{:,.2f}")."""
    return float(v) if isinstance(v, Decimal) else v


def _rows(cursor) -> list[dict]:
    cols = [c[0] for c in cursor.description]
    return [dict(zip(cols, (_value(v) for v in row))) for row in cursor.fetchall()]


def fetch_all(query: str, params: tuple = ()) -> list[dict]:
    with closing(create_connection()) as conn:
        cursor = conn.cursor()
        cursor.execute(query, params)
        return _rows(cursor)


def fetch_one(query: str, params: tuple = ()) -> dict | None:
    rows = fetch_all(query, params)
    return rows[0] if rows else None


def execute_query(query: str, params: tuple = ()) -> int:
    """INSERT/UPDATE/DELETE de uma só instrução. Devolve as linhas afetadas."""
    with closing(create_connection()) as conn:
        cursor = conn.cursor()
        cursor.execute(query, params)
        conn.commit()
        return cursor.rowcount


def call_proc(proc: str, params: tuple = (), outputs: tuple = ()) -> dict:
    """Executa dbo.<proc> com os parâmetros de entrada em `params` (pela ordem da SP).

    `outputs` = (("nome", "TIPO_SQL"), ...) para os parâmetros OUTPUT, que a SP declara
    a seguir aos de entrada. Devolve {"nome": valor, ...}.
    Os erros das SPs (RAISERROR) saem como pyodbc.Error: usar db_error_message(exc).
    """
    declare = f"DECLARE {', '.join(f'@{n} {t}' for n, t in outputs)}; " if outputs else ""
    args = ["?"] * len(params) + [f"@{n} OUTPUT" for n, _ in outputs]
    select = f" SELECT {', '.join(f'@{n} AS {n}' for n, _ in outputs)};" if outputs else ""
    sql = f"SET NOCOUNT ON; {declare}EXEC dbo.{proc} {', '.join(args)};{select}"

    with closing(create_connection()) as conn:
        cursor = conn.cursor()
        cursor.execute(sql, params)
        result = {}
        if outputs:
            row = cursor.fetchone()
            result = dict(zip((n for n, _ in outputs), row))
        conn.commit()
        return result


def call_proc_rows(proc: str, params: tuple = ()) -> list[dict]:
    """Executa dbo.<proc> que altera dados e devolve um result-set (SELECT)."""
    args = ", ".join(["?"] * len(params))
    sql = f"SET NOCOUNT ON; EXEC dbo.{proc} {args};" if args else f"SET NOCOUNT ON; EXEC dbo.{proc};"
    with closing(create_connection()) as conn:
        cursor = conn.cursor()
        cursor.execute(sql, params)
        rows = _rows(cursor)
        conn.commit()
        return rows


_SQLSERVER_MSG = re.compile(r"\[SQL Server\](.*?)\s*\(\d+\)", re.S)


def db_error_message(exc: pyodbc.Error) -> str:
    """Extrai a mensagem do RAISERROR de uma pyodbc.Error, pronta para flash()."""
    text = str(exc.args[1]) if len(exc.args) > 1 else str(exc)
    match = _SQLSERVER_MSG.search(text)
    return (match.group(1) if match else text).strip()