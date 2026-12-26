import json
from pathlib import Path
import tempfile
import unittest

from Scripts.library_reports import collect


class LibraryReportTests(unittest.TestCase):
    def test_mixed_export_and_incomplete_runs(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            items = [{"suggestedHumanReadableName": "trackfold-edited_0_ABC.json",
                      "exportedFileName": "unrelated.json"}]
            for size in (100000, 50000, 10000):
                path = folder / f"{size}.json"
                path.write_text(json.dumps({"tracks": size}))
                items.append({"suggestedHumanReadableName": f"library-{size}_0_DEF.json",
                              "exportedFileName": path.name})

            def read(attachments):
                (folder / "manifest.json").write_text(json.dumps([{"attachments": attachments}]))
                return collect(folder)

            self.assertEqual([r["tracks"] for r in read(items)], [10000, 50000, 100000])
            with self.assertRaises(ValueError):
                read(items[:-1])
            with self.assertRaises(ValueError):
                read(items + items[-1:])
            items[-1]["suggestedHumanReadableName"] = "library-50000_0_EFG.json"
            with self.assertRaises(ValueError):
                read(items)
