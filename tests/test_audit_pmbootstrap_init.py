import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parents[1] / "scripts"))

import audit_pmbootstrap_init


class InitSourceAuditTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.root = Path(self.temp_dir.name)
        self.init_source = self.root / "init.py"
        self.cli_source = self.root / "cli.py"
        self.cli_source.write_text(
            'answer = input(f"{line_color}: ")\n'
            "if get_context().assume_yes and not no_assumptions:\n"
        )

    def tearDown(self):
        self.temp_dir.cleanup()

    def test_audits_known_questions_and_records_hashes(self):
        self.init_source.write_text(
            'def frontend():\n'
            '    ask("Work path")\n'
            '    confirm("Change them?")\n'
            "    confirm()\n"
        )
        report = audit_pmbootstrap_init.audit_sources(
            self.init_source, self.cli_source
        )
        self.assertIn("ask:Work path", report)
        self.assertIn("confirm:Change them?", report)
        self.assertIn("confirm:Continue?", report)
        self.assertIn("init_source_sha256=", report)
        self.assertIn("cli_source_sha256=", report)

    def test_unmapped_question_is_rejected(self):
        self.init_source.write_text('def frontend():\n    ask("New prompt")\n')
        with self.assertRaisesRegex(
            audit_pmbootstrap_init.InitAuditError, "unanswered prompts"
        ):
            audit_pmbootstrap_init.audit_sources(
                self.init_source, self.cli_source
            )

    def test_dynamic_prompt_is_rejected(self):
        self.init_source.write_text("def frontend():\n    ask(label)\n")
        with self.assertRaisesRegex(
            audit_pmbootstrap_init.InitAuditError, "non-literal prompt"
        ):
            audit_pmbootstrap_init.audit_sources(
                self.init_source, self.cli_source
            )

    def test_changed_terminal_input_format_is_rejected(self):
        self.init_source.write_text('def frontend():\n    ask("Work path")\n')
        self.cli_source.write_text("answer = input('Question: ')\n")
        with self.assertRaisesRegex(
            audit_pmbootstrap_init.InitAuditError, "formatting changed"
        ):
            audit_pmbootstrap_init.audit_sources(
                self.init_source, self.cli_source
            )


if __name__ == "__main__":
    unittest.main()
