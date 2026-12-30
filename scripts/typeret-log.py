#!/usr/bin/env python3
import argparse
import json
import sys
import time
from pathlib import Path


DEFAULT_LOG = Path.home() / "Library/Logs/typeret/events.jsonl"
LEVEL_ORDER = {"debug": 0, "info": 1, "error": 2}


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Read typeret structured JSONL logs.")
    parser.add_argument("--file", type=Path, default=DEFAULT_LOG)
    parser.add_argument("--raw", action="store_true", help="Print matching JSONL records without formatting.")
    parser.add_argument("--follow", "-f", action="store_true", help="Follow appended records.")
    parser.add_argument("--event", action="append", default=[], help="Only show this event name. Repeatable.")
    parser.add_argument("--request-id", type=int, help="Only show records for this request id.")
    parser.add_argument("--level", choices=["debug", "info", "error"], help="Minimum level to show.")
    parser.add_argument("--since", help="Only show records with ts >= this ISO-8601 timestamp prefix/value.")
    return parser.parse_args()


def matches(record: dict, args: argparse.Namespace) -> bool:
    if args.event and record.get("event") not in set(args.event):
        return False
    if args.request_id is not None and record.get("request_id") != args.request_id:
        return False
    if args.level:
        level = str(record.get("level", "info"))
        if LEVEL_ORDER.get(level, 1) < LEVEL_ORDER[args.level]:
            return False
    if args.since and str(record.get("ts", "")) < args.since:
        return False
    return True


def preview(value: object) -> str:
    if not isinstance(value, dict):
        return ""
    text = str(value.get("preview", ""))
    suffix = "..." if value.get("truncated") else ""
    return f"{text}{suffix}"


def format_record(record: dict) -> str:
    data = record.get("data") if isinstance(record.get("data"), dict) else {}
    parts = [
        str(record.get("ts", "")),
        str(record.get("level", "")).upper(),
        str(record.get("event", "")),
    ]
    if record.get("composition_id"):
        parts.append(f"comp={record['composition_id']}")
    if record.get("request_id") is not None:
        parts.append(f"req={record['request_id']}")
    client = record.get("client") if isinstance(record.get("client"), dict) else {}
    if client.get("app_name"):
        parts.append(f"app={client['app_name']}")
    elif client.get("bundle_id"):
        parts.append(f"bundle={client['bundle_id']}")

    event = record.get("event")
    if event == "conversion.started":
        parts.append(f"raw={preview(data.get('raw'))!r}")
        context = data.get("context") if isinstance(data.get("context"), dict) else {}
        if context.get("available"):
            before = context.get("before")
            after = context.get("after")
            selected = context.get("selected")
            parts.append(f"before={preview(before)!r}")
            parts.append(f"selected={preview(selected)!r}")
            parts.append(f"after={preview(after)!r}")
        read = data.get("context_read") if isinstance(data.get("context_read"), dict) else {}
        if read:
            parts.append(f"context={read.get('result')}")
    elif event == "conversion.completed":
        parts.append(f"raw={preview(data.get('raw'))!r}")
        parts.append(f"result={preview(data.get('result'))!r}")
    elif event == "conversion.committed":
        parts.append(f"reason={data.get('reason')}")
        parts.append(f"commit={preview(data.get('commit'))!r}")
    elif event == "context.cache_refreshed":
        parts.append(f"reason={data.get('reason')}")
        parts.append(f"result={data.get('result')}")
        parts.append(f"refresh_ms={data.get('refresh_ms')}")
        if data.get("missing_fields"):
            parts.append(f"missing={','.join(data.get('missing_fields'))}")
    elif event == "markdown.direct_committed":
        parts.append(f"raw={preview(data.get('raw'))!r}")
        parts.append(f"commit={preview(data.get('commit'))!r}")
    elif "error" in data:
        parts.append(f"error={data.get('error')!r}")
    return " ".join(part for part in parts if part)


def emit_line(line: str, args: argparse.Namespace) -> None:
    line = line.rstrip("\n")
    if not line:
        return
    try:
        record = json.loads(line)
    except json.JSONDecodeError:
        if args.raw:
            print(line)
        return
    if not isinstance(record, dict) or not matches(record, args):
        return
    if args.raw:
        print(json.dumps(record, ensure_ascii=False, sort_keys=True))
    else:
        print(format_record(record))


def read_existing(path: Path, args: argparse.Namespace) -> int:
    if not path.exists():
        return 0
    with path.open("r", encoding="utf-8") as file:
        for line in file:
            emit_line(line, args)
        return file.tell()


def follow(path: Path, offset: int, args: argparse.Namespace) -> None:
    while True:
        if not path.exists():
            time.sleep(0.5)
            offset = 0
            continue
        with path.open("r", encoding="utf-8") as file:
            file.seek(offset)
            for line in file:
                emit_line(line, args)
            offset = file.tell()
        sys.stdout.flush()
        time.sleep(0.5)


def main() -> None:
    args = parse_args()
    offset = read_existing(args.file, args)
    if args.follow:
        follow(args.file, offset, args)


if __name__ == "__main__":
    main()
