"""Verify Bazel actually ran the selected XCTest methods. No raw device logs."""
from pathlib import Path
import re
import sys


def expected_core():
    cases = set()
    for path in Path("submodules/TelegramCore/Tests").rglob("Ayu*Tests.swift"):
        source = path.read_text(encoding="utf-8")
        name, = re.findall(r"^final class (Ayu\w+Tests):", source, re.M)
        cases.update((name, method) for method in re.findall(r"^    func (test\w+)\(\)", source, re.M))
    if len(cases) < 130:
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
        if name != "TelegramCoreTests":
            continue
        actual = set()
        for line in lines:
            actual.update(re.findall(r"\b(Ayu\w+Tests)[ ./](test\w+)\b", line))
        expected = expected_core()
        missing = expected - actual
        print("Module checks: TelegramCore", len(expected & actual), "of", len(expected), "passed")
        if missing:
            failed = True
            for case in sorted(missing)[:10]:
                print("Missing XCTest pass:", ".".join(case))
    return not failed


if __name__ == "__main__":
    if sys.argv[1:] == ["--classes"]:
        print(",".join(sorted({name for name, _ in expected_core()})))
    else:
        targets = Path("build-input/test-targets").read_text().splitlines()
        assert len(targets) == 9 and "//submodules/TelegramCore:TelegramCoreTests" in targets
        sys.exit(0 if verify(targets, Path("bazel-testlogs")) else 1)
