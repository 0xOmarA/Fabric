"""An immutable affected-test plan and a comparison against a full-gate result."""

from collections import defaultdict
from fnmatch import fnmatchcase
from pathlib import Path, PurePosixPath
import re
import shlex
import subprocess

TEST_SUITES = ("ui", "integration", "system", "unit", "interop", "calls", "design")
COMPONENTS = {"generated", "resources", "assets", "fixtures", "vendor", "build", "configuration", "plugins"}
SUPPORT = {"support", "harness", "testsupport", "helpers", "doubles", "fixtures"}
PARTS = re.compile(r"^[A-Za-z][A-Za-z0-9_]*$")
FILE_LOCATION = re.compile(r"/([^/]+\.swift):\d+:\d+$")
GENERATED_STAMP = re.compile(br"\b(?:generated (?:by|from|file)|do not edit)\b", re.IGNORECASE)
FINDINGS = re.compile(r"^test-report: (FAILED|UNFINISHED|UNJUDGED) (\S+)", re.MULTILINE)
INVENTORY_FAILURE = re.compile(r"Test ([\w.]+(?:\([^\n]*?\))?) recorded an issue")
STEP_LINE = re.compile(r"^([\w-]+): (\d{4}-\d{6}-[0-9a-f]{4}) done exit=(\d+) took=(\d+)s", re.MULTILINE)
ANSI = re.compile(r"\x1b\[[0-9;]*m")
PATH_TABLE = Path(__file__).resolve().parents[1] / "test-paths.txt"
INVENTORY = {"FabricUITests": "FirstClickInventoryTests.swift",
             "FabricAppRoleTests": "LaunchPathTests.swift", "FabricDesignTests": "RenderMatrixTests.swift"}


def step_logs(log):
    steps = list(STEP_LINE.finditer(log))
    for index, step in enumerate(steps):
        end = steps[index + 1].start() if index + 1 < len(steps) else len(log)
        yield step.groups(), log[step.start():end]


def changes_from_raw(raw):
    """Git --raw -z --no-renames gives a header followed by one path per change."""
    fields = raw.rstrip(b"\0").split(b"\0") if raw else []
    return [{"path": path.decode("utf-8", "surrogateescape"),
             "modes": record[1:].decode("ascii").split()[:2]}
            for record, path in zip(fields[::2], fields[1::2])]


def legacy_full_check_input(change):
    path = PurePosixPath(change["path"])
    return (len(path.parts) < 3 or path.parts[0] not in {"Sources", "Tests"}
            or path.suffix != ".swift" or path.name.lower().endswith(".generated.swift")
            or any(part.lower() in COMPONENTS | {".build"} or part.lower().endswith(".xcassets")
                   for part in path.parts)
            or change.get("generated", False)
            or any(mode not in {"000000", "100644", "100755"} for mode in change["modes"]))


def read_paths():
    rules = []
    for line in PATH_TABLE.read_text().splitlines():
        fields = line.partition("#")[0].split()
        if not fields:
            continue
        pattern, action, *targets = fields
        if action in {"targets", "peers"}:
            if not targets or not all(PARTS.fullmatch(name) for name in targets):
                raise ValueError(f"missing or invalid targets for {pattern}")
        elif action not in {"everything", "inventory", "tooling", "harness", "module", "tests"} or targets:
            raise ValueError(f"invalid path rule for {pattern}")
        rules.append((pattern, action, targets))
    if not rules:
        raise ValueError("empty proof path table")
    return rules


def path_rule(change, rules):
    if any(mode not in {"000000", "100644", "100755"} for mode in change["modes"]):
        return "everything", []
    path = change["path"]
    for pattern, action, targets in rules:
        if pattern.endswith("/**"):
            matched = path.startswith(pattern[:-2])
        else:
            matched = pattern.count("/") == path.count("/") and fnmatchcase(path, pattern)
        if matched:
            return action, targets
    return "everything", []


def describe_changes(changes, read_blob):
    if any(legacy_full_check_input(change) for change in changes):
        return changes
    for change in changes:
        path = change["path"]
        # The preimage matters for deletions and for edits that remove the banner.
        for version, mode in zip(("base", "candidate"), change["modes"]):
            if mode in {"100644", "100755"} and GENERATED_STAMP.search(read_blob(version, path)[:512]):
                change["generated"] = True
                break
    return changes


def reach_plan(scope, targets=(), files=None):
    return {"scope": scope, "targets": list(targets), "files": {} if files is None else files}


def broad(changes, reason):
    return {**reach_plan("everything"), "file_roots": {}, "suites": list(TEST_SUITES), "filters": {},
            "changes": changes, "rules": [reason], "retry": reach_plan("everything")}


def runner_edges(script):
    match = re.search(r"^RUNTIME_EXECUTABLES=\(\s*(.*?)^\)", script, re.MULTILINE | re.DOTALL)
    if not match:
        raise ValueError("runner publishes no runtime executable dependency table")
    edges = {}
    for item in shlex.split(match[1], comments=True):
        target, separator, commands = item.partition(":")
        if not separator or not PARTS.fullmatch(target) or not commands:
            raise ValueError("cannot read runtime executable dependency table")
        edges.setdefault(target, set()).update(commands.split())
    return edges


def classify_tests(text):
    routing = defaultdict(set)
    for line in text.splitlines():
        fields = line.split("#", 1)[0].split()
        if len(fields) != 2:
            continue
        test, kind = fields
        target = test.partition(".")[0]
        if "." in test and kind != "calls":
            continue
        if kind == "platform":
            routing[target].add("platform")
        elif kind in TEST_SUITES or kind == "process":
            routing[target].add("unit" if kind == "process" else kind)
    return routing


def package_graph(package, runtime):
    records = {node["name"]: node for node in package["targets"]}
    if not records:
        raise ValueError("empty SwiftPM target graph")
    # The runner names build products. Map executable products back to their source targets.
    products = {product["name"]: product["targets"] for product in package.get("products", [])}
    edges = {}
    for name, record in records.items():
        if not PARTS.fullmatch(name):
            raise ValueError(f"unsupported target name: {name}")
        dependencies = set()
        for dependency in record.get("dependencies", []):
            if len(dependency) != 1:
                raise ValueError(f"unsupported dependency for {name}")
            kind, values = next(iter(dependency.items()))
            linked = values[0]
            if kind not in ("target", "byName", "product"):
                raise ValueError(f"unsupported dependency kind for {name}: {kind}")
            if linked in records:
                dependencies.add(linked)
            elif kind == "target":
                raise ValueError(f"unknown local target {linked} in {name}")
            elif kind == "byName" and linked not in products:
                raise ValueError(f"ambiguous by-name dependency {linked} in {name}")
            elif linked in products:
                dependencies.update(products[linked])
        for command in runtime.get(name, ()):
            dependencies.update(products.get(command, [command]))
        if dependencies - records.keys():
            raise ValueError(f"unknown runtime dependency for {name}: {sorted(dependencies - records.keys())}")
        edges[name] = dependencies
    if runtime.keys() - records.keys():
        raise ValueError("runtime dependency table names an unknown test target")
    return records, edges


def target_root(name, node):
    return PurePosixPath(node.get("path") or f"{'Tests' if node['type'] == 'test' else 'Sources'}/{name}")


def owning_target(records, path, *, include_inputs=False):
    path = PurePosixPath(path)
    owners = []
    for name, node in records.items():
        root = target_root(name, node)
        if root not in path.parents:
            continue
        relative = path.relative_to(root)
        if include_inputs and node["type"] == "test" and any(
                part.lower() in SUPPORT | COMPONENTS for part in relative.parts[:-1]):
            owners.append((len(root.parts), name))
            continue
        if any(PurePosixPath(excluded) == relative or PurePosixPath(excluded) in relative.parents
               for excluded in node.get("exclude", [])):
            continue
        sources = node.get("sources")
        if sources is not None and not any(
                PurePosixPath(source) == relative or PurePosixPath(source) in relative.parents
                for source in sources):
            continue
        if not include_inputs and any(
                PurePosixPath(resource["path"]) == relative or PurePosixPath(resource["path"]) in relative.parents
               for resource in node.get("resources") or []):
            continue
        owners.append((len(root.parts), name))
    if not owners:
        return None
    depth = max(length for length, _ in owners)
    closest = [name for length, name in owners if length == depth]
    return closest[0] if len(closest) == 1 else None


def reaches(edges, root, wanted):
    frontier = [root]
    seen = set()
    while frontier:
        name = frontier.pop()
        if name == wanted:
            return True
        if name not in seen:
            seen.add(name)
            frontier.extend(edges[name])
    return False


def retry_reach(changes, records, edges, tests):
    # The full check has historically used transitive reach to decide which
    # failures may be retried together. A smaller proof does not change that rule.
    if any(legacy_full_check_input(change) for change in changes):
        return reach_plan("everything")
    owners = {owning_target(records, change["path"]) for change in changes}
    if None in owners or any(records[name]["type"] == "test" and name not in tests for name in owners):
        return reach_plan("everything")
    reached = {test for test in tests if any(reaches(edges, test, name) for name in owners)}
    return reach_plan("affected", sorted(reached))


def select(changes, package, script, classifications, test_sources, path_rules=None):
    """Test source existence/count is evidence of a test file, not an inventory oracle."""
    try:
        path_rules = read_paths() if path_rules is None else path_rules
        routed = [path_rule(change, path_rules) for change in changes]
        global_paths = [change["path"] for change, (action, _) in zip(changes, routed) if action == "everything"]
        if global_paths:
            return broad(changes, f"full check required by path: {', '.join(global_paths)}")
        if not changes:
            return broad(changes, "no changed paths to classify")
        records, edges = package_graph(package, runner_edges(script))
        routing = classify_tests(classifications)
        declared_tests = {name for name, node in records.items() if node["type"] == "test"}
        if not declared_tests or not declared_tests <= routing.keys():
            raise ValueError("test targets do not all have a runner class")
        tests = {name for name in declared_tests if "platform" not in routing[name]}
    except (KeyError, TypeError, IndexError, OSError, ValueError) as error:
        return broad(changes, f"unavailable proof inputs: {error}")

    whole, files, changed_tests, reasons = set(), defaultdict(set), set(), []
    shared_test_code = False
    for change, (action, targets) in zip(changes, routed):
        path = change["path"]
        if action in {"module", "tests"}:
            name = owning_target(records, path, include_inputs=True)
            if action == "module" and name and name not in declared_tests:
                # Every test target that reaches the module, through the package graph or through an executable
                # it launches. Running only the module's own tests missed 55 of 483 recorded failures, among them
                # the four of the 2026-11-23 revert (a FabricPresentation change broke runtime, system and
                # capability tests).
                own = name + "Tests"
                affected = {test for test in tests if reaches(edges, test, name)} | ({own} & tests)
                if not affected:
                    return broad(changes, f"{path}: no direct test consumer of {name}")
                whole.update(affected)
                reasons.append(f"{path}: run {', '.join(sorted(affected))}")
            elif action == "tests" and name in tests:
                relative = PurePosixPath(path).relative_to(target_root(name, records[name]))
                if not test_sources.get(path) or len(routing[name]) != 1 or any(
                        part.lower() in SUPPORT | COMPONENTS for part in relative.parts[:-1]):
                    whole.add(name)
                    reasons.append(f"{path}: support, removal, no declarations, or split lane; run {name}")
                else:
                    files[name].add(relative.name)
                    changed_tests.add(name)
                    reasons.append(f"{path}: run the changed test file")
            else:
                return broad(changes, f"{path}: no unambiguous test route")
        elif action == "inventory":
            whole.add("FabricToolingTests")
            for name, file in INVENTORY.items():
                files[name].add(file)
            reasons.append(f"{path}: run tooling and the UI and design inventories")
        elif action == "tooling":
            whole.add("FabricToolingTests")
            reasons.append(f"{path}: run tooling")
        else:
            whole.update(targets)
            if action in {"harness", "peers"}:
                shared_test_code = True
            if action == "harness":
                consumers = {test for test in tests if "FabricTestHarness" in edges[test]}
                if not consumers:
                    return broad(changes, f"{path}: no test harness consumers")
                whole.update(consumers)
            reasons.append(f"{path}: apply the {action} path rule")
    if shared_test_code:
        whole.update(changed_tests)
    selected = whole | files.keys()
    if not selected or not selected <= tests:
        return broad(changes, f"missing ordinary test targets: {', '.join(sorted(selected - tests))}")
    if whole == tests:
        return broad(changes, "path rules include every ordinary test target")
    runs = {}
    for suite in TEST_SUITES:
        filters = {name: None if name in whole else sorted(files[name])
                   for name in sorted(selected) if suite in routing[name]}
        if filters:
            runs[suite] = filters
    file_filters = {name: sorted(paths) for name, paths in files.items() if name not in whole}
    return {**reach_plan("affected", sorted(whole), file_filters),
            "file_roots": {name: str(target_root(name, records[name])) for name in files if name not in whole},
            "suites": list(runs), "filters": runs, "changes": changes, "rules": reasons,
            "retry": retry_reach(changes, records, edges, tests)}


def filter_for(suite_plan):
    for name, files in suite_plan.items():
        if files is None:
            yield rf"^{name}\."
        else:
            yield rf"^{name}\..*/(?:{'|'.join(map(re.escape, files))}):[0-9]+:[0-9]+$"


def test_identity(test):
    return test.get("id") or test.get("fullID") or ""


def basename(test):
    path = test.get("file")
    if path:
        return PurePosixPath(path).name
    match = FILE_LOCATION.search(test.get("fullID") or "")
    return match[1] if match else None


def includes(plan, test):
    if plan["scope"] == "everything":
        return True
    target, dot, _ = test_identity(test).partition(".")
    if not dot:
        return None
    if target in plan["targets"]:
        return True
    files = plan["files"].get(target)
    if not files:
        return False
    name = basename(test)
    return name in files if name else None


def selected_set_passed(plan, suite, report):
    """A filtered exit 0 is insufficient. Each target/file filter must have discovered evidence."""
    if not report or report.get("passed") is not True:
        return False
    evidence = defaultdict(set)
    executed = set()
    for test in report.get("tests", []):
        name = test_identity(test).split(".", 1)[0]
        if includes(plan, test) is not True or name not in plan["filters"][suite]:
            return False
        if test.get("outcome") == "passed":
            executed.add(name)
        elif test.get("outcome") != "not run" or not test.get("notRunBecause"):
            return False
        evidence[name].add(basename(test))
    return all(name in executed and (files is None or evidence[name].issuperset(files))
               for name, files in plan["filters"][suite].items())


def observed_failures(report, log, *, inventory=False):
    """Prefer identities with source evidence. Console names survive expired reports."""
    result = {}
    if report:
        for item in report.get("tests", []):
            if item.get("outcome") in ("failed", "unfinished") or item.get("failedIterations"):
                result[test_identity(item)] = item
    log = ANSI.sub("", log)
    for kind, identity in FINDINGS.findall(log):
        result.setdefault(identity, {"id": identity, "outcome": kind.lower()})
    if inventory:
        for identity in INVENTORY_FAILURE.findall(log):
            result.setdefault(identity, {"id": identity, "outcome": "failed", "inventory": True})
    return result


def recover_failure_sources(repo, candidate, plan, runs):
    """Resolve a console-only failure when its exact candidate has one matching declaration."""
    located = {}
    for run in runs:
        for identity, test in run["failures"].items():
            target, dot, name = identity.partition(".")
            root = plan.get("file_roots", {}).get(target)
            if not dot or not root or basename(test):
                continue
            suite, slash, function = name.rpartition("/")
            suite, function = suite.rsplit(".", 1)[-1], function.partition("(")[0]
            if not slash or not PARTS.fullmatch(suite) or not PARTS.fullmatch(function):
                continue
            if identity not in located:
                refs = subprocess.run(
                    ("git", "-C", str(repo), "grep", "--null", "-l", "-F", "-e", f"func {function}(",
                     candidate, "--", root), capture_output=True).stdout.split(b"\0")
                declarations = []
                for ref in refs:
                    path = ref.partition(b":")[2].decode("utf-8", "surrogateescape")
                    if not path.endswith(".swift"):
                        continue
                    blob = subprocess.run(("git", "-C", str(repo), "show", f"{candidate}:{path}"),
                                          capture_output=True).stdout
                    declaration = rb"\b(?:struct|class|enum|actor|extension)\s+" + suite.encode() + rb"\b"
                    if re.search(declaration, blob):
                        declarations.append(path)
                located[identity] = declarations[0] if len(declarations) == 1 else None
            if located[identity]:
                test["file"] = located[identity]


def incomplete_result(status, report, failures):
    if status not in (0, 1) or (status == 1 and not failures):
        return True
    return bool(report and any(
        not item.startswith(("FAILED ", "UNFINISHED ", "UNJUDGED "))
        and not re.fullmatch(r"[^:]+: swift test exited 1", item)
        for item in report.get("failures", [])))


def source_counts(package, sources):
    counts = defaultdict(int)
    roots = defaultdict(dict)
    try:
        records = {node["name"]: node for node in package.get("targets", [])}
        for name, node in records.items():
            roots[target_root(name, node)][name] = node
    except (AttributeError, KeyError, TypeError):
        records, roots = {}, {}
    for path, count in sources.items():
        file = PurePosixPath(path)
        parts = file.parts
        if len(parts) < 3 or parts[1] == "Platform" or any(part.lower() in COMPONENTS for part in parts):
            continue
        owners = {name: node for parent in file.parents for name, node in roots.get(parent, {}).items()}
        try:
            name = owning_target(owners, path) if records else parts[1]
        except (KeyError, TypeError, ValueError):
            name = None
        if name and (not records or records[name]["type"] == "test"):
            counts[name, parts[-1]] += count
    return counts


def measure(plan, runs, source_counts=None, fallback_wall=None):
    """Compare all attempts, and price the selected processes using an observed run per suite.

    runs is a list of {suite, job, seconds, report, failures, incomplete} dicts. A partial
    file selection pays for the whole observed process that contained it. If a process
    inventory expired, the estimate charges the whole affected suite.
    """
    inventory, findings, by_suite = {}, {}, {}
    for run in runs:
        suite, report = run["suite"], run.get("report")
        for identity, test in run["failures"].items():
            key = (identity, test.get("outcome"))
            finding = findings.setdefault(key, {**test, "jobs": []})
            if basename(test) and not basename(finding):
                finding["file"] = test.get("file") or basename(test)
            if run["job"] not in finding["jobs"]:
                finding["jobs"].append(run["job"])
        if suite not in TEST_SUITES:
            continue
        if report:
            for test in report["tests"]:
                identity = test_identity(test)
                if identity:
                    inventory[identity] = test
        if suite not in by_suite or (report and not by_suite[suite].get("report")):
            by_suite[suite] = run
    complete = all(by_suite.get(suite, {}).get("report") for suite in TEST_SUITES)
    if complete:
        total = len(inventory)
        selected = sum(includes(plan, test) is True for test in inventory.values())
        counts_basis = "observed Swift Testing identities"
    elif source_counts is not None:
        total = sum(source_counts.values())
        selected = (total if plan["scope"] == "everything" else sum(
            count for (target, file), count in source_counts.items()
            if target in plan["targets"] or file in plan["files"].get(target, ())))
        counts_basis = "Swift source @Test declarations"
    else:
        total, selected, counts_basis = None, None, "unknown"

    total_seconds = 0.0
    methods = {}
    for suite in plan["suites"]:
        run = by_suite.get(suite, {})
        wall = run.get("seconds")
        if wall is None:
            wall = (fallback_wall or {}).get(suite)
            if wall is None:
                total_seconds = None
                methods[suite] = "unknown"
                continue
            methods[suite] = "reference suite wall"
        else:
            methods[suite] = "observed suite wall"
        report = run.get("report")
        if plan["scope"] == "affected" and report:
            stream_names = {test["suite"] for test in report["tests"]
                            if includes(plan, test) is not False}
            retained = [stream.get("seconds") for stream in report.get("streams", [])
                        if stream.get("label") in stream_names]
            if stream_names and len(retained) == len(stream_names) and all(x is not None for x in retained):
                wall = min(wall, sum(retained) + 5.0)
                methods[suite] = "retained process envelope, capped at observed suite wall"
        if total_seconds is not None:
            total_seconds += wall
    misses, unresolved = [], []
    for (identity, _), test in sorted(findings.items()):
        if test.get("inventory") and identity not in inventory:
            matching = [record for key, record in inventory.items()
                        if key.rpartition("/")[2] == identity]
            if len(matching) == 1:
                test = {**test, "id": test_identity(matching[0]), "file": basename(matching[0])}
        if not basename(test) and identity in inventory:
            test = {**test, "file": basename(inventory[identity])}
        membership = includes(plan, test)
        entry = {"test": test_identity(test), "outcome": test.get("outcome"),
                 "file": basename(test), "jobs": test["jobs"]}
        if membership is False:
            misses.append(entry)
        elif membership is None:
            unresolved.append(entry)
    incomplete = sorted({run["suite"] for run in runs if run.get("incomplete")})
    absent = sorted(set(TEST_SUITES) - by_suite.keys())
    return {"selected": selected, "total": total, "counts_basis": counts_basis,
            "estimated_seconds": round(total_seconds, 2) if total_seconds is not None else None,
            "estimated_minutes": round(total_seconds / 60, 3) if total_seconds is not None else None,
            "estimate_basis": methods, "failures_seen": len(findings),
            "all_observed_failures_selected": False if misses else None if unresolved else True,
            "misses": misses, "unresolved_failures": unresolved, "incomplete_suites": incomplete,
            "missing_suites": absent, "verdict": "MISS" if misses else (
                "INCOMPLETE" if unresolved or incomplete or absent else "COVERED")}
