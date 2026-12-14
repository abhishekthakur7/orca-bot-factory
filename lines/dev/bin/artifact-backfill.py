#!/usr/bin/env python3
"""One import of the factory files made before the artifact store existed (bot-artifacts/1).

    python3 factory/bin/artifact-backfill.py [--dry-run]

Imports $STATE/design/<issue>/* (images, md, html; scripts and sources are skipped), arch/<n>.md, summary-<n>.md,
review-<pr>-<sha>.md (not *-pending) and each published evidence folder (evidence-wt/pr-<n>) as a link to the evidence
branch. Every line carries `from` (the source path under $STATE), so a rerun adds nothing. Times come from file mtimes.
"""
import json, os, re, secrets, shutil, subprocess, sys, time
from pathlib import Path

FACTORY = Path(__file__).resolve().parent.parent
MEDIA = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif", ".webp": "image/webp",
         ".svg": "image/svg+xml", ".mp4": "video/mp4", ".mov": "video/quicktime", ".webm": "video/webm"}
DOCS = {".md": "text/markdown", ".txt": "text/plain", ".pdf": "application/pdf"}
PAGES = {".html": "text/html", ".htm": "text/html"}


def setting(name, default):
    """A value from config.sh, overridden by the main checkout's factory/project.env (as lib.sh does)."""
    val = default
    common = Path(subprocess.check_output(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], text=True).strip())
    for f in (FACTORY / "config.sh", common.parent / "factory" / "project.env"):
        if f.is_file():
            for m in re.finditer(rf'^{name}="?([^"\s#]+)"?', f.read_text(), re.M):
                val = m.group(1)
    return val


def state_dir():
    out = subprocess.check_output(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], text=True).strip()
    return Path(out) / "factory"


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def committed(repo_dir, rel):
    """When rel was last committed in repo_dir (a checkout's file mtimes are the checkout's time), or None."""
    try:
        out = subprocess.run(["git", "-C", str(repo_dir), "log", "-1", "--format=%ct", "--", rel], capture_output=True, text=True, timeout=30).stdout.strip()
        return int(out) if out else None
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def candidates(S, repo, branch):
    """(source path relative to S, fields) for everything to import, in a stable order."""
    d = S / "design"
    if d.is_dir():
        for f in sorted(d.rglob("*")):
            if not f.is_file() or f.name.startswith("."):
                continue
            rel = f.relative_to(d)
            if not rel.parts[0].isdigit():
                continue
            ext = f.suffix.lower()
            if ext in MEDIA:
                kind, mime = "media", MEDIA[ext]
            elif ext in DOCS:
                kind, mime = "doc", DOCS[ext]
            elif ext in PAGES:
                kind, mime = "page", PAGES[ext]
            else:
                continue
            if re.search(r"board|options", f.stem, re.I):
                kind = "design"
            title = f.stem if f.stem.lower() != "readme" else f"Design notes #{rel.parts[0]}"
            yield f, dict(kind=kind, title=title, bot="Erlich", station="design", issue=int(rel.parts[0]), mime=mime)
    a = S / "arch"
    if a.is_dir():
        for f in sorted(a.glob("*.md")):
            m = re.fullmatch(r"(\d+)(-critic)?\.md", f.name)
            if m:
                title = f"Architecture {'critique ' if m.group(2) else ''}#{m.group(1)}"
                yield f, dict(kind="doc", title=title, bot="Richard", station="arch", issue=int(m.group(1)), mime="text/markdown")
    for f in sorted(S.glob("summary-*.md")):
        m = re.fullmatch(r"summary-(\d+)\.md", f.name)
        if m:
            yield f, dict(kind="doc", title=f"Summary #{m.group(1)}", bot="Dinesh", station="build", issue=int(m.group(1)), mime="text/markdown")
    for f in sorted(S.glob("review-*.md")):
        m = re.fullmatch(r"review-(\d+)-[0-9a-f]+\.md", f.name)
        if m:
            yield f, dict(kind="doc", title=f"Review PR #{m.group(1)}", bot="Gilfoyle", station="review", pr=int(m.group(1)), mime="text/markdown")
    ev = S / "evidence-wt"
    if ev.is_dir():
        for f in sorted(ev.glob("pr-*")):
            m = re.fullmatch(r"pr-(\d+)", f.name)
            if m and f.is_dir():
                newest = committed(ev, f.name) or max((p.stat().st_mtime for p in f.rglob("*") if p.is_file()), default=f.stat().st_mtime)
                n, roles = int(m.group(1)), {p.name for p in f.iterdir() if p.is_dir()}
                url = f"https://github.com/{repo}/tree/{branch}/{f.name}"
                if roles == {"design"}:  # Gavin's concept boards, filed under the issue number
                    yield f, dict(kind="design", title=f"Design concepts #{n}", bot="Gavin", station="design", issue=n, url=url, mtime=newest)
                    continue
                bot, station = ("Big Head", "qa") if "qa" in roles else ("Gilfoyle", "review") if "review" in roles else ("Dinesh", "build")
                yield f, dict(kind="link", title=f"Evidence PR #{n}", bot=bot, station=station, pr=n, url=url, mtime=newest)


def main():
    dry = "--dry-run" in sys.argv
    S = state_dir()
    A = S / "artifacts"
    idx = A / "index.jsonl"
    seen = set()
    if idx.is_file():
        for line in idx.read_text().splitlines():
            try:
                seen.add(json.loads(line).get("from"))
            except ValueError:
                pass
    repo, branch = setting("FACTORY_REPO", ""), setting("FACTORY_EVIDENCE_BRANCH", "factory-evidence")
    count = 0
    if not dry:
        A.mkdir(parents=True, exist_ok=True)
    for src, fields in candidates(S, repo, branch):
        rel = str(src.relative_to(S))
        if rel in seen:
            continue
        mt = fields.pop("mtime", None) or src.stat().st_mtime
        aid = time.strftime("%Y%m%dT%H%M%S", time.gmtime(mt)) + "-" + secrets.token_hex(4)
        line = {"schema": "bot-artifacts/1", "op": "add", "id": aid, "time": iso(mt), "kind": fields["kind"], "title": fields["title"],
                "bot": fields["bot"], "station": fields["station"]}
        for k in ("issue", "pr"):
            if k in fields:
                line[k] = fields[k]
        if "url" in fields:
            line["url"] = fields["url"]
        else:
            day = time.strftime("%Y-%m-%d", time.localtime(mt))
            path = f"files/{day}/{aid}-{src.name}"
            line.update(path=path, size=src.stat().st_size, mime=fields["mime"])
            if not dry:
                (A / "files" / day).mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, A / path)
        line["note"] = "imported"
        line["from"] = rel
        if not dry:  # each line right after its copy, so a stop midway leaves no copied file without a line
            with open(idx, "a") as fh:
                fh.write(json.dumps(line, ensure_ascii=False) + "\n")
        count += 1
        print(f"{line['kind']:6} {line['title']}")
    print(f"{count} {'would be ' if dry else ''}imported")


if __name__ == "__main__":
    main()
