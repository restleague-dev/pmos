#!/usr/bin/env python3
"""Audit the checked-out pmbootstrap init prompts against the CI answer map."""

from __future__ import annotations

import ast
import hashlib
import sys
from pathlib import Path
from typing import Mapping

from pmbootstrap_init import configured_answers


class InitAuditError(Exception):
    """Raised when the checked-out pmbootstrap prompt API has changed."""


def _prompt_label(call: ast.Call) -> str:
    if call.args:
        value = call.args[0]
    else:
        question = next(
            (keyword.value for keyword in call.keywords if keyword.arg == "question"),
            None,
        )
        value = question
    if value is None:
        return "Continue?"
    if isinstance(value, ast.Constant) and isinstance(value.value, str):
        return value.value
    raise InitAuditError(
        f"non-literal prompt at pmbootstrap init.py:{call.lineno}; "
        "update the explicit CI prompt map before building"
    )


def audit_sources(
    init_source: Path,
    cli_source: Path,
    *,
    answers: Mapping[str, str | None] | None = None,
) -> str:
    init_text = init_source.read_text()
    cli_text = cli_source.read_text()
    if 'input(f"{line_color}: ")' not in cli_text:
        raise InitAuditError(
            "pmbootstrap CLI prompt formatting changed; refusing to run the PTY handler"
        )
    if "if get_context().assume_yes and not no_assumptions:" not in cli_text:
        raise InitAuditError(
            "pmbootstrap --assume-yes confirmation semantics changed; review init answers"
        )

    tree = ast.parse(init_text, filename=str(init_source))
    prompts = []
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        function = node.func
        if isinstance(function, ast.Attribute):
            name = function.attr
        elif isinstance(function, ast.Name):
            name = function.id
        else:
            name = ""
        if name not in {"ask", "confirm"}:
            continue
        prompts.append((node.lineno, name, _prompt_label(node)))
    prompts.sort()

    answer_map = configured_answers({}) if answers is None else answers
    unknown = sorted({label for _, _, label in prompts if label not in answer_map})
    if unknown:
        joined = ", ".join(repr(label) for label in unknown)
        raise InitAuditError(
            f"pmbootstrap init has unanswered prompts: {joined}; "
            "update the explicit CI prompt map before building"
        )

    prompt_lines = [
        f"{line}:{kind}:{label}" for line, kind, label in prompts
    ]
    prompt_lines.extend(
        [
            f"init_source_sha256={hashlib.sha256(init_text.encode()).hexdigest()}",
            f"cli_source_sha256={hashlib.sha256(cli_text.encode()).hexdigest()}",
        ]
    )
    return "\n".join(prompt_lines) + "\n"


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(
            "Usage: audit_pmbootstrap_init.py <pmb/config/init.py> "
            "<pmb/helpers/cli.py> <output>",
            file=sys.stderr,
        )
        return 2
    init_path, cli_path, output_path = map(Path, argv)
    try:
        report = audit_sources(init_path, cli_path)
        output_path.write_text(report)
    except (InitAuditError, OSError, SyntaxError) as exc:
        print(f"ERROR: pmbootstrap init source audit failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
