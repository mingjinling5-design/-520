"""Offline export integrity checks; run: python -B -m unittest discover -s tests -v."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = next(Path(__file__).resolve().parents[1].rglob("导出阅读版.ps1"))
POWERSHELL = shutil.which("powershell") or str(
    Path(os.environ.get("WINDIR", r"C:\Windows")) / "System32/WindowsPowerShell/v1.0/powershell.exe"
)


@unittest.skipUnless(Path(POWERSHELL).is_file(), "Windows PowerShell is required")
class ExportIntegrityTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="reading-export-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.info = self.root / "资料"
        self.body_dir = self.root / "正文"
        self.info.mkdir()
        self.body_dir.mkdir()
        self.script = self.info / SCRIPT.name
        self.script.write_bytes(SCRIPT.read_bytes())
        self.source = "## 第001章 测试标题\n甲乙。\n"
        self.body = self.body_dir / "第001章.md"
        self.body.write_text(self.source, encoding="utf-8")
        (self.root / "总纲.md").write_text("## 第一卷 测试卷\n", encoding="utf-8")
        semantic = re.sub(r"\s", "", self.source).encode("utf-8")
        self.report = {
            "structuralStatus": "verified", "completedChapters": 1,
            "totalHan": 2, "totalNonWhitespace": 3,
            "chapterCounts": [{"chapter": 1, "title": "测试标题", "han": 2,
                               "nonWhitespace": 3, "file": self.body.name}],
            "fileChecks": [{"file": self.body.name,
                            "semanticSha256": hashlib.sha256(semantic).hexdigest().upper()}],
        }
        self.output = self.root / "全民诡异_第001-001章_阅读版.txt"
        self.output.write_text("previous verified export", encoding="utf-8")

    def run_export(self):
        (self.info / "字数核验.json").write_text(json.dumps(self.report, ensure_ascii=False), encoding="utf-8")
        return subprocess.run(
            [POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(self.script)],
            capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=30,
        )

    def assert_rejected(self, message="Manuscript changed since verification"):
        result = self.run_export()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(message, result.stderr)
        self.assertEqual(self.output.read_text(encoding="utf-8"), "previous verified export")

    def test_verified_source_exports(self):
        result = self.run_export()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("甲乙。", self.output.read_text(encoding="utf-8-sig"))

    def test_same_length_body_edit_is_rejected(self):
        self.body.write_text(self.source.replace("甲乙", "丙丁"), encoding="utf-8")
        self.assert_rejected()

    def test_heading_edit_is_rejected(self):
        self.body.write_text(self.source.replace("测试标题", "改后标题"), encoding="utf-8")
        self.assert_rejected()

    def test_whitespace_only_change_is_accepted(self):
        self.body.write_text(self.source.replace("甲乙。", "甲 乙。\n"), encoding="utf-8")
        result = self.run_export()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_verification_hash_is_rejected(self):
        self.report.pop("fileChecks")
        self.assert_rejected("Missing verification hash")


if __name__ == "__main__":
    unittest.main()
