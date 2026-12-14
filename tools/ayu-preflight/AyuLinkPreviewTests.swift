import XCTest
@testable import TelegramCore

final class AyuLinkPreviewTests: XCTestCase {
    func testStatusMirrorsOnlyThePostPath() {
        for host in ["x.com", "www.x.com", "mobile.x.com", "Twitter.com", "www.twitter.com", "mobile.twitter.com"] {
            XCTAssertEqual(
                ayuLinkPreviewMirror(for: "https://\(host)/example_1/status/123?s=44#share"),
                "https://fixupx.com/example_1/status/123"
            )
        }
    }

    func testRedditMirrorsOnlyThePostPath() {
        for host in ["reddit.com", "www.reddit.com", "old.reddit.com"] {
            for path in ["/r/swift/comments/1aB", "/r/iOS/comments/abc12/sample_post-3/"] {
                XCTAssertEqual(
                    ayuLinkPreviewMirror(for: "https://\(host)\(path)?utm_source=example#share"),
                    "https://vxreddit.com\(path)"
                )
            }
        }
    }

    func testDoesNotRewriteUnrelatedOrAmbiguousLinks() {
        for link in [
            "http://x.com/a/status/1", "https://x.com.example.org/a/status/1",
            "https://example.org@x.com/a/status/1", "https://x.com:8443/a/status/1",
            "https://x.com/a/status/1/photos/1", "https://x.com/a/status/1%2F2",
            "https://x.com/a/status/1%0A", "https://x.com/a/status/not_a_number",
            "https://x.com/abcdefghijklmnop/status/1", "https://x.com/a/status/123456789012345678901",
            "https://reddit.com/r/swift", "https://reddit.com/r/swift/comments/abc/title/comment",
            "https://example.org/?redirect=https://x.com/a/status/1"
        ] {
            XCTAssertNil(ayuLinkPreviewMirror(for: link), link)
        }
    }
}
