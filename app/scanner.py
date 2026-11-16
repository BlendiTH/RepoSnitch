import json
import math
import os
import re
import shutil
import signal
import stat
import subprocess
import tempfile
import time
from urllib.parse import urlparse
import requests

# centralized scan and resource limits
MAX_FILE_BYTES = 1_000_000
MAX_MANIFEST_BYTES = 512_000
MAX_TOTAL_BYTES = 25_000_000
MAX_FILES_SCANNED = 5000
MAX_LINE_LEN = 10_000
LINE_CHUNK_OVERLAP = 500
MAX_SECRET_FINDINGS = 500
MAX_DEP_FINDINGS = 500
MAX_PACKAGES = 2000
MAX_ADVISORIES_PER_PACKAGE = 5
MAX_OSV_PAGES = 3
CLONE_TIMEOUT_SECONDS = 45

OSV_BATCH_URL = "https://api.osv.dev/v1/querybatch"
OSV_QUERY_URL = "https://api.osv.dev/v1/query"
OSV_VULN_URL = "https://api.osv.dev/v1/vulns/"
OSV_BATCH_LIMIT = 1000
OSV_REQUEST_TIMEOUT_SECONDS = 15
OSV_DETAIL_TIMEOUT_SECONDS = 8
OSV_DETAIL_BUDGET_SECONDS = 40

# conservative anchored patterns for exact obvious placeholders and explicit template syntax
PLACEHOLDER_RE = re.compile(
    r"(?i)^(?:"
    r"changeme|change[_-]?me|change[_-]?this|replaceme|replace[_-]?me|replace[_-]?this|"
    r"placeholder|placeholder[_-]?value|todo|fixme|tbd|xxx|"
    r"(?:dummy|example|sample|default)(?:[_-](?:password|passwd|secret|key|token|value|api[_-]?key))?|"
    r"(?:your|insert)[_-](?:password|passwd|secret|secret[_-]?key|key|token|value|api[_-]?key|"
    r"client[_-]?secret|access[_-]?token|refresh[_-]?token|auth[_-]?token)(?:[_-]here)?|"
    r"password|passwd|pwd|secret|secret[_-]?key|api[_-]?key|client[_-]?secret|"
    r"auth[_-]?token|access[_-]?token|refresh[_-]?token|bearer[_-]?token|private[_-]?key|"
    r"none|null|nil|undefined|true|false|empty|na|n/a|"
    r"<[^>\r\n]+>|\$\{[^}\r\n]+\}|\{\{[^}\r\n]+\}\}|%\([^)\r\n]+\)s|"
    r"process\.env\.[a-z_][a-z0-9_]*|os\.environ(?:\.get)?\b.*|os\.getenv\b.*"
    r")$"
)

# high-signal secret detection rules with bounded quantifiers to prevent redos
SECRET_PATTERNS = [
    {
        "name": "AWS Access Key ID",
        "severity": "HIGH",
        "regex": re.compile(r"(?<![A-Z0-9])((?:AKIA|ASIA)[0-9A-Z]{16})(?![A-Z0-9])"),
    },
    {
        "name": "AWS Secret Access Key",
        "severity": "CRITICAL",
        "regex": re.compile(
            r"(?i)(?<![A-Za-z0-9])aws[_\-\s]{0,3}secret[_\-\s]{0,3}(?:access[_\-\s]{0,3})?(?:key)?['\"]?\s*[:=]\s*['\"]?([A-Za-z0-9/+=]{40})(?![A-Za-z0-9/+=])"
        ),
    },
    {
        "name": "GitHub Personal or App Token",
        "severity": "CRITICAL",
        "regex": re.compile(r"(?<![A-Za-z0-9_])(gh[pousr]_[A-Za-z0-9]{36,251})(?![A-Za-z0-9_])"),
    },
    {
        "name": "GitHub Fine-grained Token",
        "severity": "CRITICAL",
        "regex": re.compile(
            r"(?<![A-Za-z0-9_])(github_pat_[A-Za-z0-9]{22}_[A-Za-z0-9]{59,221})(?![A-Za-z0-9_])"
        ),
    },
    {
        "name": "Private Key Block",
        "severity": "CRITICAL",
        "regex": re.compile(
            r"(-----BEGIN (?:(?:RSA|EC|OPENSSH|DSA|ENCRYPTED|PGP) )?PRIVATE KEY(?: BLOCK)?-----)"
        ),
    },
    {
        "name": "Hardcoded API Key or Password",
        "severity": "HIGH",
        "regex": re.compile(
            r"(?i)(?<![A-Za-z0-9_])"
            r"(?:[a-z0-9_]{1,32}[_-])?"
            r"(?:api[_-]?key|secret[_-]?key|client[_-]?secret|app[_-]?secret|api[_-]?secret|"
            r"access[_-]?token|refresh[_-]?token|auth[_-]?token|bearer[_-]?token|id[_-]?token|"
            r"private[_-]?key|password|passwd|pwd|secret)"
            r"(?:[_-][a-z0-9_]{1,32})?"
            r"['\"]?[ \t]*[:=][ \t]*"
            r"(?:"
            r"\"([^\s\"][^\"\r\n]{6,126}[^\s\"])\"|"
            r"'([^\s'][^'\r\n]{6,126}[^\s'])'|"
            r"(?![\"'\s])([^\s\"'#,;}{]{8,128})(?![^\s\"'#,;}{])"
            r")"
        ),
    },
]

PYPI_EXACT_REQ_RE = re.compile(
    r"^([A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?)"
    r"(?:\[[A-Za-z0-9_,\s.-]+\])?\s*(===|==)\s*([^\s,;#]+)$"
)
PEP440_EXACT_VER_RE = re.compile(
    r"(?i)^(?:[0-9]+!)?[0-9]+(?:\.[0-9]+)*"
    r"(?:[-_.]?(?:a|b|c|rc|alpha|beta|pre|preview)[-_.]?[0-9]+)?"
    r"(?:[-_.]?(?:post|rev|r)[-_.]?[0-9]+)?"
    r"(?:[-_.]?dev[-_.]?[0-9]+)?"
    r"(?:\+[0-9a-z]+(?:[-_.][0-9a-z]+)*)?$"
)
NPM_EXACT_SEMVER_RE = re.compile(
    r"^(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)"
    r"(?:-(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*)(?:\.(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*))*)?"
    r"(?:\+[0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*)?$"
)

SKIP_DIRS = {".git", "node_modules", "vendor", "dist", "build", "__pycache__", ".venv", "venv"}
SKIP_EXTENSIONS = {
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".pdf",
    ".zip", ".tar", ".gz", ".jar", ".exe", ".bin", ".pyc", ".woff", ".woff2",
    ".mp3", ".mp4", ".mov", ".so", ".dll", ".dylib", ".class",
    ".ttf", ".otf", ".eot", ".lock",
}
SKIP_SUFFIXES = (".min.js", ".min.css", ".map")


def _note(category: str, severity: str, title: str, detail: str) -> dict:
    """create a visible scan limitation note instead of failing silently."""
    return {
        "category": category,
        "severity": severity,
        "file_path": "-",
        "locator": "-",
        "title": title,
        "detail": detail,
    }


def validate_github_url(url: str) -> str:
    """ensure url points to a valid public github repository."""
    if not isinstance(url, str):
        raise ValueError("Enter a valid https://github.com/<owner>/<repo> URL")
    parsed = urlparse(url.strip())
    if parsed.scheme not in ("http", "https") or parsed.netloc.lower() != "github.com":
        raise ValueError("Enter a valid https://github.com/<owner>/<repo> URL")
    parts = [p for p in parsed.path.strip("/").split("/") if p]
    if len(parts) < 2:
        raise ValueError("URL must include both repository owner and name")
    owner, repo = parts[0], parts[1].removesuffix(".git")
    if owner in (".", "..") or repo in (".", ".."):
        raise ValueError("Invalid repository owner or name")
    if not re.match(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$", owner) or not re.match(r"^[A-Za-z0-9_.-]{1,100}$", repo):
        raise ValueError("Invalid characters in repository owner or name")
    return f"https://github.com/{owner}/{repo}.git"


def redact_secret(raw: str) -> str:
    """completely mask matched secrets so no credential fragments appear on public pages."""
    return "[REDACTED]"


def is_placeholder_secret(value: str) -> bool:
    """check if a matched value is an obvious placeholder or repeated-character dummy."""
    stripped = value.strip()
    return not stripped or len(set(stripped.lower())) == 1 or bool(PLACEHOLDER_RE.fullmatch(stripped))


def normalize_pypi_name(name: str) -> str:
    """normalize python package name per pep 503."""
    return re.sub(r"[-_.]+", "-", name.strip()).lower()


def _safe_open_regular_file(path: str, max_bytes: int):
    """open a file without following symlinks and verify it is a regular file within size limits."""
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    fd = os.open(path, flags)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > max_bytes:
            os.close(fd)
            return None, st.st_size
        return os.fdopen(fd, "r", encoding="utf-8", errors="ignore"), st.st_size
    except BaseException:
        os.close(fd)
        raise


def _iter_line_chunks(line: str):
    """split a physical line into bounded overlapping chunks so long lines are scanned completely."""
    cleaned = line.rstrip("\r\n")
    length = len(cleaned)
    if length <= MAX_LINE_LEN:
        yield 0, cleaned, True
        return
    step = max(1, MAX_LINE_LEN - LINE_CHUNK_OVERLAP)
    for start in range(0, length, step):
        end = start + MAX_LINE_LEN
        is_last = end >= length
        yield start, cleaned[start:end], is_last
        if is_last:
            break


def scan_secrets(repo_dir: str) -> list[dict]:
    """walk repository files safely and flag regex matches for committed secrets."""
    findings = []
    files_scanned = 0
    total_bytes = 0

    for root, dirs, files in os.walk(repo_dir, topdown=True, followlinks=False):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not os.path.islink(os.path.join(root, d))]
        for filename in files:
            lower = filename.lower()
            if os.path.splitext(lower)[1] in SKIP_EXTENSIONS or lower.endswith(SKIP_SUFFIXES):
                continue

            full_path = os.path.join(root, filename)
            if os.path.islink(full_path):
                continue

            if files_scanned >= MAX_FILES_SCANNED:
                findings.append(_note(
                    "secret", "LOW", "File scan limit reached",
                    f"Stopped after scanning {MAX_FILES_SCANNED} files.",
                ))
                return findings

            try:
                f_obj, file_size = _safe_open_regular_file(full_path, MAX_FILE_BYTES)
            except OSError:
                continue
            if f_obj is None:
                continue

            files_scanned += 1
            total_bytes += file_size
            if total_bytes > MAX_TOTAL_BYTES:
                f_obj.close()
                findings.append(_note(
                    "secret", "LOW", "Scan byte limit reached",
                    f"Stopped after scanning {MAX_TOTAL_BYTES // 1_000_000} MB of repository content.",
                ))
                return findings

            rel_path = os.path.relpath(full_path, repo_dir)
            try:
                with f_obj as f:
                    for line_num, line in enumerate(f, start=1):
                        chunks = list(_iter_line_chunks(line))
                        matched_spans = []
                        for rule in SECRET_PATTERNS:
                            for chunk_offset, chunk, is_last in chunks:
                                for match in rule["regex"].finditer(chunk):
                                    if (chunk_offset > 0 and match.start() == 0) or (not is_last and match.end() >= len(chunk)):
                                        continue

                                    g_idx = next(
                                        (i for i in range(1, len(match.groups()) + 1) if match.group(i) is not None),
                                        0,
                                    )
                                    captured = match.group(g_idx)
                                    rel_span = match.span(g_idx)
                                    abs_span = (chunk_offset + rel_span[0], chunk_offset + rel_span[1])

                                    if rule["name"] == "Hardcoded API Key or Password" and is_placeholder_secret(captured):
                                        continue
                                    if any(not (abs_span[1] <= s[0] or abs_span[0] >= s[1]) for s in matched_spans):
                                        continue
                                    matched_spans.append(abs_span)

                                    findings.append({
                                        "category": "secret",
                                        "severity": rule["severity"],
                                        "file_path": rel_path,
                                        "locator": f"{rel_path}:{line_num}",
                                        "title": rule["name"],
                                        "detail": f"Matched pattern ({redact_secret(captured)})",
                                    })
                                    if len(findings) >= MAX_SECRET_FINDINGS:
                                        findings.append(_note(
                                            "secret", "LOW", "Result limit reached",
                                            f"Stopped after {MAX_SECRET_FINDINGS} findings; the "
                                            "repository likely contains many more.",
                                        ))
                                        return findings
            except OSError:
                continue

    return findings


def parse_dependencies(repo_dir: str) -> list[dict]:
    """discover and parse exact pinned versions from requirements.txt and package.json."""
    packages = []
    seen = set()
    files_scanned = 0
    total_bytes = 0

    for root, dirs, files in os.walk(repo_dir, topdown=True, followlinks=False):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not os.path.islink(os.path.join(root, d))]
        for filename in files:
            if filename not in ("requirements.txt", "package.json"):
                continue

            full_path = os.path.join(root, filename)
            if os.path.islink(full_path):
                continue
            if files_scanned >= MAX_FILES_SCANNED or total_bytes >= MAX_TOTAL_BYTES:
                return packages

            try:
                f_obj, file_size = _safe_open_regular_file(full_path, MAX_MANIFEST_BYTES)
            except OSError:
                continue
            if f_obj is None:
                continue

            files_scanned += 1
            total_bytes += file_size
            rel_path = os.path.relpath(full_path, repo_dir)

            if filename == "requirements.txt":
                try:
                    with f_obj as f:
                        for line in f:
                            stripped = line[:MAX_LINE_LEN].split("#", 1)[0].split(";", 1)[0].strip()
                            if not stripped or stripped.startswith("-"):
                                continue
                            m = PYPI_EXACT_REQ_RE.match(stripped)
                            if not m:
                                continue
                            raw_name, op, version = m.group(1), m.group(2), m.group(3)
                            if "*" in version or (op == "==" and not PEP440_EXACT_VER_RE.match(version)):
                                continue
                            norm_name = normalize_pypi_name(raw_name)
                            key = ("PyPI", norm_name, version, rel_path)
                            if key not in seen:
                                seen.add(key)
                                packages.append({
                                    "ecosystem": "PyPI",
                                    "name": norm_name,
                                    "version": version,
                                    "exact": True,
                                    "file_path": rel_path,
                                })
                                if len(packages) > MAX_PACKAGES:
                                    return packages
                except OSError:
                    continue

            else:  # package.json
                try:
                    with f_obj as f:
                        data = json.load(f)
                    if not isinstance(data, dict):
                        continue
                    for section in ("dependencies", "devDependencies"):
                        deps = data.get(section)
                        if not isinstance(deps, dict):
                            continue
                        for pkg_name, raw_ver in deps.items():
                            if not isinstance(pkg_name, str) or not isinstance(raw_ver, str):
                                continue
                            ver_str = raw_ver.strip()
                            norm_name = pkg_name.strip()
                            if not norm_name or not NPM_EXACT_SEMVER_RE.fullmatch(ver_str):
                                continue
                            key = ("npm", norm_name, ver_str, rel_path)
                            if key not in seen:
                                seen.add(key)
                                packages.append({
                                    "ecosystem": "npm",
                                    "name": norm_name,
                                    "version": ver_str,
                                    "exact": True,
                                    "file_path": rel_path,
                                })
                                if len(packages) > MAX_PACKAGES:
                                    return packages
                except (OSError, json.JSONDecodeError, RecursionError, ValueError):
                    continue

    return packages


def _parse_cvss3_base_score(vector: str):
    """calculate exact cvss v3.0/v3.1 base score from vector string when all base metrics exist."""
    if not isinstance(vector, str) or not vector.startswith(("CVSS:3.0/", "CVSS:3.1/")):
        return None
    metrics = {}
    for part in vector.split("/")[1:]:
        if ":" not in part:
            return None
        k, v = part.split(":", 1)
        if not k or not v:
            return None
        metrics[k] = v
    av_map = {"N": 0.85, "A": 0.62, "L": 0.55, "P": 0.20}
    ac_map = {"L": 0.77, "H": 0.44}
    ui_map = {"N": 0.85, "R": 0.62}
    cia_map = {"H": 0.56, "L": 0.22, "N": 0.0}
    pr_map = {"U": {"N": 0.85, "L": 0.62, "H": 0.27}, "C": {"N": 0.85, "L": 0.68, "H": 0.50}}

    scope = metrics.get("S")
    if scope not in pr_map:
        return None
    try:
        av, ac, ui = av_map[metrics["AV"]], ac_map[metrics["AC"]], ui_map[metrics["UI"]]
        pr = pr_map[scope][metrics["PR"]]
        c_val, i_val, a_val = cia_map[metrics["C"]], cia_map[metrics["I"]], cia_map[metrics["A"]]
    except KeyError:
        return None

    iss = 1.0 - ((1.0 - c_val) * (1.0 - i_val) * (1.0 - a_val))
    impact = 6.42 * iss if scope == "U" else 7.52 * (iss - 0.029) - 3.25 * ((iss - 0.02) ** 15)
    if impact <= 0:
        return 0.0

    exploitability = 8.22 * av * ac * pr * ui
    raw = min(impact + exploitability, 10.0) if scope == "U" else min(1.08 * (impact + exploitability), 10.0)
    return math.ceil(round(raw * 100000) / 100000 * 10.0) / 10.0


def extract_severity(vuln_data: dict) -> str:
    """determine severity from database_specific fields or verified cvss v3 base scores."""
    if not isinstance(vuln_data, dict):
        return "MEDIUM"

    valid = {"CRITICAL": "CRITICAL", "HIGH": "HIGH", "MODERATE": "MEDIUM", "MEDIUM": "MEDIUM", "LOW": "LOW"}
    affected = [a for a in (vuln_data.get("affected") or []) if isinstance(a, dict)] if isinstance(vuln_data.get("affected"), list) else []

    candidates = [vuln_data.get("database_specific")]
    for aff in affected:
        candidates.extend((aff.get("ecosystem_specific"), aff.get("database_specific")))
    for obj in candidates:
        if isinstance(obj, dict) and isinstance(obj.get("severity"), str):
            mapped = valid.get(obj["severity"].upper())
            if mapped:
                return mapped

    for sev_list in [vuln_data.get("severity")] + [aff.get("severity") for aff in affected]:
        if not isinstance(sev_list, list):
            continue
        for entry in sev_list:
            if not isinstance(entry, dict) or not isinstance(entry.get("score"), str):
                continue
            score_str = entry["score"].strip()
            score = _parse_cvss3_base_score(score_str)
            if score is None:
                try:
                    val = float(score_str)
                    score = val if 0.0 <= val <= 10.0 else None
                except ValueError:
                    score = None
            if score is not None:
                if score >= 9.0:
                    return "CRITICAL"
                if score >= 7.0:
                    return "HIGH"
                if score >= 4.0:
                    return "MEDIUM"
                return "LOW" if score > 0.0 else "MEDIUM"

    return "MEDIUM"


def scan_dependencies(repo_dir: str) -> list[dict]:
    """query osv.dev batch api for known vulnerabilities across exact pinned dependencies."""
    packages = parse_dependencies(repo_dir)
    if not packages:
        return []

    findings = []
    if len(packages) > MAX_PACKAGES:
        findings.append(_note(
            "dependency", "LOW", "Dependency list truncated",
            f"Only the first {MAX_PACKAGES} packages were checked.",
        ))
        packages = packages[:MAX_PACKAGES]

    unique_keys = list(dict.fromkeys((p["ecosystem"], p["name"], p["version"]) for p in packages))
    key_to_index = {k: i for i, k in enumerate(unique_keys)}
    unique_queries = [{"package": {"name": k[1], "ecosystem": k[0]}, "version": k[2]} for k in unique_keys]

    batch_results = []
    deadline = time.monotonic() + OSV_DETAIL_BUDGET_SECONDS

    with requests.Session() as session:
        try:
            for i in range(0, len(unique_queries), OSV_BATCH_LIMIT):
                chunk = unique_queries[i:i + OSV_BATCH_LIMIT]
                resp = session.post(OSV_BATCH_URL, json={"queries": chunk}, timeout=OSV_REQUEST_TIMEOUT_SECONDS)
                resp.raise_for_status()
                body = resp.json()
                chunk_results = body.get("results") if isinstance(body, dict) else None
                if (
                    not isinstance(chunk_results, list)
                    or len(chunk_results) != len(chunk)
                    or any(not isinstance(item, dict) for item in chunk_results)
                ):
                    raise ValueError("OSV returned an unexpected batch response structure")
                batch_results.extend(chunk_results)
        except (requests.RequestException, ValueError, TypeError):
            findings.append(_note(
                "dependency", "MEDIUM", "Dependency check incomplete",
                "Could not get a valid response from OSV.dev, so vulnerable dependencies may be "
                "missing from this report.",
            ))
            return findings

        detail_cache = {}

        def fetch_detail(vuln_id: str):
            if vuln_id not in detail_cache:
                data = None
                if time.monotonic() < deadline:
                    try:
                        r = session.get(f"{OSV_VULN_URL}{vuln_id}", timeout=OSV_DETAIL_TIMEOUT_SECONDS)
                        if r.ok:
                            parsed = r.json()
                            data = parsed if isinstance(parsed, dict) else None
                    except (requests.RequestException, ValueError, TypeError):
                        data = None
                detail_cache[vuln_id] = data
            return detail_cache[vuln_id]

        resolved_per_key = {}
        for q_key, idx in key_to_index.items():
            res = batch_results[idx]
            raw_vulns = list(res.get("vulns") or []) if isinstance(res.get("vulns"), list) else []
            next_token = res.get("next_page_token") if isinstance(res.get("next_page_token"), str) else None
            pages_fetched = 1
            valid_items = []
            inspected = 0

            while True:
                while raw_vulns and len(valid_items) < MAX_ADVISORIES_PER_PACKAGE and inspected < MAX_ADVISORIES_PER_PACKAGE * 2:
                    v = raw_vulns.pop(0)
                    if not isinstance(v, dict) or v.get("withdrawn"):
                        continue
                    vuln_id = v.get("id").strip() if isinstance(v.get("id"), str) else ""
                    if not vuln_id:
                        continue
                    inspected += 1

                    v_data = fetch_detail(vuln_id)
                    if isinstance(v_data, dict) and v_data.get("withdrawn"):
                        continue

                    cve_id = vuln_id
                    summary = f"Details unavailable, see https://osv.dev/vulnerability/{vuln_id}"
                    severity = "MEDIUM"
                    if isinstance(v_data, dict):
                        aliases = v_data.get("aliases")
                        if isinstance(aliases, list):
                            cves = [a for a in aliases if isinstance(a, str) and a.startswith("CVE-")]
                            if cves:
                                cve_id = f"{cves[0]} ({vuln_id})"
                        raw_sum = v_data.get("summary")
                        raw_det = v_data.get("details")
                        if isinstance(raw_sum, str) and raw_sum.strip():
                            summary = raw_sum.strip()
                        elif isinstance(raw_det, str) and raw_det.strip():
                            summary = raw_det.strip()[:140]
                        severity = extract_severity(v_data)

                    valid_items.append((cve_id, severity, summary[:200]))

                if (
                    len(valid_items) < MAX_ADVISORIES_PER_PACKAGE
                    and next_token
                    and pages_fetched < MAX_OSV_PAGES
                    and inspected < MAX_ADVISORIES_PER_PACKAGE * 2
                    and time.monotonic() < deadline
                ):
                    pages_fetched += 1
                    try:
                        r = session.post(
                            OSV_QUERY_URL,
                            json={"package": {"ecosystem": q_key[0], "name": q_key[1]}, "version": q_key[2], "page_token": next_token},
                            timeout=OSV_DETAIL_TIMEOUT_SECONDS,
                        )
                        page_data = r.json() if r.ok else None
                    except (requests.RequestException, ValueError, TypeError):
                        page_data = None
                    if isinstance(page_data, dict):
                        if isinstance(page_data.get("vulns"), list):
                            raw_vulns.extend(page_data["vulns"])
                        next_token = page_data.get("next_page_token") if isinstance(page_data.get("next_page_token"), str) else None
                        continue
                break

            resolved_per_key[q_key] = valid_items

        dep_findings_count = 0
        for pkg in packages:
            q_key = (pkg["ecosystem"], pkg["name"], pkg["version"])
            for cve_id, severity, summary in resolved_per_key.get(q_key, []):
                findings.append({
                    "category": "dependency",
                    "severity": severity,
                    "file_path": pkg["file_path"],
                    "locator": f"{pkg['ecosystem']}:{pkg['name']}@{pkg['version']}",
                    "title": cve_id,
                    "detail": summary,
                })
                dep_findings_count += 1
                if dep_findings_count >= MAX_DEP_FINDINGS:
                    findings.append(_note(
                        "dependency", "LOW", "Result limit reached",
                        f"Stopped after {MAX_DEP_FINDINGS} findings; the "
                        "repository likely contains many more.",
                    ))
                    return findings

    return findings


def _kill_proc_tree(proc: subprocess.Popen) -> None:
    """terminate subprocess and its process group safely across linux and windows."""
    try:
        if hasattr(os, "killpg"):
            os.killpg(proc.pid, signal.SIGKILL)
        else:
            proc.kill()
    except (ProcessLookupError, OSError):
        pass
    try:
        proc.wait(timeout=5)
    except Exception:
        pass


def run_repo_audit(repo_url: str) -> dict:
    """clone target repository in an isolated environment, run checks, and clean up."""
    clean_git_url = validate_github_url(repo_url)
    tmp_root = tempfile.mkdtemp(prefix="repo_audit_")
    home_dir = os.path.join(tmp_root, "home")
    hooks_dir = os.path.join(tmp_root, "hooks")
    empty_gitconfig = os.path.join(tmp_root, "gitconfig")
    repo_dir = os.path.join(tmp_root, "repo")
    os.makedirs(home_dir, exist_ok=True)
    os.makedirs(hooks_dir, exist_ok=True)
    with open(empty_gitconfig, "w", encoding="utf-8"):
        pass

    proc = None
    try:
        # keep essential os/tls vars while isolating user git config and disabling prompts/lfs
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": home_dir,
            "XDG_CONFIG_HOME": home_dir,
            "GIT_CONFIG_GLOBAL": empty_gitconfig,
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ASKPASS": "echo",
            "GIT_LFS_SKIP_SMUDGE": "1",
        }
        for key in ("SYSTEMROOT", "SystemRoot", "WINDIR", "COMSPEC", "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE"):
            if key in os.environ:
                env[key] = os.environ[key]

        cmd = [
            "git",
            "-c", "protocol.allow=never",
            "-c", "protocol.https.allow=always",
            "-c", "core.symlinks=false",
            "-c", f"core.hooksPath={hooks_dir}",
            "-c", "filter.lfs.smudge=",
            "-c", "filter.lfs.process=",
            "-c", "filter.lfs.clean=",
            "-c", "filter.lfs.required=false",
            "clone",
            "--depth", "1",
            "--single-branch",
            "--no-tags",
            "--template=",
            "--", clean_git_url, repo_dir,
        ]
        proc = subprocess.Popen(
            cmd,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        try:
            proc.wait(timeout=CLONE_TIMEOUT_SECONDS)
        except subprocess.TimeoutExpired:
            _kill_proc_tree(proc)
            raise RuntimeError(
                f"Repository clone timed out after {CLONE_TIMEOUT_SECONDS} seconds. "
                "The repository may be too large."
            )

        if proc.returncode != 0:
            raise RuntimeError("Repository clone failed. Verify the repository is public and exists.")

        secret_findings = scan_secrets(repo_dir)
        dep_findings = scan_dependencies(repo_dir)
        all_findings = secret_findings + dep_findings

        severity_rank = {"CRITICAL": 0, "HIGH": 1, "MEDIUM": 2, "LOW": 3}
        all_findings.sort(key=lambda x: severity_rank.get(x["severity"], 4))

        return {
            "repo_url": clean_git_url.removesuffix(".git"),
            "secrets_count": sum(1 for f in secret_findings if f["file_path"] != "-"),
            "deps_count": sum(1 for f in dep_findings if f["file_path"] != "-"),
            "findings": all_findings,
        }
    finally:
        if proc is not None and proc.poll() is None:
            _kill_proc_tree(proc)
        shutil.rmtree(tmp_root, ignore_errors=True)