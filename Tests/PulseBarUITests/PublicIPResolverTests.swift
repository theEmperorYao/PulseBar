import XCTest
@testable import PulseBar

final class PublicIPResolverTests: XCTestCase {
    func testProviderFormats() throws {
        let who = try PublicIPInfo.parse(Data(#"{"ip":"192.0.2.1","success":true,"country_code":"JP","city":"Tokyo","connection":{"asn":64500,"isp":"Example ISP"}}"#.utf8), from: .ipwho)
        XCTAssertEqual(who.asn, "AS64500")
        XCTAssertEqual(who.isp, "Example ISP")
        XCTAssertTrue(who.region?.contains("Tokyo") == true)
        let api = try PublicIPInfo.parse(Data(#"{"ip":"192.0.2.2","asn":"AS64501","org":"Example Org"}"#.utf8), from: .ipapi)
        XCTAssertEqual(api.asn, "AS64501")
        XCTAssertEqual(api.isp, "Example Org")
        let basic = try PublicIPInfo.parse(Data(#"{"ip":"2001:db8::1"}"#.utf8), from: .ipify)
        XCTAssertNil(basic.isp)
        XCTAssertNil(basic.region)
        XCTAssertThrowsError(try PublicIPInfo.parse(Data(#"{"ip":"192.0.2.1","success":false}"#.utf8), from: .ipwho))
        XCTAssertThrowsError(try PublicIPInfo.parse(Data(#"{"ip":"192.0.2.1","error":true}"#.utf8), from: .ipapi))
    }

    func testRetryAfterSecondsDateAndFallback() {
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(IPLimit(retryAfter: "120", now: now).until.timeIntervalSince1970, 120)
        XCTAssertEqual(IPLimit(retryAfter: "Thu, 01 Jan 1970 00:05:00 GMT", now: now).until.timeIntervalSince1970, 300)
        XCTAssertEqual(IPLimit(retryAfter: nil, now: now).until.timeIntervalSince1970, 1800)
    }

    @MainActor func testCooldownCacheAndPathIsolation() async throws {
        var time = Date()
        var calls: [IPProvider] = []
        let resolver = PublicIPResolver(now: { time }, fetch: { provider, direct in
            calls.append(provider)
            if !direct && calls.count == 1 { throw IPLimit(retryAfter: "120", now: time) }
            return PublicIPInfo(ip: direct ? "192.0.2.1" : "192.0.2.2", region: nil, isp: nil, asn: nil)
        })
        let model = NetworkPanelModel(resolver: resolver)
        await model.lookup(compare: false)
        XCTAssertEqual(model.system?.provider, .ipwho)
        XCTAssertTrue(model.rateNotice(compare: false)?.contains("IPinfo") == true)
        await model.lookup(compare: true)
        XCTAssertEqual(calls, [.ipinfo, .ipwho, .ipinfo])
        XCTAssertEqual(model.direct?.ip, "192.0.2.1")
        time.addTimeInterval(61)
        await model.lookup(compare: false)
        XCTAssertEqual(calls.last, .ipwho)
        model.clear()
        await model.lookup(compare: false)
        XCTAssertEqual(calls.count, 5)
        XCTAssertEqual(calls.last, .ipwho)
        time.addTimeInterval(61)
        await model.lookup(compare: false)
        XCTAssertEqual(calls.last, .ipinfo)
        XCTAssertNil(model.rateNotice(compare: false))
    }

    @MainActor func testLastResortAndFailedRefresh() async {
        var time = Date()
        var calls: [IPProvider] = []
        let resolver = PublicIPResolver(now: { time }, fetch: { provider, _ in
            calls.append(provider)
            if provider == .ipify && calls.count == 4 {
                return PublicIPInfo(ip: "192.0.2.3", region: nil, isp: nil, asn: nil)
            }
            throw URLError(.badServerResponse)
        })
        let model = NetworkPanelModel(resolver: resolver)
        await model.lookup(compare: false)
        XCTAssertEqual(calls, IPProvider.allCases)
        XCTAssertEqual(model.system?.provider, .ipify)
        let date = model.checked
        time.addTimeInterval(62)
        await model.lookup(compare: false)
        XCTAssertEqual(model.system?.ip, "192.0.2.3")
        XCTAssertEqual(model.checked, date)
        XCTAssertNotNil(model.message)
        model.update(route: "new", settings: NetworkSettings())
        XCTAssertNil(model.system)
    }

    @MainActor func testCancellationStopsFallback() async {
        var count = 0
        let resolver = PublicIPResolver(fetch: { _, _ in
            count += 1
            throw CancellationError()
        })
        _ = try? await resolver.lookup(direct: false)
        XCTAssertEqual(count, 1)
    }
}
