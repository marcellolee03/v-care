"""Print selected vulnerability records as JSONL."""

from __future__ import annotations

import argparse
import json
from pathlib import Path

from v_care.reader.reader import load_vulnerabilities


class _ReaderArguments(argparse.Namespace):
    def __init__(self) -> None:
        super().__init__()
        self.names: list[str] = []
        self.stdout: bool = False
        self.has_oid: bool | None = None
        self.has_cve: bool | None = None
        self.has_env: bool | None = None
        self.exclude_new_batch: bool = False


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Print V-Care vulnerability records as JSONL."
    )
    _ = parser.add_argument(
        "names",
        nargs="*",
        help="Optional folder names or source/name paths. Without them, returns all records.",
    )
    _ = parser.add_argument(
        "--stdout",
        action="store_true",
        help="Print JSONL to the terminal instead of writing a file.",
    )

    # Filtros de subconjunto de dados
    oid_group = parser.add_mutually_exclusive_group()
    _ = oid_group.add_argument(
        "--with-oid",
        dest="has_oid",
        action="store_true",
        default=None,
        help="Filter only vulnerabilities with standard OpenVAS NVT OID (1.3.6.1...).",
    )
    _ = oid_group.add_argument(
        "--without-oid",
        dest="has_oid",
        action="store_false",
        default=None,
        help="Filter only vulnerabilities without standard NVT OID (e.g. CVE-based).",
    )

    cve_group = parser.add_mutually_exclusive_group()
    _ = cve_group.add_argument(
        "--with-cve",
        dest="has_cve",
        action="store_true",
        default=None,
        help="Filter only vulnerabilities with an associated CVE.",
    )
    _ = cve_group.add_argument(
        "--without-cve",
        dest="has_cve",
        action="store_false",
        default=None,
        help="Filter only vulnerabilities without an associated CVE.",
    )

    env_group = parser.add_mutually_exclusive_group()
    _ = env_group.add_argument(
        "--with-env",
        dest="has_env",
        action="store_true",
        default=None,
        help="Filter only vulnerabilities with environment info.",
    )
    _ = env_group.add_argument(
        "--without-env",
        dest="has_env",
        action="store_false",
        default=None,
        help="Filter only vulnerabilities without environment info.",
    )

    _ = parser.add_argument(
        "--exclude-new-batch",
        action="store_true",
        help="Exclude web vulnerabilities.",
    )
    args = parser.parse_args(namespace=_ReaderArguments())

    try:
        records = load_vulnerabilities(
            names=args.names,
            include_new_batch=not args.exclude_new_batch,
            has_oid=args.has_oid,
            has_cve=args.has_cve,
            has_env=args.has_env,
        )
    except (FileNotFoundError, ValueError) as error:
        parser.error(str(error))

    lines = [json.dumps(record, ensure_ascii=False) for record in records]
    if args.stdout:
        print("\n".join(lines))
        return

    default_name = "vulnerabilities.jsonl" if not args.names else "selected-vulnerabilities.jsonl"
    output = Path("output") / default_name
    output.parent.mkdir(parents=True, exist_ok=True)
    _ = output.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Saved {len(records)} vulnerability record(s) to {output}")


if __name__ == "__main__":
    main()
