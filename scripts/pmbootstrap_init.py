#!/usr/bin/env python3
"""Run pmbootstrap init in a PTY with explicit, fail-closed answers."""

from __future__ import annotations

import errno
import fcntl
import os
import pty
import re
import select
import selectors
import signal
import struct
import sys
import termios
import time
from dataclasses import dataclass
from typing import BinaryIO, Mapping, Sequence


ANSI_ESCAPE = re.compile(rb"\x1b\[[0-?]*[ -/]*[@-~]")
PROMPT_LINE = re.compile(r"^\[(\d{2}:\d{2}:\d{2})\]\s+(.*):\s*$")
DEFAULT_SUFFIX = re.compile(r"\s+\[([^\]]*)\]$")
CHOICES_SUFFIX = re.compile(r"\s+\(([^)]*/[^)]*)\)$")
INVALID_ANSWER = re.compile(
    rb"ERROR: (?:Input did not pass validation|Invalid [^\r\n]* specified)"
)
MAX_PROMPT_BYTES = 16 * 1024
MAX_PROMPTS = 128
INIT_TIMEOUT_SECONDS = 1800


class PromptError(Exception):
    """Raised when an init prompt cannot be answered safely."""


@dataclass(frozen=True)
class Prompt:
    label: str
    displayed_default: str | None


def parse_prompt(raw_line: bytes) -> Prompt | None:
    """Parse only pmbootstrap's timestamped, bold CLI input prompt."""
    text = ANSI_ESCAPE.sub(b"", raw_line).decode("utf-8", "replace").rstrip("\r")
    match = PROMPT_LINE.fullmatch(text)
    if not match:
        return None

    raw_body = match.group(2)
    default_match = DEFAULT_SUFFIX.search(raw_body)
    displayed_default = default_match.group(1) if default_match else None
    label = raw_body[: default_match.start()] if default_match else raw_body
    label = CHOICES_SUFFIX.sub("", label).strip()

    # pmbootstrap's input helper writes the question in bold, unlike log lines.
    # A default suffix also makes prompts detectable if a terminal strips color.
    is_bold_prompt = b"\x1b[1m" in raw_line and b"\x1b[0m:" in raw_line
    if not is_bold_prompt and displayed_default is None:
        return None
    return Prompt(label, displayed_default)


class PromptReader:
    """Accumulate PTY chunks without assuming a prompt arrives in one read."""

    def __init__(self) -> None:
        self.pending = bytearray()
        self.prompt_count = 0

    def feed(self, chunk: bytes) -> Prompt | None:
        self.pending.extend(chunk)
        if len(self.pending) > MAX_PROMPT_BYTES:
            raise PromptError("pmbootstrap output line exceeded the prompt buffer limit")

        delimiter = max(self.pending.rfind(b"\n"), self.pending.rfind(b"\r"))
        if delimiter >= 0:
            del self.pending[: delimiter + 1]
        prompt = parse_prompt(bytes(self.pending))
        if prompt is not None:
            self.pending.clear()
            self.prompt_count += 1
            if self.prompt_count > MAX_PROMPTS:
                raise PromptError(f"pmbootstrap exceeded {MAX_PROMPTS} init prompts")
        return prompt


def configured_answers(env: Mapping[str, str]) -> dict[str, str | None]:
    """Return intentional answers; None means accept a known displayed default."""
    return {
        "Work path": env.get("PMBOOTSTRAP_WORK"),
        "pmaports path": env.get("PMBOOTSTRAP_APORTS"),
        "Channel": "edge",
        "Vendor": "qcom",
        "Device codename": "msm89x7",
        "Type?": "mainline",
        "Kernel": "stable",
        "Username": "user",
        "User interface": "console",
        "Which service manager should be used?": None,
        "Provider": None,
        "Keymap": None,
        "Extra space size": "0",
        "Boot size": "512",
        "Jobs": env.get("PMBOOTSTRAP_JOBS"),
        "Ccache size": "1G",
        "Enable background timer to prevent repeated sudo authorization?": "n",
        "Select a mirror": None,
        "Extra packages": "none",
        "Locale": "en_US",
        "Device hostname (short form, e.g. 'foo')": "santoni",
        "Continue?": "y",
        "Do you want to create a new device port?": "n",
        "Change them?": "n",
        "Enable this package?": "n",
        "Use this timezone instead of GMT?": "n",
        "Change mirror?": "n",
        "Would you like to copy these public keys to the device?": "n",
        "Build outdated packages during 'pmbootstrap install'?": "y",
        "Zap existing chroots to apply configuration?": "n",
    }


def resolve_answer(prompt: Prompt, answers: Mapping[str, str | None]) -> str:
    if prompt.label not in answers:
        raise PromptError(
            f"unexpected pmbootstrap init prompt {prompt.label!r}; refusing to guess"
        )
    answer = answers[prompt.label]
    if answer is None:
        if prompt.displayed_default is None:
            raise PromptError(
                f"prompt {prompt.label!r} has no displayed default to accept"
            )
        answer = prompt.displayed_default
    if not answer:
        raise PromptError(f"prompt {prompt.label!r} resolved to an empty answer")
    return answer


def _write_all(fd: int, data: bytes) -> None:
    view = memoryview(data)
    while view:
        try:
            written = os.write(fd, view)
        except BlockingIOError:
            writable, _, _ = select.select([], [fd], [], 5)
            if not writable:
                raise OSError("timed out writing an init answer to the PTY")
            continue
        if written <= 0:
            raise OSError("PTY closed while writing an init answer")
        view = view[written:]


def _terminate(pid: int) -> None:
    try:
        os.killpg(pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        try:
            done, _ = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            return
        if done:
            return
        time.sleep(0.05)
    try:
        os.killpg(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def run_command(
    command: Sequence[str],
    *,
    env: Mapping[str, str] | None = None,
    output: BinaryIO | None = None,
    errors: BinaryIO | None = None,
    timeout: int = INIT_TIMEOUT_SECONDS,
) -> int:
    if not command:
        raise ValueError("pmbootstrap command must not be empty")

    output = output or sys.stdout.buffer
    errors = errors or sys.stderr.buffer
    child_env = dict(os.environ if env is None else env)
    child_env.pop("NO_COLOR", None)
    child_env["TERM"] = child_env.get("TERM", "xterm-256color")
    answers = configured_answers(child_env)

    pid, master = pty.fork()
    if pid == 0:
        try:
            os.execvpe(command[0], list(command), child_env)
        except OSError as exc:
            os.write(2, f"Could not start pmbootstrap: {exc}\n".encode())
            os._exit(127)

    fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 200, 0, 0))
    os.set_blocking(master, False)
    selector = selectors.DefaultSelector()
    selector.register(master, selectors.EVENT_READ)
    reader = PromptReader()
    started = time.monotonic()
    child_status: int | None = None
    eof = False
    failure: str | None = None
    output_tail = bytearray()

    try:
        while not eof or child_status is None:
            if time.monotonic() - started > timeout:
                failure = f"pmbootstrap init exceeded its {timeout}-second timeout"
                break

            for key, _ in selector.select(timeout=0.25):
                try:
                    chunk = os.read(key.fd, 4096)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        eof = True
                        continue
                    if exc.errno == errno.EAGAIN:
                        continue
                    raise
                if not chunk:
                    eof = True
                    continue
                output.write(chunk)
                output.flush()
                output_tail.extend(chunk)
                if len(output_tail) > 8192:
                    del output_tail[:-4096]
                if INVALID_ANSWER.search(output_tail):
                    failure = "pmbootstrap rejected a configured init answer"
                    break

                try:
                    prompt = reader.feed(chunk)
                except PromptError as exc:
                    failure = str(exc)
                    break
                if prompt is None:
                    continue
                try:
                    answer = resolve_answer(prompt, answers)
                except PromptError as exc:
                    failure = str(exc)
                    break
                try:
                    _write_all(master, answer.encode("utf-8") + b"\n")
                except OSError as exc:
                    failure = f"could not send an answer to pmbootstrap: {exc}"
                    break
                errors.write(
                    f"[CI] Answered known init prompt: {prompt.label}\n".encode()
                )
                errors.flush()

            if failure:
                break
            if child_status is None:
                done, status = os.waitpid(pid, os.WNOHANG)
                if done:
                    child_status = status
    finally:
        selector.close()

    if failure:
        errors.write(f"ERROR: {failure}\n".encode())
        errors.flush()
        _terminate(pid)
        try:
            _, child_status = os.waitpid(pid, 0)
        except ChildProcessError:
            pass
        os.close(master)
        return 2

    if child_status is None:
        _, child_status = os.waitpid(pid, 0)
    os.close(master)
    if os.WIFEXITED(child_status):
        return os.WEXITSTATUS(child_status)
    if os.WIFSIGNALED(child_status):
        return 128 + os.WTERMSIG(child_status)
    return 1


def main(argv: Sequence[str]) -> int:
    try:
        separator = argv.index("--")
    except ValueError:
        sys.stderr.write("Usage: pmbootstrap_init.py -- <pmbootstrap command>\n")
        return 2
    return run_command(argv[separator + 1 :])


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
