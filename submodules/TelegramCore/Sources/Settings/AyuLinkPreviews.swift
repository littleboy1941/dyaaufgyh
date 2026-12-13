import Foundation

func ayuLinkPreviewMirror(for sourceUrl: String) -> String? {
    guard let source = URLComponents(string: sourceUrl),
          source.scheme?.lowercased() == "https",
          let host = source.host?.lowercased(),
          source.user == nil, source.password == nil, source.port == nil else {
        return nil
    }

    let path = source.percentEncodedPath
    let mirrorHost: String
    let pattern: String
    switch host {
    case "x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com":
        mirrorHost = "fixupx.com"
        pattern = #"^/[A-Za-z0-9_]{1,15}/status/[0-9]{1,20}/?\z"#
    case "reddit.com", "www.reddit.com", "old.reddit.com":
        mirrorHost = "vxreddit.com"
        pattern = #"^/r/[A-Za-z0-9_]{2,21}/comments/[A-Za-z0-9]{1,16}(?:/[A-Za-z0-9_-]{1,256})?/?\z"#
    default:
        return nil
    }
    guard path.range(of: pattern, options: .regularExpression) != nil else {
        return nil
    }

    var mirror = URLComponents()
    mirror.scheme = "https"
    mirror.host = mirrorHost
    mirror.percentEncodedPath = path
    return mirror.string
}
