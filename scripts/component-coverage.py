#!/usr/bin/env python3
"""List the app's view and controller types and the shared UI code they use."""

import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass, field
import json
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[1]
APP_MODULES = ("FabricUI", "FabricAppRole")
MODULES = (*APP_MODULES, "FabricComponents")
FAMILIES = ("rows", "controls", "feedback", "forms", "message", "search-and-frame",
            "composer", "details-and-thread", "sign-in", "calls-and-viewer")
UNOWNED = "unowned"
CATEGORIES = ("catalogued component", "tokens only", "by itself")
VIEW_BASES = frozenset("""
View NSViewRepresentable NSViewControllerRepresentable NSView NSViewController NSWindowController
NSHostingView NSHostingController NSCollectionViewItem NSSplitViewController NSTabViewController
NSSplitViewItemAccessoryViewController NSPageController NSControl NSButton NSColorWell
NSSegmentedControl NSPopUpButton NSComboBox NSPathControl NSSlider NSStepper NSDatePicker NSMatrix
NSLevelIndicator NSTextField NSSecureTextField NSSearchField NSTextView NSImageView NSClipView
NSScrollView NSStackView NSTableView NSTableRowView NSTableCellView NSOutlineView NSCollectionView
NSGridView NSBox NSVisualEffectView NSGlassEffectView NSGlassEffectContainerView NSSplitView
NSTabView NSProgressIndicator NSRulerView NSScroller NSOpenGLView
""".split())
DECLARATION = re.compile(
    r"\b(class|struct|enum|actor|protocol|extension)\s+"
    r"([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)\b([^{};]*?)\{"
)
ALIAS = re.compile(r"\btypealias\s+(\w+)(?:<[^<>]*>)?\s*=\s*([\w.]+)")
GENERIC = re.compile(r"<[^<>]*>")
TOKEN_APIS = {"FabricColor", "FabricFont", "FabricMetric", "DesignToken", "MetricToken", "PaintRole", "FontRole"}
LOCAL_DRAWING = re.compile(
    r"\b(?:NSBezierPath|CGPath|CGMutablePath|CAShapeLayer|CAGradientLayer|NSAttributedString|"
    r"NSButton|NSTextField|NSImageView|NSProgressIndicator|NSSegmentedControl|"
    r"Canvas|Text|Label|Image|Rectangle|RoundedRectangle|Circle|Capsule|Ellipse|Path)\s*\("
    r"|\.\s*(?:setFill|setStroke|fillPath|strokePath|foregroundStyle|foregroundColor|background)\s*\("
    r"|\.\s*(?:backgroundColor|borderColor|borderWidth|cornerRadius|strokeColor|fillColor|contentsGravity)\s*=(?!=)"
)
DIRECT_STYLE = re.compile(
    r"\b(?:NSColor|CGColor|Color)\s*\(\s*(?:srgbRed|red|white|hue)\s*:"
    r"|\b(?:NSColor|Color)\s*\.\s*(?:white|black|red|blue|green|gray|orange|yellow)\b"
    r"|\.\s*(?:cornerRadius|lineWidth|borderWidth)\s*[=(]\s*\d"
)


@dataclass(eq=False)
class Declaration:
    """A declaration and the portions of its body it owns."""

    module: str
    path: str
    line: int
    kind: str
    name: str
    bases: list
    start: int
    opening: int
    end: int
    nested: list = field(default_factory=list)
    fragments: list = field(default_factory=list)


def lexical_sources(root, paths):
    """Use the lint lexer for Swift comments, strings and interpolations."""
    source = [path.read_text(encoding="utf-8") for path in paths]
    program = """
        local $/;
        my $files = decode_json(<STDIN>);
        my @code = map {
            join("\\n", @{ Lint::Views::split_lines([split /\\n/, $_, -1])->{code} })
        } @$files;
        print encode_json(\\@code);
    """
    lexer = ROOT / "scripts/lint/lib"
    result = subprocess.run(
        ["/usr/bin/perl", "-I", str(lexer), "-MLint::Views", "-MJSON::PP", "-e", program],
        input=json.dumps(source), capture_output=True, text=True, check=True,
    )
    return dict(zip((path.relative_to(root).as_posix() for path in paths), json.loads(result.stdout)))


def declarations(path, code):
    """Read named declarations, including nested types and extension fragments."""
    closes = {}
    openings = []
    for brace in re.finditer("[{}]", code):
        if brace.group() == "{":
            openings.append(brace.start())
        elif openings:
            closes[openings.pop()] = brace.start()
    items = []
    parents = []
    for match in DECLARATION.finditer(code):
        kind, name, header = match.groups()
        if name in {"func", "var", "let", "subscript"} or header.lstrip().startswith("("):
            continue
        opening = match.end() - 1
        if opening not in closes:
            continue
        while parents and parents[-1].end < match.start():
            parents.pop()
        if parents and kind != "extension":
            name = parents[-1].name + "." + name
        header = re.split(r"\bwhere\b", header, maxsplit=1)[0]
        while GENERIC.search(header):
            header = GENERIC.sub("", header)
        bases = re.findall(r"[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*", header.partition(":")[2])
        item = Declaration(path.split("/")[1], path, code.count("\n", 0, match.start()) + 1,
                           kind, name, bases, match.start(), opening, closes[opening])
        if parents:
            parents[-1].nested.append(item)
        items.append(item)
        parents.append(item)
    for item in items:
        cursor = item.opening + 1
        own = []
        for child in item.nested:
            own.append(code[cursor:child.start])
            cursor = child.end + 1
        own.append(code[cursor:item.end])
        item.fragments.append((path, "\n".join(own)))
    return items


def family(path):
    """Assign a source file only when a family has an ownership rule for it."""
    relative = path.split("/", 2)[2]
    name = Path(relative).stem
    if relative.startswith(("RoomList/", "Design/Components/Rows/")) or name in {
        "MentionsListViewController", "SessionSidebar"
    }:
        return "rows"
    if relative.startswith(("Focus/", "Design/Components/Controls/")) or name in {
        "Buttons", "LinkButton", "Marks", "FieldView", "PreferencesControls", "PreferencesControlRows",
        "DetailsControls", "KeyStopButton", "AccessibleTextFields",
    }:
        return "controls"
    if (name != "QuitAlert" and relative.startswith(("Forms/Banners/", "Window/Health/", "Design/Components/Feedback/"))
            or name in {"ContentStates", "Notices", "SlackSpinner", "RefusalTriangle", "RoomStandingBar"}):
        return "feedback"
    if relative.startswith(("Auth/", "Onboarding/")) or name in {"SignInSurface", "FirstRunCoordinator"}:
        return "sign-in"
    if relative.startswith(("Composer/", "Compose/")) or name in {"ComposerSuggestions", "ComposingCommands"}:
        return "composer"
    if relative.startswith(("Details/", "Threads/", "Window/Inspector/")) or name.startswith((
        "MainWindowController+Details", "MainWindowController+PersonProfile", "MainWindowController+Threads"
    )):
        return "details-and-thread"
    if relative.startswith("Timeline/") or name in {
        "WindowInlineImages", "WindowLinkPreviews", "WindowPeoplePhotos", "WindowMediaInterest",
        "FindStepTarget", "JumpCapsule"
    }:
        return "message"
    if relative.startswith(("Calls/", "Media/", "Menus/", "Window/Media/")) or name.startswith((
        "MainWindowController+Calls", "MainWindowController+Media", "MainWindowController+Menus"
    )):
        return "calls-and-viewer"
    if relative.startswith(("Search/", "Window/Search", "Window/Navigation/", "Shell/", "Frame/")) or name in {
        "MainWindowController", "MainWindowController+Shell", "MainWindowController+Regions",
        "MainWindowController+PaneCurtain", "RoomPaneController", "InterfaceParts", "FloatingCardView",
    } or name.startswith("MainWindowController+Search"):
        return "search-and-frame"
    if relative.startswith(("Forms/", "Settings/", "Window/Forms/", "Window/Prompts/", "Window/Security/")) or name in {
        "Sheets", "FormSheet", "PreferencesRows", "SettingsFormRows", "DeleteMessageModal",
        "CardPopover", "MenuCard", "PopoverList"
    }:
        return "forms"
    return UNOWNED


def census(root):
    """Classify each app view or controller from its declaration, extensions and superclass."""
    paths = sorted(path for module in MODULES for path in (root / "Sources" / module).rglob("*.swift"))
    sources = lexical_sources(root, paths)
    items = [item for path, code in sources.items() for item in declarations(path, code)]
    by_name = defaultdict(list)
    extensions = []
    aliases = {}
    for path, code in sources.items():
        aliases.update(((path.split("/")[1], name), target) for name, target in ALIAS.findall(code))
    for item in items:
        if item.kind == "extension":
            extensions.append(item)
        else:
            by_name[item.name].append(item)

    def resolve(name, owner):
        """Look in the type's module and lexical scope before app dependencies."""
        module = owner.module
        first, _, suffix = name.partition(".")
        if suffix and first in MODULES:
            module, name = first, suffix
        for _ in range(len(aliases) + 1):
            target = aliases.get((module, name))
            if not target or target == name:
                break
            name = target
        scope = owner.name.split(".")
        for length in range(len(scope), -1, -1):
            qualified = ".".join((*scope[:length], name))
            candidates = by_name.get(qualified, [])
            local = [candidate for candidate in candidates if candidate.module == module]
            same_file = [candidate for candidate in local if candidate.path == owner.path]
            if len(same_file) == 1:
                return name, same_file[0]
            if len(local) == 1:
                return name, local[0]
            if qualified == name and len(candidates) == 1:
                return name, candidates[0]
        return name, None

    for extension in extensions:
        _, target = resolve(extension.name, extension)
        if target:
            target.bases.extend(extension.bases)
            target.fragments.extend(extension.fragments)

    catalogue = json.loads((root / "docs/design/component-inventory.json").read_text(encoding="utf-8"))
    patterns = [(entry["name"], set(entry["owners"]), re.compile(entry["call"])) for entry in catalogue]
    token_names = TOKEN_APIS | {
        item.name for item in items if "." not in item.name and (
            "/Design/Tokens/" in item.path
            or (item.module == "FabricComponents" and item.name.endswith(("Metrics", "Tokens")))
        )
    }
    token_pattern = re.compile(r"\b(?:" + "|".join(re.escape(name) for name in sorted(token_names)) + r")\b")
    cache = {}

    def evidence(item, visiting):
        """Follow local base types once, keeping component and token evidence separate."""
        if item in cache:
            return cache[item]
        if item in visiting:
            return False, set(), set(), set(), False
        kit = {
            name for name, owners, pattern in patterns
            if any(pattern.search(code) or (path in owners and pattern.search(item.name.split(".")[-1] + "("))
                   for path, code in item.fragments)
        }
        tokens = {match for _, code in item.fragments for match in token_pattern.findall(code)}
        drawing = {
            re.sub(r"\s+", "", match.group()) for path, code in item.fragments
            if path.split("/")[1] in APP_MODULES for match in LOCAL_DRAWING.finditer(code)
        }
        direct_style = any(
            DIRECT_STYLE.search(code) for path, code in item.fragments if path.split("/")[1] in APP_MODULES
        )
        view = False
        for base in item.bases:
            name, parent = resolve(base, item)
            if parent:
                inherited, parent_kit, parent_tokens, parent_drawing, parent_style = evidence(parent, visiting | {item})
                view |= inherited
                kit.update(parent_kit)
                tokens.update(parent_tokens)
                drawing.update(parent_drawing)
                direct_style |= parent_style
            else:
                view |= name.split(".")[-1] in VIEW_BASES
        cache[item] = view, kit, tokens, drawing, direct_style
        return cache[item]

    rows = []
    for item in items:
        if item.module not in APP_MODULES or item.kind not in {"class", "struct", "enum"}:
            continue
        view, kit, tokens, drawing, direct_style = evidence(item, set())
        if view:
            if kit and not drawing and not direct_style:
                category = CATEGORIES[0]
                details = ", ".join(sorted(kit))
            else:
                category = CATEGORIES[1] if tokens and not direct_style else CATEGORIES[2]
                clues = [", ".join(sorted(tokens))]
                if drawing:
                    clues.append("local drawing " + ", ".join(sorted(drawing)))
                if direct_style:
                    clues.append("local style literal")
                if kit:
                    clues.append("also uses " + ", ".join(sorted(kit)))
                details = " · ".join(filter(None, clues))
            rows.append((family(item.path), item.module + "." + item.name, category,
                         details, f"{item.path}:{item.line}"))
    return sorted(rows)


def summary(rows):
    """Print the three counts and rank families by their remaining types."""
    counts = {name: Counter() for name in (*FAMILIES, UNOWNED)}
    for name, _, category, _, _ in rows:
        counts[name][category] += 1
    ranking = sorted(FAMILIES, key=lambda name: (-counts[name][CATEGORIES[1]] - counts[name][CATEGORIES[2]], name))
    lines = [
        "| Family | Catalogued component | Tokens only | By itself | Outside the catalogue |",
        "| --- | ---: | ---: | ---: | ---: |",
    ]

    def line(name, count):
        return f"| {name} | {count[CATEGORIES[0]]} | {count[CATEGORIES[1]]} | {count[CATEGORIES[2]]} | {count[CATEGORIES[1]] + count[CATEGORIES[2]]} |"

    lines.extend(line(name, counts[name]) for name in (*ranking, UNOWNED))
    lines.append(line("**Total**", sum(counts.values(), Counter())))
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="repository to read")
    parser.add_argument("--summary", action="store_true", help="print only the Markdown totals and family ranking")
    args = parser.parse_args()
    rows = census(args.root.resolve())
    if not args.summary:
        print("Family\tType\tCoverage\tEvidence\tSource")
        for row in rows:
            print("\t".join(row))
        print()
    print(summary(rows))


if __name__ == "__main__":
    main()
