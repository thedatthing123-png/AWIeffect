import XCTest
import WebKit
import UniformTypeIdentifiers
@testable import AWIeffect

final class PinBrowserTests: XCTestCase {
    func testPinDetailRecognitionAndSecureGoogleHandoff() {
        XCTAssertEqual(PinDestination.pinID(URL(string: "https://www.pinterest.com/pin/321/?x=9")), "321")
        XCTAssertEqual(PinDestination.pinID(URL(string: "https://uk.pinterest.com/pin/water-colour--1234567/")), "1234567")
        for text in ["https://pinterest.com/pin/1/edit", "https://pin.it/abc", "https://pinterest.com/search/pins/?q=sunset",
                     "https://badpinterest.com/pin/55", "https://i.pinimg.com/pin/55", "https://www.pinterest.com/pin/no-id/"] {
            XCTAssertNil(PinDestination.pinID(URL(string: text)))
        }
        XCTAssertTrue(PinDestination.googleLogin(URL(string: "https://accounts.google.com/o/oauth2/v2/auth?test=1")))
        for text in ["https://accounts.google.com.example.org", "http://accounts.google.com", "https://accounts.google.com:8443",
                     "https://accounts.google.com/gsi/button", "https://accounts.google.com@another.example"] {
            XCTAssertFalse(PinDestination.googleLogin(URL(string: text)))
        }
    }

    func testOpenPinRejectsStaleMetadataAndUnrelatedImages() throws {
        let link = "https://www.pinterest.com/pin/67/"
        let still = "https://i.pinimg.com/736x/abc.jpg"
        var fields = ["page": link, "shared": link, "cover": still]
        XCTAssertEqual(try PinDestination.selectedMedia(fields, pin: "67").absoluteString, still)
        fields["primary"] = "https://i.pinimg.com/originals/abc.gif"
        XCTAssertEqual(try PinDestination.selectedMedia(fields, pin: "67").pathExtension, "gif")
        XCTAssertThrowsError(try PinDestination.selectedMedia(fields, pin: "87"))
        fields["canonical"] = "https://www.pinterest.com/pin/87/"
        XCTAssertThrowsError(try PinDestination.selectedMedia(fields, pin: "67"))
        XCTAssertThrowsError(try PinDestination.selectedMedia(["page": link, "cover": still], pin: "67"))
        for bad in ["https://i.pinimg.com.evil.test/pin.jpg", "https://i.pinimg.com/playlist.m3u8",
                    "https://somewhere.example/test.jpg", "file:///tmp/file.png", "https://www.pinterest.com/pin/67/"] {
            XCTAssertFalse(PinDestination.asset(URL(string: bad)))
        }
    }

    func testVideoCannotSilentlyBecomeAPoster() throws {
        let link = "https://www.pinterest.com/pin/67/"
        var f = ["page": link, "shared": link, "video": "yes", "cover": "https://i.pinimg.com/736x/cover.jpg"]
        XCTAssertThrowsError(try PinDestination.selectedMedia(f, pin: "67"))
        f["file"] = "https://v.pinimg.com/file/ok.mp4"
        XCTAssertEqual(try PinDestination.selectedMedia(f, pin: "67").pathExtension, "mp4")
    }

    @MainActor func testWebKitReadsOnlySelectedPinAndIgnoresRecommendations() async throws {
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 375, height: 600))
        let link = "https://www.pinterest.com/pin/67/"
        let selected = "https://i.pinimg.com/736x/photo.jpg"
        let html = """
        <meta property="og:url" content="\(link)"><meta property="og:image" content="\(selected)">
        <main><a download href="https://i.pinimg.com/blocked/recommendation.jpg">Another Pin</a></main>
        """
        page.loadHTMLString(html, baseURL: URL(string: link))
        for _ in 0..<150 {
            if !page.isLoading && page.url != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let raw = try await page.callAsyncJavaScript(PinDestination.detailScript, arguments: [:], in: nil, contentWorld: .defaultClient)
        let fields = try XCTUnwrap(raw as? [String: String])
        XCTAssertEqual(try PinDestination.selectedMedia(fields, pin: "67").absoluteString, selected)
        XCTAssertEqual(fields["file"], "")
    }

    @MainActor func testAccountShareActionOnlyForPinPages() throws {
        let pin = try XCTUnwrap(URL(string: "https://www.pinterest.com/pin/431/"))
        let action = PinTimelineActivity(url: pin) { _ in }
        XCTAssertEqual(action.activityTitle, "Add to timeline")
        XCTAssertTrue(action.canPerform(withActivityItems: [pin]))
        let login = PinTimelineActivity(url: PinDestination.login) { _ in XCTFail("Login URL must never enter the timeline") }
        XCTAssertFalse(login.canPerform(withActivityItems: []))
    }

    func testSearchKeepsTextInsideOneParameter() throws {
        XCTAssertEqual(PinDestination.search("   "),PinDestination.home)
        for prompt in ["ink + gold", "A&B / + | #light", "雨 • animation", "a?next=https://other.example"] {
            let url = PinDestination.search(prompt)
            let values = try XCTUnwrap(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems)
            XCTAssertEqual(values,[URLQueryItem(name:"q",value:prompt)])
            XCTAssertEqual(url.host,"www.pinterest.com")
            XCTAssertEqual(url.pathComponents,["/","search","pins"])
            XCTAssertFalse(url.absoluteString.contains("+"))
        }
    }
    func testSearchAndPinLinksHaveDistinctDestinations() {
        let link = "https://www.pinterest.com/pin/123/"
        XCTAssertEqual(PinDestination.searchOrPin(link).absoluteString, link)
        XCTAssertEqual(PinDestination.searchOrPin("https://pin.it/example").host, "pin.it")
        XCTAssertEqual(PinDestination.searchOrPin("https://unrelated.example/pin/123"), PinDestination.search("https://unrelated.example/pin/123"))
        XCTAssertEqual(PinDestination.searchOrPin("ink and gold"), PinDestination.search("ink and gold"))
    }

    func testDirectPinMovieRequiresRealCDNFileAndRejectsStreams() throws {
        let link = "https://www.pinterest.com/pin/123/"
        var fields = ["page":link, "canonical":link, "video":"yes", "player":"https://v.pinimg.com/test.mp4?size=720"]
        XCTAssertEqual(try PinDestination.selectedMedia(fields, pin: "123").pathExtension, "mp4")
        fields["player"] = "blob:https://www.pinterest.com/stream"
        fields["published"] = "https://v.pinimg.com/master.m3u8"
        XCTAssertThrowsError(try PinDestination.selectedMedia(fields, pin: "123"))
        fields["published"] = "https://v.pinimg.com/test.mov"
        XCTAssertEqual(try PinDestination.selectedMedia(fields, pin: "123").pathExtension, "mov")
        fields["canonical"] = "https://www.pinterest.com/pin/999/"
        XCTAssertThrowsError(try PinDestination.selectedMedia(fields, pin: "123"))
    }

    func testAnimationBeatsLinkAndPreviewOnPasteAndDrop() {
        let gif = PinDestination.preferredMedia(in: [[.url], [.png, .movie, .gif]])
        XCTAssertEqual(gif?.0, 1)
        XCTAssertEqual(gif?.1, .gif)
        XCTAssertEqual(PinDestination.preferredMedia(in: [[.jpeg], [.mpeg4Movie]])?.1, .mpeg4Movie)
        XCTAssertNil(PinDestination.preferredMedia(in: [[.url, .plainText], [.html]]))
    }

    func testDownloadUsesSuggestedMediaNameOnlyForGenericResponses() throws {
        let url = try XCTUnwrap(URL(string: "https://i.pinimg.com/upload/3"))
        let binary = URLResponse(url: url, mimeType: "application/octet-stream", expectedContentLength: 10, textEncodingName: nil)
        XCTAssertEqual(PinDestination.downloadType(binary, name: "clip.gif"), .gif)
        XCTAssertEqual(PinDestination.downloadType(binary, name: "movie.mp4"), .mpeg4Movie)
        XCTAssertEqual(PinDestination.downloadType(binary, name: "download"), .data)
        let page = URLResponse(url: url, mimeType: "text/html", expectedContentLength: 20, textEncodingName: nil)
        XCTAssertNil(PinDestination.downloadType(page, name: "movie.gif"))
    }

    func testFirstPartyDestinationsAndTypes() {
        for s in ["https://pinterest.com","https://www.pinterest.com/pin/45/","https://i.pinimg.com/example","https://pin.it/test"] {
            XCTAssertTrue(PinDestination.site(URL(string:s)))
        }
        for s in ["http://pinterest.com","https://pinterest.com.fakesite.example","https://fakepinterest.com","https://test@pinterest.com","https://pinterest.com:1234","file:///tmp/test.jpg","javascript:void(0)"] {
            XCTAssertFalse(PinDestination.site(URL(string:s)))
        }
        XCTAssertFalse(PinDestination.supports(.html))
        XCTAssertFalse(PinDestination.supports(.url))
        XCTAssertTrue(PinDestination.supports(.jpeg))
        XCTAssertTrue(PinDestination.supports(.mpeg4Movie))
    }
}
