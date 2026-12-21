#!/usr/bin/env python3
"""Remove leading and trailing markdown code fences from a shell script."""

import argparse
import re
from pathlib import Path
from typing import cast

OPENING_FENCE_RE = re.compile(r"^\s*(`{3,}|~{3,})[^`~\n]*$")
CLOSING_FENCE_RE = re.compile(r"^\s*(`{3,}|~{3,})\s*$")


def strip_markdown_fences(content: str) -> str:
    """Return content with surrounding markdown code fences removed if present."""
    if not content:
        return content

    had_trailing_newline = content.endswith("\n")
    lines = content.splitlines()

    first_non_empty = next(
        (idx for idx, line in enumerate(lines) if line.strip()), None
    )
    if first_non_empty is None:
        return content

    last_non_empty = next(
        idx for idx in range(len(lines) - 1, -1, -1) if lines[idx].strip()
    )

    opening_match = OPENING_FENCE_RE.match(lines[first_non_empty])
    closing_match = CLOSING_FENCE_RE.match(lines[last_non_empty])

    changed = False
    start = 0
    end = len(lines)

    if opening_match is not None:
        fence_char = opening_match.group(1)[0]
        fence_len = len(opening_match.group(1))
        start = first_non_empty + 1
        changed = True
        if (
            closing_match is not None
            and last_non_empty > first_non_empty
            and closing_match.group(1)[0] == fence_char
            and len(closing_match.group(1)) >= fence_len
        ):
            end = last_non_empty
    elif closing_match is not None and not lines[first_non_empty].lstrip().startswith(
        "#!"
    ):
        end = last_non_empty
        changed = True

    if not changed:
        return content

    stripped_lines = lines[start:end]
    result = "\n".join(stripped_lines)
    if had_trailing_newline and result:
        result += "\n"
    elif had_trailing_newline and not result:
        result = ""
    return result


def sanitize_patch(patch_path: Path) -> bool:
    """Remove markdown fences from patch_path in-place; return True if modified."""
    original = patch_path.read_text(encoding="utf-8")
    sanitized = strip_markdown_fences(original)
    if sanitized == original:
        return False
    _ = patch_path.write_text(sanitized, encoding="utf-8")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument(
        "patch",
        type=Path,
        help="Path to the .sh patch file to sanitize",
    )
    args = parser.parse_args()
    patch_path = cast(Path, args.patch).resolve()

    if not patch_path.is_file():
        parser.error(f"Patch file does not exist: {patch_path}")

    _ = sanitize_patch(patch_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
