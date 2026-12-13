import XCTest
import CFNetwork
@testable import PulseBar

final class NetworkProbeTests: XCTestCase {
    func testLookupFixture() throws {
        let data = Data(#"{"ip":"203.0.113.12","city":"Shanghai","region":"Shanghai","country":"CN","org":"AS64500 Sample Network"}"#.utf8)
        let value = try PublicIPInfo.parse(data)
        XCTAssertEqual(value.ip, "203.0.113.12")
        XCTAssertEqual(value.region?.components(separatedBy: " · ").last, "Shanghai")
        XCTAssertEqual(value.region?.components(separatedBy: " · ").count, 2)
        XCTAssertEqual(value.asn, "AS64500")
        XCTAssertEqual(value.isp, "Sample Network")
        let v6 = try PublicIPInfo.parse(Data(#"{"ip":"2001:db8::2","org":"AS64500"}"#.utf8))
        XCTAssertNil(v6.isp)
        XCTAssertNil(v6.region)
        XCTAssertEqual(v6.ip, "2001:db8::2")
        XCTAssertThrowsError(try PublicIPInfo.parse(Data(#"{"ip":"1.2.3.4\u0000bad"}"#.utf8)))
        XCTAssertThrowsError(try PublicIPInfo.parse(Data(#"{"ip":"malformed"}"#.utf8)))
        XCTAssertThrowsError(try PublicIPInfo.parse(Data(#"{"error":"limit"}"#.utf8)))
    }

    func testProbePolicyAndResponse() {
        let config = NetworkProbe.configuration(direct: true)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertEqual(config.connectionProxyDictionary?[kCFNetworkProxiesHTTPSEnable as String] as? Int, 0)
        XCTAssertNil(NetworkProbe.configuration(direct: false).connectionProxyDictionary)
        XCTAssertTrue(NetworkProbe.isSuccessPage(Data("<HTML><BODY>Success</BODY></HTML>".utf8)))
        XCTAssertFalse(NetworkProbe.isSuccessPage(Data("<HTML><BODY>Success, sign in now</BODY></HTML>".utf8)))
    }

    func testQualityUsesAdjacentSuccessfulPairsOnly() {
        var q = NetworkQuality()
        XCTAssertNil(q.failurePercent)
        XCTAssertNil(q.average)
        q.append(10)
        q.append(nil)
        q.append(40)
        XCTAssertNil(q.jitter)
        q.append(30)
        XCTAssertEqual(q.jitter, 10)
        XCTAssertEqual(q.failurePercent, 25)
        XCTAssertEqual(q.average, 80.0 / 3)
        q.append(.nan)
        XCTAssertNil(q.latest)
        for _ in 0..<60 { q.append(20) }
        XCTAssertEqual(q.samples.count, 60)
        XCTAssertEqual(q.failurePercent, 0)
        XCTAssertEqual(q.jitter, 0)
    }
}
