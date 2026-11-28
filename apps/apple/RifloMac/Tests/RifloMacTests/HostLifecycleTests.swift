import XCTest
@testable import RifloCore

final class HostLifecycleTests: XCTestCase {
    func testHostShutdownIsIdempotent() throws {
        // xctest keychain erişiminde securityd'de takılabilir; bu test yalnızca lifecycle'ı ölçer
        setenv("RIFLO_IDENTITY_MEMORY", "1", 1)
        let host = try RifloHostHandle()
        host.shutdown()
        host.shutdown()
    }
}
