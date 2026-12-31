import XCTest
@testable import OscSync

final class HostAddressTests: XCTestCase {
    func testGood() { for a in ["192.168.1.20", "192.168.1.20:8791", " 10.0.0.2 ", "my-pc.local", "my-pc", "PC_2.local:9000", "pc.tail1234.ts.net", "客厅.local"] { XCTAssertTrue(HostAddress.valid(a), a) } }
    func testBad() { for a in ["", " ", "192.168.1", "192.168.1.300", "1.2.3.4.5", "my pc", "http://x", "x:", "x:0", "x:99999", ":8791", "a..b", "-a", "fe80::1", "a/b"] { XCTAssertFalse(HostAddress.valid(a), a) } }
}
