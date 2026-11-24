"""The type-check pass of scripts/typecheck-tests.sh: every test target's function bodies type-checked against the
modules a build folder holds, with no code generation and no linking.

Usage: typecheck-tests.py --scratch-path DIR (--describe FILE | --sources TARGET=FOLDER) [--only T1,T2]... [--slots N]
                          [--flags-from-library] [--changed FILE] [--select-to FILE]

The compiler flags come from the build folder's newest build description that holds a test target's compile task (its
`task-store.msgpack`, the driver arguments the build service ran): every flag that makes an output (objects, the
module, dependency files, diagnostics files, the index, incremental state, symbol graphs, the Objective-C header) is
dropped, `-typecheck` and a batch count are added, and the template's own module name and folders are replaced by each
target's. SwiftPM keeps only its last four build descriptions, so after a run of `scripts/test.sh unit` (whose last
builds are lint's library build and the bridge program) none may hold a test target's compile task; then the flags are
a library's compile task from the newest description, without the library's `-DSWIFT_MODULE_RESOURCE_BUNDLE_UNAVAILABLE`.
Either is completed with every C module map SwiftPM generated in the folder, its header folder and the binary
frameworks' folder, since a compile task names only the C modules its own target reaches.
Library and test compile tasks differ in nothing else (2026-11-13), and `--flags-from-library` takes a library's even
when a test target's is kept, which is how the full pass was checked against them. The pass prints whose flags it took. The sources are what
`swift package describe` lists for each test target (the manifest's own exclusions applied), so a test file added
since that description was written is checked too; with `--sources TARGET=FOLDER` one target's sources are every
Swift file under FOLDER instead (the tooling test's planted breaks). A target with many files is split into parallel
batches; the targets run largest first within a budget of `--slots` compiler processes. Each target's compiler error
lines are printed as the compiler wrote them, without colour codes, and the pass exits 1 when any target fails.

With `--changed FILE` (changed paths relative to the package root, one per line) only the test targets `affected`
names are checked; with `--select-to FILE` the pass writes the names of the targets it would check to FILE, comma
separated, and checks nothing.

A target that passes leaves the digest of everything its check read in `<build folder>/typecheck-passed/<target>`
(`inputs_digest`): the command line, the compiler's and the SDK's identity, every source file's path and bytes, and the
bytes of every module the check can load (the .swiftmodule itself, not its comments or source locations), which are the modules of the target's dependencies and of every package
module its sources import, each with its own dependencies, the C targets' files, the generated module maps and the
binary frameworks' headers. A later run whose digest of a target is the same skips it and says so: the compiler would
read exactly the same bytes and give the same verdict. A body-only change of a library leaves that library's module
byte for byte as it was (measured 2026-11-16), so a target above it is not checked again; a change to anything a target
can see is. `--recheck` checks every selected target whatever the records say; targets given with `--sources` are never
skipped for a record.

`--except T1,T2` (repeatable) leaves out targets the caller compiled in full in the same round, on the same tree: a full
compile type-checks every body the pass would, so checking them again would only repeat it (measured 2026-11-17: 50 to
61% of the pass's processor time in three hand-in rounds). Each one left out is named with that reason.
"""
import argparse
import concurrent.futures
import contextlib
import hashlib
import json
import os
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import threading
import time

# Flags of the build's compile task that make an output, each with the number of values that follow it.
OUTPUT_FLAGS = {
    "-c": 0, "-incremental": 0, "-save-temps": 0, "-color-diagnostics": 0, "-emit-dependencies": 0, "-emit-module": 0,
    "-serialize-diagnostics": 0, "-emit-const-values": 0, "-experimental-emit-module-separately": 0,
    "-output-file-map": 1, "-emit-module-path": 1, "-dependency-scan-serialize-diagnostics-path": 1,
    "-const-gather-protocols-list": 1, "-index-store-path": 1, "-driver-batch-count": 1,
    "-emit-symbol-graph": 0, "-emit-symbol-graph-dir": 1, "-symbol-graph-minimum-access-level": 1,
    "-symbol-graph-skip-synthesized-members": 0, "-emit-extension-block-symbols": 0, "-emit-objc-header": 0,
    "-emit-objc-header-path": 1, "-DSWIFT_MODULE_RESOURCE_BUNDLE_UNAVAILABLE": 0,
}
# A target with at least this many files is split into `LARGE_BATCHES` parallel batches, one with at least
# `MEDIUM_FILES` into `MEDIUM_BATCHES`; any other runs as one batch.
LARGE_FILES, LARGE_BATCHES = 150, 8
MEDIUM_FILES, MEDIUM_BATCHES = 40, 3


def unpack(data, i):
    """One msgpack value of `data` at offset `i` and the offset after it."""
    b = data[i]
    if b <= 0x7F:
        return b, i + 1
    if b >= 0xE0:
        return b - 0x100, i + 1
    if 0x80 <= b <= 0x8F:
        return unpack_map(data, i + 1, b & 0x0F)
    if 0x90 <= b <= 0x9F:
        return unpack_array(data, i + 1, b & 0x0F)
    if 0xA0 <= b <= 0xBF:
        n = b & 0x1F
        return data[i + 1 : i + 1 + n].decode("utf-8", "replace"), i + 1 + n
    if b in (0xC0, 0xC2, 0xC3):
        return {0xC0: None, 0xC2: False, 0xC3: True}[b], i + 1
    sizes = {0xC4: 1, 0xC5: 2, 0xC6: 4, 0xD9: 1, 0xDA: 2, 0xDB: 4}
    if b in sizes:
        n = int.from_bytes(data[i + 1 : i + 1 + sizes[b]], "big")
        start = i + 1 + sizes[b]
        raw = data[start : start + n]
        return (raw.decode("utf-8", "replace") if b >= 0xD9 else bytes(raw)), start + n
    if b in (0xC7, 0xC8, 0xC9):
        size = {0xC7: 1, 0xC8: 2, 0xC9: 4}[b]
        n = int.from_bytes(data[i + 1 : i + 1 + size], "big")
        return None, i + 2 + size + n
    if b == 0xCA:
        return struct.unpack(">f", data[i + 1 : i + 5])[0], i + 5
    if b == 0xCB:
        return struct.unpack(">d", data[i + 1 : i + 9])[0], i + 9
    if 0xCC <= b <= 0xD3:
        size = 1 << ((b - 0xCC) % 4)
        return int.from_bytes(data[i + 1 : i + 1 + size], "big", signed=b >= 0xD0), i + 1 + size
    if 0xD4 <= b <= 0xD8:
        return None, i + 2 + (1 << (b - 0xD4))
    if b in (0xDC, 0xDD):
        size = 2 if b == 0xDC else 4
        return unpack_array(data, i + 1 + size, int.from_bytes(data[i + 1 : i + 1 + size], "big"))
    if b in (0xDE, 0xDF):
        size = 2 if b == 0xDE else 4
        return unpack_map(data, i + 1 + size, int.from_bytes(data[i + 1 : i + 1 + size], "big"))
    raise ValueError(f"unknown msgpack byte {b:#x} at {i}")


def unpack_array(data, i, n):
    out = []
    for _ in range(n):
        value, i = unpack(data, i)
        out.append(value)
    return out, i


def unpack_map(data, i, n):
    out = {}
    for _ in range(n):
        key, i = unpack(data, i)
        value, i = unpack(data, i)
        out[str(key)] = value
    return out, i


def string_arrays(value):
    """Every list of strings inside `value`."""
    stack = [value]
    while stack:
        item = stack.pop()
        if isinstance(item, list):
            if item and all(isinstance(x, str) for x in item):
                yield item
            stack.extend(item)
        elif isinstance(item, dict):
            stack.extend(item.values())


def compile_tasks(store):
    """Each Swift compile task of a build description's task store: module name to the driver arguments from `swiftc`."""
    data = open(store, "rb").read()
    i, values = 0, []
    while i < len(data):
        value, i = unpack(data, i)
        values.append(value)
    tasks = {}
    for array in string_arrays(values):
        if "-module-name" not in array or "-typecheck" in array:
            continue
        start = next((k for k, arg in enumerate(array) if arg.endswith("/swiftc")), None)
        if start is not None:
            tasks.setdefault(array[array.index("-module-name") + 1], array[start:])
    return tasks


def library_flags(libraries):
    """The library whose compile task the test targets' flags come from, and its arguments without the settings a test
    target has not: a library of the plain kind, as test targets are, not one compiled with main-actor default isolation
    or implicit imports (Package.swift's mainActorLibrary), whose flags change what test code means (2026-11-13:
    FabricUI's made a Swift Testing macro expansion main-actor isolated); among those the one with the most arguments.
    `libraries` maps module names to their driver arguments."""
    plain = [module for module in sorted(libraries) if not own_settings(libraries[module])] or sorted(libraries)
    library = max(plain, key=lambda module: (len(libraries[module]), module))
    return library, without_own_settings(libraries[library])


def own_settings(arguments):
    """Whether `arguments` carry settings a target can have that a test target has not: main-actor default isolation or
    an implicit import."""
    return "-default-isolation" in arguments or "-import-module" in arguments


def without_own_settings(arguments):
    """`arguments` without `-default-isolation VALUE` and `-Xfrontend -import-module -Xfrontend MODULE`."""
    out, k = [], 0
    while k < len(arguments):
        if arguments[k] == "-default-isolation":
            k += 2
            continue
        if arguments[k] == "-Xfrontend" and arguments[k + 1:k + 2] == ["-import-module"]:
            k += 4
            continue
        out.append(arguments[k])
        k += 1
    return out


def implicit_imports(package_root):
    """Each target's implicit imports, from Package.swift's `implicitImportsByTarget`. A test target's own are flags its
    check must carry and a template from another target's compile task has not (2026-11-23: FabricSearchTests imports
    FabricSearchEngine implicitly; checked with another target's flags, every file of it naming IndexToken or
    SearchTextColumns without its own import failed here while the real build passed)."""
    try:
        text = open(os.path.join(package_root, "Package.swift"), encoding="utf-8").read()
    except OSError:
        return {}
    # The dictionary literal from its `=` to its closing bracket, on one line or across several (develop writes one
    # entry per line since the UI test targets gained FabricComponents).
    start = re.search(r"^let implicitImportsByTarget\b[^=]*=\s*\[", text, re.MULTILINE)
    if not start:
        return {}
    depth, end = 1, start.end()
    while end < len(text) and depth:
        depth += {"[": 1, "]": -1}.get(text[end], 0)
        end += 1
    literal = text[start.end():end - 1]
    return {target: re.findall(r'"(\w+)"', modules)
            for target, modules in re.findall(r'"(\w+)"\s*:\s*\[([^\]]*)\]', literal)}


def completed(arguments, scratch):
    """`arguments` with every C module of the build folder added: the module map SwiftPM generated for each C target
    (`GeneratedModuleMaps/<C target>.modulemap`, the ones naming an umbrella header) and its header folder, and the
    folder of the package's binary frameworks. A compile task names only the C modules its own target reaches, so a
    test target or library whose task the flags come from may reach fewer than the test targets checked with them."""
    maps = os.path.join(scratch, "out", "Intermediates.noindex", "GeneratedModuleMaps")
    groups = []
    for name in sorted(os.listdir(maps)) if os.path.isdir(maps) else []:
        if not name.endswith(".modulemap"):
            continue
        header = re.search(r'umbrella header "([^"]+)"', open(os.path.join(maps, name)).read())
        if header:
            groups += [("-Xcc", f"-fmodule-map-file={os.path.join(maps, name)}"), ("-Xcc", f"-I{os.path.dirname(header.group(1))}")]
    frameworks = os.path.join(scratch, "out", "Products", "Debug", "PackageFrameworks")
    if os.path.isdir(frameworks):
        groups.append(("-F", frameworks))
    present = set(zip(arguments, arguments[1:]))
    out = list(arguments)
    for group in groups:
        if group not in present:
            out.extend(group)
    return out


def template_from(scratch, test_targets, from_library=False):
    """The driver arguments of a compile task to take every test target's flags from, that task's module name, and a
    line saying where they came from: a test target's task (one of `test_targets`, or a module the folder holds a test
    bundle of) in the newest build description that keeps one, else a library's in the newest description; either
    `completed` with every C module of the folder."""
    descriptions = os.path.join(scratch, "out", "Intermediates.noindex", "XCBuildData")
    folders = sorted(
        (os.path.join(descriptions, name) for name in os.listdir(descriptions) if name.endswith(".xcbuilddata")),
        key=os.path.getmtime, reverse=True) if os.path.isdir(descriptions) else []
    stores = [(os.path.basename(f), os.path.join(f, "task-store.msgpack")) for f in folders]
    stores = [(name, store, compile_tasks(store)) for name, store in stores if os.path.exists(store)]
    products = os.path.join(scratch, "out", "Products", "Debug")

    def is_test(module):
        return module in test_targets or os.path.isdir(os.path.join(products, f"{module}.xctest"))

    def is_library(module, arguments):
        return any(arg.startswith("@") and f"/{module}-t.build/" in arg for arg in arguments)

    if not from_library:
        for name, _, tasks in stores:
            test = next((module for module in sorted(tasks) if is_test(module)), None)
            if test:
                # Without the settings only that target has: each target checked gets its own back (command_for).
                return (completed(without_own_settings(tasks[test]), scratch), test,
                        f"test target {test}'s compile task in build description {name}")
    for name, _, tasks in stores:
        libraries = [module for module in sorted(tasks) if is_library(module, tasks[module])]
        if not libraries:
            continue
        library, arguments = library_flags({module: tasks[module] for module in libraries})
        arguments = [arg.replace(f"/{library}-t.build/", f"/{library}-p.build/") for arg in completed(arguments, scratch)]
        return arguments, library, (
            f"library {library}'s compile task in build description {name} (no kept description holds a test target's)"
            if not from_library else f"library {library}'s compile task in build description {name} (--flags-from-library)")
    raise SystemExit(
        f"typecheck-tests: no build description in {descriptions} holds a Swift compile task; build the package first "
        "(swift build --scratch-path ...)")


def command_for(template, template_name, target, filelist, batches, jobs, imports=()):
    """The type-check command of `target` over the files listed in `filelist`, from the template's arguments, with the
    target's own implicit imports (`imports`)."""
    out = []
    skip = 0
    for arg in template:
        if skip:
            skip -= 1
            continue
        if arg in OUTPUT_FLAGS:
            skip = OUTPUT_FLAGS[arg]
            continue
        if re.fullmatch(r"-j\d+", arg):
            continue
        if arg.startswith("@") and arg.endswith(".SwiftFileList"):
            out.append("@" + filelist)
            continue
        out.append(arg.replace(f"/{template_name}-p.build/", f"/{target}-p.build/"))
    module = out.index("-module-name")
    out[module + 1] = target
    own = [flag for name in imports for flag in ("-Xfrontend", "-import-module", "-Xfrontend", name)]
    return out + own + ["-typecheck", f"-j{jobs}", "-driver-batch-count", str(batches)]


def missing_modules(target, package, scratch):
    """The Swift modules `target` imports, directly or not, that the build folder holds no module of, each with whether
    it is a program's (whose module only a build of a test target that imports it makes)."""
    targets = {t["name"]: t for t in package["targets"]}
    products = os.path.join(scratch, "out", "Products", "Debug")
    seen, stack, missing = set(), list(targets[target].get("target_dependencies", [])), []
    while stack:
        name = stack.pop()
        if name in seen or name not in targets:
            continue
        seen.add(name)
        entry = targets[name]
        stack.extend(entry.get("target_dependencies", []))
        if entry.get("module_type") == "SwiftTarget" and not os.path.isdir(os.path.join(products, f"{entry['c99name']}.swiftmodule")):
            missing.append((entry["c99name"], entry["type"] == "executable"))
    return sorted(missing)


def sources_of(target, describe, overrides, scratch):
    """The Swift files of `target`: the folder its override names, or the description's sources and the files the
    build generated for it (resource accessors; the test entry point is the runner's, not the target's)."""
    if target in overrides:
        folder = overrides[target]
        return sorted(os.path.join(r, f) for r, _, fs in os.walk(folder) for f in fs if f.endswith(".swift"))
    entry = describe[target]
    files = [os.path.join(entry["path"], source) for source in entry["sources"]]
    derived = os.path.join(scratch, "out", "Intermediates.noindex", "Fabric.build", "Debug", f"{target}-p.build", "DerivedSources")
    if os.path.isdir(derived):
        files += sorted(
            os.path.join(derived, name) for name in os.listdir(derived) if name.endswith(".swift") and name != "test_entry_point.swift")
    return files


class Slots:
    """A budget of compiler processes shared by the targets running at once."""

    def __init__(self, total):
        self.free = total
        self.condition = threading.Condition()

    def take(self, n):
        with self.condition:
            self.condition.wait_for(lambda: self.free >= n)
            self.free -= n

    def give(self, n):
        with self.condition:
            self.free += n
            self.condition.notify_all()


def affected(package, changed):
    """The test targets a change can break and why: `None` (every test target) when the change touches the manifest or a
    Swift file outside every target, else the test targets that hold a changed file or depend, directly or not, on a
    target that does. `package` is `swift package describe`'s output, `changed` the changed paths relative to its root."""
    targets = {t["name"]: t for t in package["targets"]}
    folders = sorted(((t["path"].rstrip("/") + "/", name) for name, t in targets.items()), reverse=True)
    touched = set()
    for path in changed:
        if os.path.basename(path) in ("Package.swift", "Package.resolved") and "/" not in path:
            return None, f"{path} changed"
        owner = next((name for folder, name in folders if path.startswith(folder)), None)
        if owner:
            touched.add(owner)
        elif path.endswith(".swift") and path.split("/")[0] in ("Sources", "Tests"):
            return None, f"{path} lies in no target"

    def reaches(name, seen):
        for dependency in targets[name].get("target_dependencies", []):
            if dependency in targets and dependency not in seen:
                seen.add(dependency)
                reaches(dependency, seen)
        return seen

    tests = {name for name, t in targets.items() if t["type"] == "test" and ({name} | reaches(name, set())) & touched}
    return tests, "changed: " + (", ".join(sorted(touched)) or "no target")


IMPORT = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+"
                    r"(?:(?:typealias|struct|class|enum|protocol|let|var|func|actor)\s+)?(\w+)", re.M)


def digest_file(digest, path):
    """Adds `path` and its bytes to `digest`; a file that cannot be read adds its absence."""
    digest.update(b"\0file\0" + path.encode())
    try:
        with open(path, "rb") as handle:
            for block in iter(lambda: handle.read(1 << 20), b""):
                digest.update(block)
    except OSError:
        digest.update(b"\0missing")


def digest_tree(digest, folder, keep=lambda name: True):
    """Adds every file under `folder` that `keep` takes, in name order."""
    for root, dirs, files in sorted(os.walk(folder)):
        dirs.sort()
        for name in sorted(files):
            if keep(name):
                digest_file(digest, os.path.join(root, name))


def loadable_modules(target, package, files):
    """The package targets a check of `target` can load: its dependencies, the package modules its sources import, and
    each one's own dependencies, all the way down. The type-check searches the whole products folder, so a test file
    that imports a module its target does not depend on reads that module too."""
    targets = {t["name"]: t for t in package["targets"]}
    by_module = {t["c99name"]: t["name"] for t in package["targets"]}
    start = set(targets[target].get("target_dependencies", []))
    for path in files:
        try:
            text = open(path, encoding="utf-8", errors="replace").read()
        except OSError:
            continue
        start.update(by_module[name] for name in IMPORT.findall(text) if name in by_module)
    seen, stack = set(), sorted(start)
    while stack:
        name = stack.pop()
        if name in seen or name not in targets or name == target:
            continue
        seen.add(name)
        stack.extend(targets[name].get("target_dependencies", []))
    return sorted(seen)


def inputs_digest(target, command, files, package, scratch, root):
    """The digest of everything the check of `target` reads (see the header): equal digests, equal verdicts."""
    digest = hashlib.sha256(b"typecheck-tests inputs 1")
    # The command without the file list's temporary path and the parallelism, which change nothing the compiler decides.
    for arg in command:
        if arg.startswith("@") or re.fullmatch(r"-j\d+", arg):
            continue
        digest.update(b"\0arg\0" + arg.encode())
    compiler = os.path.realpath(command[0])
    for tool in (compiler, os.path.join(os.path.dirname(compiler), "swift-frontend")):
        info = os.stat(tool)
        digest.update(f"\0tool\0{tool}\0{info.st_size}\0{info.st_mtime_ns}".encode())
    if "-sdk" in command:
        digest_file(digest, os.path.join(command[command.index("-sdk") + 1], "SDKSettings.json"))
    for path in files:
        digest_file(digest, path)
    targets = {t["name"]: t for t in package["targets"]}
    products = os.path.join(scratch, "out", "Products", "Debug")
    maps = os.path.join(scratch, "out", "Intermediates.noindex", "GeneratedModuleMaps")
    swift_modules = {t["c99name"] for t in package["targets"] if t.get("module_type") == "SwiftTarget"}
    for name in loadable_modules(target, package, files):
        entry = targets[name]
        module = entry["c99name"]
        digest.update(b"\0module\0" + module.encode())
        if entry.get("module_type") == "SwiftTarget":
            # What the compiler loads of a module: the module itself (an interface, were one written). Its .swiftdoc,
            # .swiftsourceinfo and .abi.json hold comments, source locations and an ABI listing, which a line inserted
            # in a body shifts and no verdict reads.
            digest_tree(digest, os.path.join(products, f"{module}.swiftmodule"),
                        lambda n: n.endswith((".swiftmodule", ".swiftinterface")))
        elif entry.get("module_type") == "BinaryTarget":
            digest_tree(digest, os.path.join(root, entry["path"]),
                        lambda n: n.endswith((".h", ".modulemap", ".swiftinterface", ".swiftmodule", ".plist")))
        else:
            digest_tree(digest, os.path.join(root, entry["path"]))
        if os.path.isdir(maps):
            for map_name in sorted(os.listdir(maps)):
                if map_name in (f"{module}.modulemap", f"{module}-Swift.h"):
                    digest_file(digest, os.path.join(maps, map_name))
    # The module maps the build generated for C targets, which the flags name whatever the target reaches.
    if os.path.isdir(maps):
        for map_name in sorted(os.listdir(maps)):
            if map_name.endswith(".modulemap") and map_name[: -len(".modulemap")] not in swift_modules:
                digest_file(digest, os.path.join(maps, map_name))
    return digest.hexdigest()


# The work folder of a run is `typecheck-tests-<pid>-<random>` in the temporary folder: it holds the file lists the
# compiler reads, and it goes when the run ends, fails, raises or is stopped by a signal. A run killed without a chance
# to clean up (SIGKILL) leaves it behind, so each run first removes the folders of this prefix older than an hour whose
# owner is gone; a folder from before the owner was named (`typecheck-tests-<random>`) counts as one whose owner is gone
# (on 2026-11-23 the per-user temporary folder held 1,192 of them, about 5 GB).
WORK_PREFIX = "typecheck-tests-"
LEFTOVER_AGE = 3600


def work_owner(name):
    """The process id a work folder's name gives its owner, or None for a name without one."""
    match = re.fullmatch(re.escape(WORK_PREFIX) + r"(\d+)-.+", name)
    return int(match.group(1)) if match else None


def process_alive(pid):
    """Whether a process with id `pid` runs now (one of another user counts as running)."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def sweep_leftovers(parent, now=None):
    """Removes the work folders in `parent` older than `LEFTOVER_AGE` whose owner no longer runs; returns their names."""
    now = time.time() if now is None else now
    removed = []
    try:
        names = os.listdir(parent)
    except OSError:
        return removed
    for name in sorted(names):
        if not name.startswith(WORK_PREFIX):
            continue
        path = os.path.join(parent, name)
        try:
            info = os.lstat(path)
        except OSError:
            continue
        if not os.path.isdir(path) or os.path.islink(path) or now - info.st_mtime < LEFTOVER_AGE:
            continue
        owner = work_owner(name)
        if owner is not None and process_alive(owner):
            continue
        shutil.rmtree(path, ignore_errors=True)
        removed.append(name)
    return removed


def stop_on_signal(signum, frame):
    """Turns a stop signal into an exit, so the work folder is removed on the way out."""
    raise SystemExit(128 + signum)


@contextlib.contextmanager
def work_folder():
    """This run's work folder, after the leftovers of runs that are gone are swept; it is removed when the block ends,
    by a return, an exit, an exception or a stop signal (SIGTERM, SIGHUP, SIGINT become an exit while it is held).
    Call it on the main thread, which alone may set signal handlers."""
    stops = (signal.SIGTERM, signal.SIGHUP, signal.SIGINT)
    previous = {stop: signal.signal(stop, stop_on_signal) for stop in stops}
    path = None
    try:
        parent = tempfile.gettempdir()
        sweep_leftovers(parent)
        path = tempfile.mkdtemp(prefix=f"{WORK_PREFIX}{os.getpid()}-", dir=parent)
        yield path
    finally:
        if path is not None:
            shutil.rmtree(path, ignore_errors=True)
        for stop, handler in previous.items():
            signal.signal(stop, handler)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--scratch-path", required=True)
    parser.add_argument("--describe")
    parser.add_argument("--sources", action="append", default=[])
    parser.add_argument("--changed")
    parser.add_argument("--select-to")
    parser.add_argument("--only", action="append", default=[])
    parser.add_argument("--slots", type=int, default=12)
    parser.add_argument("--working-directory", default=os.getcwd())
    parser.add_argument("--flags-from-library", action="store_true")
    parser.add_argument("--recheck", action="store_true")
    parser.add_argument("--except", dest="except_", action="append", default=[])
    options = parser.parse_args()
    scratch = os.path.abspath(options.scratch_path)
    overrides = dict(item.split("=", 1) for item in options.sources)
    describe = {}
    package = None
    selected = None
    if options.describe:
        package = json.load(open(options.describe))
        if options.changed:
            changed = [line.strip() for line in open(options.changed) if line.strip()]
            selected, reason = affected(package, changed)
            count = sum(t["type"] == "test" for t in package["targets"])
            print(f"typecheck-tests: {len(changed)} changed files ({reason}); checking "
                  f"{count if selected is None else len(selected)} of {count} test targets", flush=True)
        describe = {t["name"]: t for t in package["targets"] if t["type"] == "test"}
        root = os.path.dirname(os.path.abspath(options.describe)) if "path" not in package else package["path"]
        for entry in describe.values():
            entry["path"] = os.path.join(root, entry["path"])
    targets = sorted(set(describe) | set(overrides))
    if selected is not None:
        targets = [t for t in targets if t in selected or t in overrides]
    for only in options.only:
        targets = [t for t in targets if t in only.split(",")]
    excepted = []
    if not options.select_to:
        names = {name for listed in options.except_ for name in listed.split(",") if name}
        excepted = [t for t in targets if t in names]
        targets = [t for t in targets if t not in names]
        for target in excepted:
            print(f"typecheck-tests: {target}: not checked here: the caller compiled it in full in this round (--except)", flush=True)
    if options.select_to:
        with open(options.select_to, "w") as handle:
            handle.write(",".join(targets))
        sys.exit(0)
    if not targets and excepted:
        print(f"typecheck-tests: 0 test targets checked; {len(excepted)} compiled in full by the caller (--except): {', '.join(excepted)}", flush=True)
        sys.exit(0)
    if not targets:
        raise SystemExit("typecheck-tests: no test target to check")
    template, template_name, origin = template_from(scratch, set(targets) | set(describe), options.flags_from_library)
    print(f"typecheck-tests: compiler flags from {origin}", flush=True)
    with work_folder() as work:
        plans = []
        unbuilt = []
        reused = []
        digests = {}
        records = os.path.join(scratch, "typecheck-passed")
        package_root = package.get("path", os.getcwd()) if package else os.getcwd()
        imports = implicit_imports(package_root)
        for target in list(targets):
            missing = missing_modules(target, package, scratch) if package and target not in overrides else []
            if missing:
                names = ", ".join(name + (" (a program: its module comes only from a test build)" if program else "") for name, program in missing)
                print(f"typecheck-tests: {target}: not checked: {scratch} holds no module of {names}; "
                      f"scripts/typecheck-tests.sh --scratch-path {scratch} without --no-build builds it "
                      f"(or: swift build --target {target} --scratch-path {scratch})", flush=True)
                unbuilt.append(target)
                targets.remove(target)
        for target in targets:
            files = sources_of(target, describe, overrides, scratch)
            filelist = os.path.join(work, f"{target}.SwiftFileList")
            with open(filelist, "w") as handle:
                handle.write("\n".join(files) + "\n")
            batches = LARGE_BATCHES if len(files) >= LARGE_FILES else MEDIUM_BATCHES if len(files) >= MEDIUM_FILES else 1
            jobs = min(batches, options.slots)
            command = command_for(template, template_name, target, filelist, batches, jobs, imports.get(target, ()))
            if package and target not in overrides:
                digests[target] = inputs_digest(target, command, files, package, scratch, package_root)
                try:
                    recorded = open(os.path.join(records, target)).read().strip()
                except OSError:
                    recorded = ""
                if not options.recheck and recorded == digests[target]:
                    print(f"typecheck-tests: {target}: {len(files)} files, the same inputs as its last passing check in this "
                          f"folder (sources, flags, compiler, SDK and every module it can load), not checked again", flush=True)
                    reused.append(target)
                    continue
            plans.append((len(files), target, command, jobs))
        plans.sort(reverse=True)
        slots = Slots(options.slots)
        if not plans and unbuilt:
            print(f"typecheck-tests: no test target checked, {len(unbuilt)} not built: {', '.join(unbuilt)}", flush=True)
            sys.exit(1)

        def run(plan):
            count, target, command, jobs = plan
            try:
                os.remove(os.path.join(records, target))
            except OSError:
                pass
            slots.take(jobs)
            start = time.time()
            try:
                # wait4 gives the processor time of the driver and every compiler process it waited for.
                process = subprocess.Popen(
                    command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=options.working_directory)
                output = process.stdout.read().decode("utf-8", "replace")
                process.stdout.close()
                _, status, usage = os.wait4(process.pid, 0)
                process.returncode = code = os.waitstatus_to_exitcode(status)
            finally:
                slots.give(jobs)
            plain = re.sub(r"\x1b\[[0-9;]*m", "", output)
            errors = [line for line in plain.splitlines() if re.search(r":\d+:\d+: error: ", line)]
            if code != 0 and not errors:
                errors = [line for line in plain.splitlines() if "error" in line][:20] or [plain.strip()[-2000:]]
            return target, count, time.time() - start, usage.ru_utime + usage.ru_stime, code, errors

        start = time.time()
        failed = list(unbuilt)
        total = 0.0
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, len(plans))) as pool:
            for target, count, seconds, processor, code, errors in pool.map(run, plans):
                print(f"typecheck-tests: {target}: {count} files, {seconds:.1f} s, {processor:.0f} processor-s, "
                      f"{'failed' if code else 'ok'}", flush=True)
                for line in errors:
                    print(line, flush=True)
                total += processor
                if code:
                    failed.append(target)
                elif target in digests:
                    os.makedirs(records, exist_ok=True)
                    with open(os.path.join(records, target), "w") as handle:
                        handle.write(digests[target] + "\n")
        print(f"typecheck-tests: {len(plans)} test targets checked in {time.time() - start:.0f} s, {total:.0f} processor-s, "
              f"{len(failed)} failed{': ' + ', '.join(failed) if failed else ''}"
              + (f"; {len(reused)} not checked again, their inputs unchanged since they passed: {', '.join(reused)}" if reused else "")
              + (f"; {len(excepted)} compiled in full by the caller (--except): {', '.join(excepted)}" if excepted else ""),
              flush=True)
        sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
