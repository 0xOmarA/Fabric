"""Tests for the component coverage census."""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "component-coverage.py"
INVENTORY = "docs/design/component-inventory.json"


class ComponentCoverageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.write(INVENTORY, "[]")

    def write(self, path, source):
        destination = self.root / path
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(source, encoding="utf-8")

    def run_census(self, *args):
        return subprocess.run(
            ["/usr/bin/python3", str(SCRIPT), "--root", str(self.root), *args],
            text=True, check=True, capture_output=True,
        ).stdout

    def coverage(self, output):
        return {
            name: (category, evidence)
            for line in output.splitlines()[1:] if line.count("\t") == 4
            for _, name, category, evidence, _ in [line.split("\t")]
        }

    def test_types_are_discovered_through_bases_aliases_and_extensions(self):
        # Arrange
        self.write("Sources/FabricUI/Forms/Sheet.swift", """
typealias Host<Content> = NSHostingController<Content>
class Sheet<Content: View>: Host<Content> {
    struct Header: SwiftUI.View {}
}
struct Adapter { }
struct Model<Content: View> { }
struct Style: ViewModifier {}
""")
        self.write("Sources/FabricUI/Forms/Adapter.swift", """
extension Adapter: NSViewControllerRepresentable {}
""")
        self.write("Sources/FabricAppRole/Window/Panel.swift", """
class Panel: FabricUI.Sheet<Int> {}
class Window: NSWindowController {}
""")

        # Act
        output = self.coverage(self.run_census())

        # Assert
        self.assertEqual(set(output), {
            "FabricUI.Sheet", "FabricUI.Sheet.Header", "FabricUI.Adapter",
            "FabricAppRole.Panel", "FabricAppRole.Window",
        })
        self.assertTrue(all(category == "by itself" for category, _ in output.values()))

    def test_a_catalogued_call_in_an_extension_beats_token_evidence(self):
        # Arrange
        self.write(INVENTORY, json.dumps([{
            "name": "Picture", "owners": ["Sources/FabricComponents/Picture.swift"],
            "call": r"\bPictureView\s*\(", "bypass": "unused", "callers": {"old/path": 99},
        }]))
        self.write("Sources/FabricComponents/Picture.swift", "open class PictureView: NSView {}\n")
        self.write("Sources/FabricUI/RoomList/Row.swift", """
class Row: NSView { let fill = FabricColor.background }
class PaletteOnly: NSView { let width = RowMetrics.width }
class KitMetricOnly: NSView { let side = PictureMetrics.side }
class CopiedPicture: PictureView {}
class Plain: NSView {}
""")
        self.write("Sources/FabricUI/RoomList/Row+Picture.swift", """
extension Row { func addPortrait() { insert(PictureView()) } }
""")
        self.write("Sources/FabricUI/Design/Tokens/Row.swift", "enum RowMetrics {}\n")
        self.write("Sources/FabricComponents/PictureTokens.swift", "enum PictureMetrics {}\n")

        # Act
        output = self.coverage(self.run_census())

        # Assert
        self.assertEqual(output["FabricUI.Row"], ("catalogued component", "Picture"))
        self.assertEqual(output["FabricUI.CopiedPicture"], ("catalogued component", "Picture"))
        self.assertEqual(output["FabricUI.PaletteOnly"], ("tokens only", "RowMetrics"))
        self.assertEqual(output["FabricUI.KitMetricOnly"], ("tokens only", "PictureMetrics"))
        self.assertEqual(output["FabricUI.Plain"], ("by itself", ""))

    def test_comments_strings_and_nested_views_do_not_credit_the_outer_type(self):
        # Arrange
        self.write(INVENTORY, json.dumps([{
            "name": "Picture", "owners": [], "call": r"\bPictureView\s*\(",
        }]))
        self.write("Sources/FabricUI/Search/Panel.swift", '''
/* class Phantom: NSView { /* nested comment */ } */
struct Panel: View {
    let text = #"PictureView() and FabricColor"#
    let example = """
        class Unshipped: NSView { }
        PictureView()
        """
    // let token = FabricColor.row
    struct Child: View { var body: some View { PictureView() } }
}
''')

        # Act
        output = self.coverage(self.run_census())

        # Assert
        self.assertEqual(output, {
            "FabricUI.Panel": ("by itself", ""),
            "FabricUI.Panel.Child": ("catalogued component", "Picture"),
        })

    def test_summary_orders_families_by_views_outside_the_catalogue(self):
        # Arrange
        self.write("Sources/FabricUI/Timeline/Message.swift", """
class One: NSView {}
class Two: NSView { let ink = FabricColor.body }
""")
        self.write("Sources/FabricUI/Forms/Sheet.swift", "class Sheet: NSView {}\n")

        # Act
        report = self.run_census("--summary")

        # Assert
        self.assertLess(report.index("| message "), report.index("| forms "))
        self.assertIn("| **Total** | 0 | 1 | 2 | 3 |", report)
        self.assertNotIn("FabricUI.One", report)

    def test_mixed_presentation_counts_as_remaining_work(self):
        # Arrange
        self.write(INVENTORY, json.dumps([{
            "name": "Picture", "owners": ["Sources/FabricComponents/Picture.swift"],
            "call": r"\bPictureView\s*\(",
        }]))
        self.write("Sources/FabricComponents/Picture.swift", """
open class PictureView: NSView { let outline = NSBezierPath() }
""")
        self.write("Sources/FabricUI/Details/Mixed.swift", """
class KitOnly: PictureView {}
class TokenAndPicture: PictureView { let label = NSTextField(labelWithString: "Example")
    let ink = FabricColor.body
}
class RawAndPicture: PictureView { let colour = NSColor.red }
class Unassigned: NSView {}
""")
        self.write("Sources/FabricUI/Frame/Plain.swift", "class Unframed: NSView {}\n")
        self.write("Sources/FabricUI/Attention/Unassigned.swift", "class AttentionView: NSView {}\n")

        # Act
        text = self.run_census()
        output = self.coverage(text)

        # Assert
        self.assertEqual(output["FabricUI.KitOnly"], ("catalogued component", "Picture"))
        self.assertEqual(output["FabricUI.TokenAndPicture"][0], "tokens only")
        self.assertIn("local drawing NSTextField(", output["FabricUI.TokenAndPicture"][1])
        self.assertEqual(output["FabricUI.RawAndPicture"][0], "by itself")
        self.assertIn("local style literal", output["FabricUI.RawAndPicture"][1])
        self.assertIn("unowned\tFabricUI.AttentionView\tby itself", text)
        self.assertIn("details-and-thread\tFabricUI.Unassigned\tby itself", text)
        self.assertIn("search-and-frame\tFabricUI.Unframed\tby itself", text)


if __name__ == "__main__":
    unittest.main()
