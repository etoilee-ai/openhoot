import Foundation
import OpenHootContracts
import OpenHootSupport
import XCTest

final class OfflineHTTP: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (@Sendable (URLRequest) throws -> (Int, Data))?
    nonisolated(unsafe) static var delay: (@Sendable (URLRequest) -> Double)?
    nonisolated(unsafe) static var headers: (@Sendable (URLRequest) -> [String: String])?
    nonisolated(unsafe) static var schedule: (@Sendable (URLRequest, DispatchWorkItem) -> Void)?
    private var pending: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.answer else { throw CoreFailure("No offline HTTP fixture") }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"].merging(
                    Self.headers?(request) ?? [:]
                ) {
                    _, value in value
                })!
            let delivery = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.client?.urlProtocol(
                    self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            }
            pending = delivery
            if let schedule = Self.schedule {
                schedule(request, delivery)
                return
            }
            DispatchQueue.global().asyncAfter(
                deadline: .now() + (Self.delay?(request) ?? 0), execute: delivery)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { pending?.cancel() }
}

final class ProviderCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var hosts: [String] = []
    func record(_ request: URLRequest) { record(request.url!.host!) }
    func record(_ entry: String) {
        lock.lock()
        defer { lock.unlock() }
        hosts.append(entry)
    }
    var snapshot: [String] {
        lock.lock()
        defer { lock.unlock() }
        return hosts
    }
}

func offlineRequestBody(_ request: URLRequest) throws -> Data {
    if let data = request.httpBody { return data }
    let stream = try XCTUnwrap(request.httpBodyStream)
    stream.open()
    defer { stream.close() }
    var body = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count == 0 { break }
        guard count > 0 else { throw CoreFailure("Cannot read offline request body") }
        body.append(contentsOf: buffer.prefix(count))
    }
    return body
}
