"""Stage a local-only Swift package for the two Room codecs and their XCTests.

The codecs are copied verbatim. The support modules use production declarations
without unrelated storage, network, media and UI APIs. Fail on marker drift.
"""
import json
from pathlib import Path
import re
import shutil
import sys

here = Path(__file__).resolve().parent
modules = here.parents[2] / "submodules"
sources = modules / "TelegramCore/Sources"
settings = sources / "Settings"
sync = sources / "SyncCore"
tests = modules / "TelegramCore/Tests"
sql = modules / "sqlcipher"
root = Path(sys.argv[1]).resolve()
simulator = sys.argv[2:] == ["--simulator"]
postbox = root / "Sources/Postbox"
core = root / "Sources/TelegramCore"
suite = root / "Tests/ArchiveTests"
db = root / "Sources/sqlcipher"
for path in (postbox, core, suite / "Fixtures", db / "include"):
    path.mkdir(parents=True)


def load(path):
    return path.read_text(encoding="utf-8")


def write(path, text):
    with path.open("w", encoding="utf-8", newline="\n") as handle:
        handle.write(text)


def span(text, start, end):
    left = text.index(start)
    return text[left:text.index(end, left + len(start))].rstrip() + "\n"


def block(text, start, indent=""):
    return span(text, start, "\n" + indent + "}") + indent + "}\n"


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError("Expected one occurrence of " + old)
    return text.replace(old, new)


def ids(name):
    text = load(modules / ("Postbox/Sources/" + name + ".swift"))
    part = block(text, "public struct " + name + "Id:")
    if name == "Peer":
        return (part[:part.index("    public static func encodeArrayToBuffer")]
                + block(part, "\n    public var description:", "    ")
                + block(part, "    public static func <(lhs: PeerId,", "    ") + "}\n")
    fields = part[:part.index("    public init(_ buffer:")]
    return (replace_once(fields, "PostboxCoding, ", "")
            + block(part, "    public static func <(lhs: " + name + "Id,", "    ") + "}\n")


write(postbox / "Identifiers.swift", "import Foundation\n" +
      "".join(ids(name) for name in ("Peer", "Message", "Media")))

# Keep the original IDs and raw values. Only Engine*.Id is needed by these rows.
support = "import Foundation\nimport Postbox\n"
for path, name in (("Messages/Media", "Media"), ("Messages/Message", "Message"), ("Peers/Peer", "Peer")):
    text = load(sources / ("TelegramEngine/" + path + ".swift"))
    alias = next(line for line in text.splitlines() if line.startswith("    public typealias Id = "))
    support += "public enum Engine" + name + " {\n" + alias + "\n}\n"
namespaces = load(sync / "SyncCore_Namespaces.swift")
support += "public struct Namespaces {\n"
for name in ("Message", "Peer"):
    support += block(namespaces, "    public struct " + name + " {", "    ")
support += "}\n"
reaction = load(sync / "SyncCore_ReactionsMessageAttribute.swift")
support += replace_once(span(reaction, "public struct MessageReaction:", "        public init(from decoder:"),
                        "Equatable, PostboxCoding, Codable", "Equatable, Codable").replace(
                            "Hashable, Comparable, Codable, PostboxCoding", "Hashable, Codable")
support += "    }\n" + span(reaction, "    public var value: Reaction", "    public init(decoder:") + "}\n"
if not simulator:
    support += block(load(settings / "AyuMessageFilters.swift"), "public enum AyuFilterMessageType:")
archive = load(settings / "AyuDeletedMessageArchive.swift")
support += span(archive, "public struct AyuArchivedFile:", "    // Enumerating old 4033 rows") + "}\n"
support += span(archive, "struct AyuArchivedSearchMetadata:", "    init(_ message: EngineMessage)") + "}\n"
support += span(archive, "public struct AyuDeletedMessageArchiveEntry:", "    public var hasAttachment:") + "}\n"
support += span(archive, "let ayuDeletedTextArchiveTextLimit =", "\nlet ayuDeletedPhotoDataLimit")
support += block(archive, "public enum AyuDeletedMessageArchiveExchangeError:")
support += "public struct AyuDeletedMessageArchiveImport {\n" + span(
    archive, "    public static let maximumFileSize =", "\n") + "}\n"
edits = load(settings / "AyuEditHistory.swift")
support += span(edits, "public struct AyuArchivedPhotoPreview:", "    init?(message:") + "}\n"
support += block(edits, "public struct AyuArchivedEditPhoto:")
support += block(edits, "public struct AyuEditHistoryEntry:")
write(core / "Support.swift", support)
for name in ("AyuAndroidMessageArchive", "AyuAndroidRoomExport"):
    shutil.copyfile(settings / (name + ".swift"), core / (name + ".swift"))
    shutil.copyfile(tests / (name + "Tests.swift"), suite / (name + "Tests.swift"))
fixture = "AyuAndroidExportFixtureTests.swift"
test = replace_once(load(tests / fixture), "Bundle(for: AyuAndroidExportFixtureTests.self)", "Bundle.module")
# Save only the synthetic single-chat output of the isolated XCTest for Android.
anchor = "            XCTAssertEqual(output[63], version.rawValue)"
write(suite / fixture, replace_once(test, anchor, anchor + r'''
            if let folder = ProcessInfo.processInfo.environment["AYU_TEST_OUTPUT"] {
                let file = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("room\(version.rawValue).sqlite")
                try output.write(to: file, options: .withoutOverwriting)
            }'''))
for version in (32, 34, 35, 39):
    shutil.copy(tests / "AyuRoomFixtures" / f"ayu-room{version}.sqlite", suite / "Fixtures")
shutil.copy(here / "WALTests.swift", suite)

# Build the same amalgamation with the same SQLCipher definitions as Bazel.
shutil.copy(sql / "Sources/sqlite3.c", db)
shutil.copy(sql / "PublicHeaders/sqlcipher/sqlite3.h", db / "include")
write(db / "include/module.modulemap", 'module sqlcipher { header "sqlite3.h" export * }\n')
flags = re.findall(r'^\s*"(-[DW][^"]+)",', load(sql / "BUILD"), re.M)
if "-DSQLITE_HAS_CODEC=1" not in flags or "-DSQLCIPHER_CRYPTO_CC=1" not in flags:
    raise ValueError("Check sqlcipher/BUILD before testing")
manifest = """// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "RoomArchiveCheck",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "sqlcipher", cSettings: [.unsafeFlags(%s)],
                linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("Security")]),
        .target(name: "Postbox"),
        .target(name: "TelegramCore", dependencies: ["Postbox", "sqlcipher"]),
        .testTarget(name: "ArchiveTests", dependencies: ["TelegramCore", "Postbox", "sqlcipher"],
                    resources: [.process("Fixtures")])
    ]
)
""" % json.dumps(flags)
if simulator:
    extras = ["SettingsUI", "ChatTextInputPanelNode", "NewsFeedSupport", "ChatListV2Model"]
    models = ["TelegramCore", *extras]
    deps = [*models, "Postbox", "sqlcipher"]
    manifest = manifest[:manifest.index("let package")] + f'''let package = Package(
    name: "AyuPreflight",
    platforms: [.iOS(.v15)],
    products: [.library(name: "AyuPreflight", targets: {json.dumps(models)})],
    targets: [
        .target(name: "sqlcipher", cSettings: [.unsafeFlags({json.dumps(flags)})],
                linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("Security")]),
        .target(name: "AyuRegex", linkerSettings: [.linkedLibrary("icucore")]),
        .target(name: "Postbox"),
        .target(name: "TelegramCore", dependencies: ["Postbox", "sqlcipher", "AyuRegex"]),
        .target(name: "SettingsUI", dependencies: ["TelegramCore"]),
        .target(name: "ChatTextInputPanelNode"),
        .target(name: "NewsFeedSupport"),
        .target(name: "ChatListV2Model"),
        .testTarget(name: "AyuPreflightTests", dependencies: {json.dumps(deps)},
                    path: "Tests", resources: [.process("ArchiveTests/Fixtures")])
    ]
)
'''
write(root / "Package.swift", manifest)
