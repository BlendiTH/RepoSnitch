import os
import sqlite3
from datetime import datetime, timezone
from flask import Flask, render_template, request, redirect, url_for, jsonify
from scanner import run_repo_audit

app = Flask(__name__)

DATABASE_URL = os.environ.get("DATABASE_URL", "")
_db_initialized = False


def get_db_connection():
    """return a postgresql connection when database_url is set, else local sqlite."""
    if DATABASE_URL.startswith("postgres"):
        import psycopg2
        from psycopg2.extras import RealDictCursor
        conn = psycopg2.connect(DATABASE_URL, cursor_factory=RealDictCursor)
        return conn, "%s"
    conn = sqlite3.connect("local_audit.db", timeout=10)
    conn.row_factory = sqlite3.Row
    return conn, "?"


def init_db():
    """initialize database tables once per worker process."""
    global _db_initialized
    if _db_initialized:
        return
    conn, _ = get_db_connection()
    try:
        cur = conn.cursor()
        if DATABASE_URL.startswith("postgres"):
            cur.execute("""
                CREATE TABLE IF NOT EXISTS scans (
                    id SERIAL PRIMARY KEY,
                    repo_url TEXT NOT NULL,
                    scanned_at TIMESTAMP NOT NULL,
                    secrets_count INTEGER NOT NULL,
                    deps_count INTEGER NOT NULL,
                    total_findings INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS findings (
                    id SERIAL PRIMARY KEY,
                    scan_id INTEGER REFERENCES scans(id) ON DELETE CASCADE,
                    category TEXT NOT NULL,
                    severity TEXT NOT NULL,
                    file_path TEXT NOT NULL,
                    locator TEXT NOT NULL,
                    title TEXT NOT NULL,
                    detail TEXT NOT NULL
                );
            """)
        else:
            cur.executescript("""
                CREATE TABLE IF NOT EXISTS scans (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    repo_url TEXT NOT NULL,
                    scanned_at TEXT NOT NULL,
                    secrets_count INTEGER NOT NULL,
                    deps_count INTEGER NOT NULL,
                    total_findings INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS findings (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    scan_id INTEGER NOT NULL,
                    category TEXT NOT NULL,
                    severity TEXT NOT NULL,
                    file_path TEXT NOT NULL,
                    locator TEXT NOT NULL,
                    title TEXT NOT NULL,
                    detail TEXT NOT NULL
                );
            """)
        conn.commit()
        _db_initialized = True
    finally:
        conn.close()


def fetch_recent_scans(limit: int = 10) -> list[dict]:
    """fetch the most recent scan summaries."""
    conn, _ = get_db_connection()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT id, repo_url, scanned_at, secrets_count, deps_count, total_findings "
            f"FROM scans ORDER BY id DESC LIMIT {int(limit)}"
        )
        return [dict(row) for row in cur.fetchall()]
    finally:
        conn.close()


@app.route("/", methods=["GET"])
def index():
    init_db()
    return render_template("index.html", recent_scans=fetch_recent_scans(), error=None)


@app.route("/scan", methods=["POST"])
def scan():
    init_db()
    repo_url = request.form.get("repo_url", "").strip()
    try:
        audit = run_repo_audit(repo_url)
    except (ValueError, RuntimeError) as exc:
        return render_template("index.html", recent_scans=fetch_recent_scans(), error=str(exc)), 400
    except Exception:
        return render_template(
            "index.html",
            recent_scans=fetch_recent_scans(),
            error="An unexpected error occurred while auditing the repository.",
        ), 500

    conn, ph = get_db_connection()
    try:
        cur = conn.cursor()
        now_str = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
        # sum actual secret and dependency findings so limitation notes don't inflate totals
        total = audit["secrets_count"] + audit["deps_count"]

        if DATABASE_URL.startswith("postgres"):
            cur.execute(
                f"INSERT INTO scans (repo_url, scanned_at, secrets_count, deps_count, total_findings) "
                f"VALUES ({ph}, {ph}, {ph}, {ph}, {ph}) RETURNING id",
                (audit["repo_url"], now_str, audit["secrets_count"], audit["deps_count"], total),
            )
            scan_id = cur.fetchone()["id"]
        else:
            cur.execute(
                f"INSERT INTO scans (repo_url, scanned_at, secrets_count, deps_count, total_findings) "
                f"VALUES ({ph}, {ph}, {ph}, {ph}, {ph})",
                (audit["repo_url"], now_str, audit["secrets_count"], audit["deps_count"], total),
            )
            scan_id = cur.lastrowid

        if audit["findings"]:
            rows = [
                (
                    scan_id,
                    item["category"],
                    item["severity"],
                    item["file_path"],
                    item["locator"],
                    item["title"],
                    item["detail"],
                )
                for item in audit["findings"]
            ]
            cur.executemany(
                f"INSERT INTO findings (scan_id, category, severity, file_path, locator, title, detail) "
                f"VALUES ({ph}, {ph}, {ph}, {ph}, {ph}, {ph}, {ph})",
                rows,
            )

        conn.commit()
    finally:
        conn.close()

    return redirect(url_for("results", scan_id=scan_id))


@app.route("/scan/<int:scan_id>", methods=["GET"])
def results(scan_id: int):
    init_db()
    conn, ph = get_db_connection()
    try:
        cur = conn.cursor()
        cur.execute(f"SELECT * FROM scans WHERE id = {ph}", (scan_id,))
        scan_row = cur.fetchone()
        if not scan_row:
            return redirect(url_for("index"))

        cur.execute(f"SELECT * FROM findings WHERE scan_id = {ph} ORDER BY id ASC", (scan_id,))
        finding_rows = [dict(r) for r in cur.fetchall()]
    finally:
        conn.close()

    return render_template("results.html", scan=dict(scan_row), findings=finding_rows)


@app.route("/health", methods=["GET"])
def health():
    return jsonify({"status": "ok"}), 200


if __name__ == "__main__":
    init_db()
    app.run(host="0.0.0.0", port=5000)