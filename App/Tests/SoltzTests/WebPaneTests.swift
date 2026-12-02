// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
@testable import Soltz
import Testing

/// What a web pane's address field makes of what is typed (`WebPage.url(from:)`).
struct WebPaneTests {
    @Test func addresses() {
        func url(_ typed: String) -> String? { WebPage.url(from: typed)?.absoluteString }
        #expect(url("https://example.com/a?b=1") == "https://example.com/a?b=1")
        #expect(url("  example.com  ") == "https://example.com")
        #expect(url("example.com/path") == "https://example.com/path")
        // This Mac and the local network have no certificates: http.
        #expect(url("localhost:3000") == "http://localhost:3000")
        #expect(url("localhost:3000/api") == "http://localhost:3000/api")
        #expect(url("127.0.0.1:8080") == "http://127.0.0.1:8080")
        #expect(url("192.168.1.10") == "http://192.168.1.10")
        #expect(url("printer.local") == "http://printer.local")
        // Words are searched for; a word with a dot is taken for a name.
        #expect(url("swift concurrency") == "https://www.google.com/search?q=swift%20concurrency")
        #expect(url("hello") == "https://www.google.com/search?q=hello")
        #expect(url("1.2.3") == "https://1.2.3")
        #expect(url("") == nil)
        // A scheme that is not the web's is not loaded as typed.
        #expect(url("javascript:alert(1)")?.hasPrefix("https://www.google.com/search") == true)
    }
}
