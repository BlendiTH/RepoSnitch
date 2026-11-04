import json
import os
import re
import shutil
import subprocess
import tempfile
from urllib.parse import urlparse
import requests

# detection regex rules (crit/high)
SECRET_PATTERNS = [
    {
        "name": "AWS Access Key ID",
        "severity": "HIGH",
        "regex": re.compile(r"\b(AKIA[0-9A-Z]{16})\b"),
    },
    {
        "name": "AWS Secret Access Key",
        "severity": "CRITICAL",
        "regex": re.compile(
            r"(?i)aws[_\-\s]*(?:secret)?[_\-\s]*(?:access)?[_\-\s]*key\s*[:=]\s*['\"]([A-Za-z0-9/+=]{40})['\"]"
        ),
    },
    {
        "name": "GitHub Personal or App Token",
        "severity": "CRITICAL",
        "regex": re.compile(r"\b(gh[pousr]_[A-Za-z0-9_]{36,255})\b"),
    },
    {
        "name": "Private Key Block",
        "severity": "CRITICAL",
        "regex": re.compile(r"(-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----)"),
    },
    {
        "name": "Hardcoded API Key or Password",
        "severity": "HIGH",
        "regex": re.compile(
            r"(?i)\b(?:api[_-]?key|secret[_-]?key|password|passwd|auth[_-]?token)\s*[:=]\s*['\"]([A-Za-z0-9_\-/.+=]{12,64})['\"]"
        ),
    },
]

SKIP_DIRS = {".git", "node_modules", "vendor", "dist", "build", "__pycache__", ".venv", "venv"}
SKIP_EXTENSIONS = {
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".pdf",
    ".zip", ".tar", ".gz", ".jar", ".exe", ".bin", ".pyc", ".woff", ".woff2",
}

OSV_BATCH_URL = "https://api.osv.dev/v1/querybatch"
OSV_VULN_URL = "https://api.osv.dev/v1/vulns/"


def validate_github_url(url: str) -> str:
    """check if url points to a public github repo"""
    cleaned = url.strip()
    parsed = urlparse(cleaned)
    if parsed.scheme not in ("http", "https") or parsed.netloc.lower() != "github.com":
        raise ValueError("Enter a valid https://github.com/<owner>/<repo> URL")
    parts = [p for p in parsed.path.strip("/").split("/") if p]
    if len(parts) < 2:
        raise ValueError("URL must include both repository owner and name")
    owner, repo = parts[0], parts[1].removesuffix(".git")
    if not re.match(r"^[A-Za-z0-9_.-]+$", owner) or not re.match(r"^[A-Za-z0-9_.-]+$", repo):
        raise ValueError("Invalid characters in repository owner or name")
    return f"https://github.com/{owner}/{repo}.git"


def redact_secret(raw: str) -> str:
    """censor/mask secret in the middle"""
    if len(raw) <= 8:
        return "********"
    return f"{raw[:4]}{'*' * min(12, len(raw) - 8)}{raw[-4:]}"


def scan_secrets(repo_dir: str) -> list[dict]:
    """check repo files & flag regex matches for committed secrets"""
    findings = []
    for root, dirs, files in os.walk(repo_dir):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for filename in files:
            _, ext = os.path.splitext(filename.lower())
            if ext in SKIP_EXTENSIONS:
                continue
            full_path = os.path.join(root, filename)
            rel_path = os.path.relpath(full_path, repo_dir)

            try:
                if os.path.getsize(full_path) > 1_000_000:
                    continue
                with open(full_path, "r", encoding="utf-8", errors="ignore") as f:
                    for line_num, line in enumerate(f, start=1):
                        for rule in SECRET_PATTERNS:
                            match = rule["regex"].search(line)
                            if match:
                                captured = match.group(1) if match.groups() else match.group(0)
                                findings.append({
                                    "category": "secret",
                                    "severity": rule["severity"],
                                    "file_path": rel_path,
                                    "locator": f"{rel_path}:{line_num}",
                                    "title": rule["name"],
                                    "detail": f"Matched pattern ({redact_secret(captured)})",
                                })
            except OSError:
                continue
    return findings


def parse_dependencies(repo_dir: str) -> list[dict]:
    """parse requirements.txt and package.json files across the repo"""
    packages = []
    req_pattern = re.compile(r"^([A-Za-z0-9_.\-]+)\s*(?:==|>=|~=|===)\s*([A-Za-z0-9_.\-+!]+)")

    for root, dirs, files in os.walk(repo_dir):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for filename in files:
            full_path = os.path.join(root, filename)
            rel_path = os.path.relpath(full_path, repo_dir)

            if filename == "requirements.txt":
                try:
                    with open(full_path, "r", encoding="utf-8", errors="ignore") as f:
                        for line in f:
                            stripped = line.split("#", 1)[0].strip()
                            if not stripped or stripped.startswith("-"):
                                continue
                            m = req_pattern.match(stripped)
                            if m:
                                packages.append({
                                    "ecosystem": "PyPI",
                                    "name": m.group(1),
                                    "version": m.group(2),
                                    "file_path": rel_path,
                                })
                except OSError:
                    continue

            elif filename == "package.json":
                try:
                    with open(full_path, "r", encoding="utf-8", errors="ignore") as f:
                        data = json.load(f)
                    for section in ("dependencies", "devDependencies"):
                        deps = data.get(section, {})
                        if not isinstance(deps, dict):
                            continue
                        for pkg_name, raw_ver in deps.items():
                            if not isinstance(raw_ver, str):
                                continue
                            clean_ver = re.sub(r"^[\^~>=<v\s]+", "", raw_ver).strip()
                            if re.match(r"^[0-9]+\.[0-9]+", clean_ver):
                                packages.append({
                                    "ecosystem": "npm",
                                    "name": pkg_name,
                                    "version": clean_ver.split(" ")[0],
                                    "file_path": rel_path,
                                })
                except (OSError, json.JSONDecodeError):
                    continue

    return packages


def extract_severity(vuln_data: dict) -> str:
    """normalize severity from OSV database_specific or CVSS score"""
    db_sev = vuln_data.get("database_specific", {}).get("severity", "")
    if isinstance(db_sev, str) and db_sev.upper() in ("CRITICAL", "HIGH", "MODERATE", "MEDIUM", "LOW"):
        return "MEDIUM" if db_sev.upper() == "MODERATE" else db_sev.upper()

    for sev in vuln_data.get("severity", []):
        score_str = sev.get("score", "")
        if "CVSS:" in score_str:
            return "HIGH"
    return "MEDIUM"


def scan_dependencies(repo_dir: str) -> list[dict]:
    """query OSV.dev batch API for known CVEs across discovered dependencies"""
    packages = parse_dependencies(repo_dir)
    if not packages:
        return []

    queries = [
        {"package": {"name": p["name"], "ecosystem": p["ecosystem"]}, "version": p["version"]}
        for p in packages
    ]

    findings = []
    try:
        resp = requests.post(OSV_BATCH_URL, json={"queries": queries}, timeout=15)
        resp.raise_for_status()
        results = resp.json().get("results", [])
    except requests.RequestException:
        return findings

    for pkg, res in zip(packages, results):
        vulns = res.get("vulns", [])
        for v in vulns[:5]:  # Cap at 5 advisories per package to keep output focused
            vuln_id = v.get("id", "UNKNOWN")
            summary = "Known vulnerability reported in OSV database"
            severity = "HIGH"
            cve_id = vuln_id

            try:
                detail_resp = requests.get(f"{OSV_VULN_URL}{vuln_id}", timeout=8)
                if detail_resp.ok:
                    v_data = detail_resp.json()
                    aliases = v_data.get("aliases", [])
                    cves = [a for a in aliases if a.startswith("CVE-")]
                    if cves:
                        cve_id = f"{cves[0]} ({vuln_id})"
                    summary = v_data.get("summary") or v_data.get("details", summary)[:140]
                    severity = extract_severity(v_data)
            except requests.RequestException:
                pass

            findings.append({
                "category": "dependency",
                "severity": severity,
                "file_path": pkg["file_path"],
                "locator": f"{pkg['ecosystem']}:{pkg['name']}@{pkg['version']}",
                "title": cve_id,
                "detail": summary[:160],
            })

    return findings


def run_repo_audit(repo_url: str) -> dict:
    """clone target repo into a temp directory, run both checks, and clean up"""
    clean_git_url = validate_github_url(repo_url)
    tmp_dir = tempfile.mkdtemp(prefix="repo_audit_")

    try:
        env = os.environ.copy()
        env["GIT_TERMINAL_PROMPT"] = "0"
        proc = subprocess.run(
            ["git", "clone", "--depth", "1", clean_git_url, tmp_dir],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=45,
        )
        if proc.returncode != 0:
            raise RuntimeError("Repository clone failed. Verify the repository is public and exists.")

        secret_findings = scan_secrets(tmp_dir)
        dep_findings = scan_dependencies(tmp_dir)
        all_findings = secret_findings + dep_findings

        severity_rank = {"CRITICAL": 0, "HIGH": 1, "MEDIUM": 2, "LOW": 3}
        all_findings.sort(key=lambda x: severity_rank.get(x["severity"], 4))

        return {
            "repo_url": clean_git_url.removesuffix(".git"),
            "secrets_count": len(secret_findings),
            "deps_count": len(dep_findings),
            "findings": all_findings,
        }
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)