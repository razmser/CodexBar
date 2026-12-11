#if os(macOS)
import Foundation
import Testing
@testable import CodexBarCore

struct TypeSafeRedirectTests {
    @Test(arguments: [302, 307], [false, true])
    func `selected cookies never reach same or cross origin redirect destinations`(
        status: Int, crossOrigin: Bool) async throws
    {
        let server = try LoopbackHTTPTestServer { port, request in
            let host = crossOrigin ? "localhost" : "127.0.0.1"
            let location = "http://\(host):\(port)/capture"
            let end = "Content-Length: 0\r\nConnection: close\r\n\r\n"
            return request.hasPrefix("GET /api/billing/overview ")
                ? "HTTP/1.1 \(status) Redirect\r\nLocation: \(location)\r\n" + end
                : "HTTP/1.1 200 OK\r\n" + end
        }
        let port = try await server.start()
        defer { server.stop() }
        let configuration = TypeSafeWebFetchStrategy.makeConfiguration()
        configuration.timeoutIntervalForRequest = 3
        let session = URLSession(configuration: configuration, delegate: TypeSafeRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = try URLRequest(url: #require(URL(string: "http://127.0.0.1:\(port)/api/billing/overview")))
        request.setValue("session=synthetic-billing-cookie", forHTTPHeaderField: "Cookie")
        let (_, response) = try await session.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == status)
        let requests = server.requests.value
        #expect(requests.count == 1)
        #expect(requests.first?.hasPrefix("GET /api/billing/overview ") == true)
        #expect(requests.first?.contains("session=synthetic-billing-cookie") == true)
    }
}
#endif
