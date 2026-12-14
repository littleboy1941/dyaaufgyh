"""Verify Bazel actually ran the selected XCTest methods. No raw device logs."""
from pathlib import Path
import re
import sys


def expected_cases(package):
    """Follow the Tests/**/*.swift globs and the TelegramCore class filter."""
    cases = set()
    core = package == "submodules/TelegramCore"
    pattern = "Ayu*Tests.swift" if core else "*.swift"
    for path in (Path(package) / "Tests").rglob(pattern):
        source = path.read_text(encoding="utf-8")
        # Some files contain several XCTestCase subclasses.
        name = None
        for line in source.splitlines():
            cls = re.match(r"^(?:final )?class (\w+):\s*(?:XCTestCase|StateSyncTestCase)\b", line)
            if cls:
                name = cls[1]
            method = re.match(r"^    func (test\w+)\(\)", line)
            if method:
                if not name or (name, method[1]) in cases:
                    raise ValueError(f"Unresolved or duplicate test: {path} {method[1]}")
                cases.add((name, method[1]))
    if not cases:
        raise ValueError(f"No test cases found in {package}")
    if core and len(cases) < 130:
        raise ValueError(f"Only {len(cases)} TelegramCore tests found")
    return cases


def verify(targets, logs):
    failed = False
    for target in targets:
        pkg, name = target.removeprefix("//").split(":")
        path = logs / pkg / name / "test.log"
        if not path.is_file():
            print("Missing XCTest log:", target)
            failed = True
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        # XCTest prints '-[Module.Class testName]' or 'Class.testName()'.
        lines = [line for line in text.splitlines() if re.search(r"Test [Cc]ase .*\bpassed\b", line)]
        counts = re.findall(r"Executed (\d+) tests?, with 0 failures", text)
        print("Simulator XCTest", name, "passed case lines", len(lines), "largest passing suite",
              max(map(int, counts), default=0))
        actual = set()
        for line in lines:
            actual.update(re.findall(r"\b(\w+)[ ./](test\w+)\b", line))
        expected = expected_cases(pkg)
        missing = expected - actual
        print("Module checks:", name.removesuffix("Tests"), len(expected & actual), "of", len(expected), "passed")
        if missing:
            failed = True
            for case in sorted(missing)[:10]:
                print("Missing XCTest pass:", ".".join(case))
    return not failed


if __name__ == "__main__":
    if sys.argv[1:] == ["--classes"]:
        print(",".join(sorted({name for name, _ in expected_cases("submodules/TelegramCore")})))
    else:
        targets = Path("build-input/test-targets").read_text().splitlines()
        assert len(targets) == len(set(targets)) == 9 and "//submodules/TelegramCore:TelegramCoreTests" in targets
        sys.exit(0 if verify(targets, Path("bazel-testlogs")) else 1)
