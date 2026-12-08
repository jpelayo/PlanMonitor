import Foundation
import Testing
@testable import PlanMonitor

struct ServiceHTTPTests {
    func parse(_ text: String) -> ServiceHTTPParser.Result {
        ServiceHTTPParser.parse(Data(text.utf8))
    }

    @Test func aGetIsRead() {
        guard case .complete(let request) = parse("GET /v1/status?x=1 HTTP/1.1\r\nHost: a\r\nAuthorization: Bearer t\r\n\r\n") else {
            Issue.record("not complete"); return
        }
        #expect(request.method == "GET")
        #expect(request.path == "/v1/status")
        #expect(request.header("AUTHORIZATION") == "Bearer t")
    }

    @Test func aPostWaitsForItsWholeBody() {
        let head = "POST /mcp HTTP/1.1\r\nContent-Length: 10\r\n\r\n"
        #expect(parse(head + "12345") == .incomplete)
        guard case .complete(let request) = parse(head + "1234567890") else { Issue.record("not complete"); return }
        #expect(request.body == Data("1234567890".utf8))
    }

    @Test func unfinishedHeadersWait() {
        #expect(parse("GET / HTTP/1.1\r\nHost: a\r\n") == .incomplete)
    }

    @Test func oversizedHeadersAndBodiesAre413() {
        let huge = "GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: ServiceHTTPParser.maxHeaderBytes + 1)
        #expect(parse(huge) == .failure(status: 413, code: "headersTooLarge"))
        #expect(parse("POST /mcp HTTP/1.1\r\nContent-Length: 70000\r\n\r\n") == .failure(status: 413, code: "bodyTooLarge"))
    }

    @Test func ambiguousFramingIs400() {
        #expect(parse("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n") == .failure(status: 400, code: "transferEncoding"))
        #expect(parse("POST /mcp HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n") == .failure(status: 400, code: "contentLength"))
        #expect(parse("POST /mcp HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\n") == .failure(status: 400, code: "contentLength"))
        #expect(parse("POST /mcp HTTP/1.1\r\nContent-Length: -1\r\n\r\n") == .failure(status: 400, code: "contentLength"))
    }

    @Test func malformedRequestsAre400() {
        #expect(parse("GET / HTTP/2\r\n\r\n") == .failure(status: 400, code: "badVersion"))
        #expect(parse("GET /\r\n\r\n") == .failure(status: 400, code: "badRequest"))
        #expect(parse("GET / HTTP/1.1\r\nNoColon\r\n\r\n") == .failure(status: 400, code: "badRequest"))
        #expect(parse("GET / HTTP/1.1\r\nBad Name: x\r\n\r\n") == .failure(status: 400, code: "badRequest"))
        #expect(parse("GET http://x/ HTTP/1.1\r\n\r\n") == .failure(status: 400, code: "badRequest"))
    }

    @Test func responsesAlwaysClose() {
        let text = String(decoding: ServiceHTTPResponse.error(404, "notFound").serialized(), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        #expect(text.contains("Connection: close\r\n"))
        #expect(text.hasSuffix(#"{"error":"notFound"}"#))
    }

    @Test func headKeepsTheLengthAndDropsTheBody() {
        let text = String(decoding: ServiceHTTPResponse.error(404, "notFound").serialized(omitBody: true), as: UTF8.self)
        #expect(text.contains("Content-Length: 20\r\n"))
        #expect(text.hasSuffix("\r\n\r\n"))
    }
}
