import io
import os
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parents[1] / "scripts"))

import pmbootstrap_init


class PromptParsingTests(unittest.TestCase):
    def test_prompt_split_across_output_chunks(self):
        reader = pmbootstrap_init.PromptReader()
        self.assertIsNone(reader.feed(b"\x1b[1m[12:34:56] Work pa"))
        prompt = reader.feed(b"th [/tmp/pm work]\x1b[0m: ")
        self.assertEqual(
            prompt,
            pmbootstrap_init.Prompt("Work path", "/tmp/pm work"),
        )

    def test_unknown_prompt_fails_closed(self):
        with self.assertRaisesRegex(pmbootstrap_init.PromptError, "refusing to guess"):
            pmbootstrap_init.resolve_answer(
                pmbootstrap_init.Prompt("New upstream question?", "maybe"),
                pmbootstrap_init.configured_answers({}),
            )

    def test_default_is_used_only_for_known_prompt(self):
        prompt = pmbootstrap_init.Prompt("Provider", "default")
        self.assertEqual(
            pmbootstrap_init.resolve_answer(
                prompt, pmbootstrap_init.configured_answers({})
            ),
            "default",
        )

    def test_parenthetical_prompt_text_is_not_mistaken_for_choices(self):
        prompt = pmbootstrap_init.parse_prompt(
            b"\x1b[1m[12:34:56] Device hostname (short form, e.g. 'foo') "
            b"[santoni]\x1b[0m: "
        )
        self.assertEqual(
            prompt,
            pmbootstrap_init.Prompt(
                "Device hostname (short form, e.g. 'foo')", "santoni"
            ),
        )


class ProcessTests(unittest.TestCase):
    def test_split_prompt_answered_and_child_exits_successfully(self):
        program = (
            "import os,sys,time;"
            "os.write(1,b'\\x1b[1m[12:34:56] Work pa');"
            "time.sleep(0.05);"
            "os.write(1,b'th [/tmp/build work]\\x1b[0m: ');"
            "answer=sys.stdin.readline().strip();"
            "sys.exit(0 if answer=='/tmp/build work' else 41)"
        )
        output = io.BytesIO()
        errors = io.BytesIO()
        status = pmbootstrap_init.run_command(
            [sys.executable, "-c", program],
            env={**os.environ, "PMBOOTSTRAP_WORK": "/tmp/build work"},
            output=output,
            errors=errors,
            timeout=5,
        )
        self.assertEqual(status, 0)
        self.assertIn(b"Answered known init prompt: Work path", errors.getvalue())

    def test_child_exit_code_is_propagated(self):
        status = pmbootstrap_init.run_command(
            [sys.executable, "-c", "raise SystemExit(37)"],
            output=io.BytesIO(),
            errors=io.BytesIO(),
            timeout=5,
        )
        self.assertEqual(status, 37)

    def test_unexpected_prompt_terminates_without_hanging(self):
        program = (
            "import os,sys;"
            "os.write(1,b'\\x1b[1m[12:34:56] Unknown question? [x]\\x1b[0m: ');"
            "sys.stdin.readline()"
        )
        errors = io.BytesIO()
        status = pmbootstrap_init.run_command(
            [sys.executable, "-c", program],
            output=io.BytesIO(),
            errors=errors,
            timeout=5,
        )
        self.assertEqual(status, 2)
        self.assertIn(b"refusing to guess", errors.getvalue())

    def test_rejected_answer_terminates_the_process(self):
        program = (
            "import os,sys,time;"
            "os.write(1,b'\\x1b[1m[12:34:56] Work path [/tmp]\\x1b[0m: ');"
            "sys.stdin.readline();"
            "os.write(1,b'ERROR: Input did not pass validation\\n');"
            "time.sleep(10)"
        )
        errors = io.BytesIO()
        status = pmbootstrap_init.run_command(
            [sys.executable, "-c", program],
            env={**os.environ, "PMBOOTSTRAP_WORK": "/tmp"},
            output=io.BytesIO(),
            errors=errors,
            timeout=5,
        )
        self.assertEqual(status, 2)
        self.assertIn(b"rejected a configured init answer", errors.getvalue())

    def test_init_timeout_terminates_the_process(self):
        errors = io.BytesIO()
        status = pmbootstrap_init.run_command(
            [sys.executable, "-c", "import time; time.sleep(10)"],
            output=io.BytesIO(),
            errors=errors,
            timeout=0.1,
        )
        self.assertEqual(status, 2)
        self.assertIn(b"exceeded its 0.1-second timeout", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
