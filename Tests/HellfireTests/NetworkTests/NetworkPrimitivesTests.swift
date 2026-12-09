//
//  NetworkPrimitivesTests.swift
//  HellfireTests
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Testing
@testable import Hellfire

@Suite("MultipartFormData")
struct MultipartFormDataTests {

    private func makeForm() throws -> MultipartFormData {
        let form = MultipartFormData(boundary: "b")
        form.append(Data("value".utf8), withName: "field")
        form.append(Data("{}".utf8), withName: "json", fileName: "a.json", mimeType: "application/json")
        let dog = try #require(Bundle.module.url(forResource: "Dog", withExtension: "jpeg"))
        form.append(dog, withName: "image")
        return form
    }

    @Test("Streaming to a file produces exactly the in-memory encoding")
    func streamedEqualsInMemory() throws {
        // Form parts are backed by single-use InputStreams, so each encoding needs its own form.
        let inMemory = try makeForm().encode()
        let file = try makeTemporaryDirectory().appending(component: "body.txt")
        try makeForm().writeEncodedData(to: file)
        #expect(try Data(contentsOf: file) == inMemory)
    }

    @Test("Content-Length counts boundaries and part headers (it previously counted only part bodies)")
    func contentLength() throws {
        let form = try makeForm()
        let encoded = try form.encode()
        #expect(form.encodedLength == UInt64(encoded.count))
        #expect(form.contentLength.value == "\(encoded.count)")
        #expect(MultipartFormData().encodedLength == 0)
    }

    @Test("Encoding follows RFC 7578 layout")
    func layout() throws {
        let form = MultipartFormData(boundary: "b")
        form.append(Data("v".utf8), withName: "n")
        let text = String(decoding: try form.encode(), as: UTF8.self)
        #expect(text == "--b\r\nContent-Disposition: form-data; name=\"n\"\r\n\r\nv\r\n--b--\r\n")
        #expect(form.contentType.value == "multipart/form-data; boundary=b")
    }

    @Test("A file part with no extension records an error that encoding throws")
    func invalidFile() throws {
        let form = MultipartFormData()
        form.append(URL(filePath: "/tmp/noextension"), withName: "f")
        #expect(throws: HellfireError.self) { _ = try form.encode() }
    }

    @Test("Writing over an existing file throws outputStreamFileAlreadyExists")
    func existingOutputFile() throws {
        let form = try makeForm()
        let file = try makeTemporaryDirectory().appending(component: "exists.txt")
        try Data().write(to: file)
        #expect(throws: HellfireError.self) { try form.writeEncodedData(to: file) }
    }
}

@Suite("HTTP primitives")
struct HTTPPrimitivesTests {

    @Test("HTTPMethod safety, idempotency and body semantics")
    func methods() {
        #expect(HTTPMethod.get.isSafe && HTTPMethod.get.isIdempotent && HTTPMethod.get.hasBody == false)
        #expect(HTTPMethod.post.isSafe == false && HTTPMethod.post.isIdempotent == false && HTTPMethod.post.hasBody)
        #expect(HTTPMethod.put.isIdempotent && HTTPMethod.put.hasBody)
        #expect(HTTPMethod.patch.urlRequestMethod == "PATCH")
    }

    @Test("HTTPCode.isOk accepts 2xx only (nil is treated as OK for legacy callers)", arguments: [
        (200, true), (204, true), (299, true), (199, false), (300, false), (404, false), (500, false),
    ])
    func isOk(code: Int, expected: Bool) {
        #expect(HTTPCode.isOk(code) == expected)
    }

    @Test("Header factories")
    func headers() {
        #expect(HTTPHeader.authorization(bearerToken: "t").value == "Bearer t")
        #expect(HTTPHeader.authorization(username: "u", password: "p").value == "Basic dTpw")
        #expect(HTTPHeader.contentLength(12).value == "12")
        #expect(HTTPHeader.defaultUserAgent.value.contains("Hellfire/\(Hellfire.version)"))
        #expect(HTTPHeader.defaultAcceptLanguage.name == "Accept-Language")
        #expect(HTTPHeader(name: "A", value: "1") == HTTPHeader(name: "A", value: "2"), "Headers compare by name")
    }

    @Test("Response headers are extracted from HTTPURLResponse")
    func headersFromResponse() {
        let response = HTTPURLResponse(url: URL(string: "https://e.com")!, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "x"])
        // HTTPURLResponse canonicalizes header names, so compare case-insensitively.
        #expect(HTTPHeader.headers(from: response).contains { $0.name.caseInsensitiveCompare("ETag") == .orderedSame && $0.value == "x" })
        #expect(HTTPHeader.headers(from: nil).isEmpty)
    }

    @Test("NetworkRequest builds a URLRequest with method, body, timeout and header precedence")
    func urlRequest() {
        let request = NetworkRequest(url: URL(string: "https://e.com/a")!,
                                     method: .post,
                                     timeoutInterval: 12,
                                     body: Data("b".utf8),
                                     headers: [HTTPHeader(name: "X", value: "request")])
        let urlRequest = request.urlRequest(defaultHeaders: [HTTPHeader(name: "X", value: "default"), HTTPHeader(name: "Y", value: "y")])
        #expect(urlRequest.httpMethod == "POST")
        #expect(urlRequest.httpBody == Data("b".utf8))
        #expect(urlRequest.timeoutInterval == 12)
        #expect(urlRequest.value(forHTTPHeaderField: "X") == "request")
        #expect(urlRequest.value(forHTTPHeaderField: "Y") == "y")
    }
}

@Suite("ServiceError")
struct ServiceErrorTests {

    @Test("Cancellation is detected for URLError, NSError and CancellationError")
    func cancellation() {
        let url = URL(string: "https://e.com")
        #expect(ServiceError(requestURL: url, error: URLError(.cancelled), statusCode: nil, responseBody: nil).isRequestCancelled)
        #expect(ServiceError(requestURL: url, error: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled), statusCode: nil, responseBody: nil).isRequestCancelled)
        #expect(ServiceError(requestURL: url, error: CancellationError(), statusCode: nil, responseBody: nil).isRequestCancelled)
        #expect(ServiceError(requestURL: url, error: URLError(.timedOut), statusCode: nil, responseBody: nil).isRequestCancelled == false)
    }

    @Test("A nil error becomes HellfireError.httpStatus")
    func httpStatusDefault() {
        let error = ServiceError(requestURL: nil, error: nil, statusCode: 418, responseBody: nil)
        guard case HellfireError.httpStatus(418)? = error.error as? HellfireError else {
            Issue.record("Expected httpStatus(418)")
            return
        }
    }

    @Test("debugDescription includes URL, status and body")
    func debugDescription() {
        let error = ServiceError(requestURL: URL(string: "https://e.com/x"), error: nil, statusCode: 500, responseBody: Data("boom".utf8))
        #expect(error.debugDescription.contains("https://e.com/x"))
        #expect(error.debugDescription.contains("500"))
        #expect(error.debugDescription.contains("boom"))
    }
}

@Suite("NetworkMonitor")
struct NetworkMonitorTests {

    @Test("pathUpdates yields an initial status and stops when cancelled")
    func initialStatus() async {
        let task = Task { () -> NetworkPathStatus? in
            for await status in NetworkMonitor.pathUpdates() {
                return status
            }
            return nil
        }
        let status = await task.value
        #expect(status != nil)
        if let status, status.isReachable == false {
            #expect(status.interface != .other)
        }
    }
}
