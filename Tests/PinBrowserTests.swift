import XCTest
import UniformTypeIdentifiers
@testable import AWIeffect

final class PinBrowserTests: XCTestCase {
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
