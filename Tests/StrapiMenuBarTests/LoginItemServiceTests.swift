import Testing
@testable import StrapiMenuBarCore

/// `LoginItemService` wraps `SMAppService.mainApp`. The test process is not a
/// bundled `.app`, so it lands on the unavailable path — which is exactly the
/// contract worth pinning: no bundle → `isAvailable == false`, `isEnabled`
/// starts false, and toggling / refreshing are inert no-ops (never touching the
/// real system login-item registry). The registered-app behaviour needs a signed
/// bundle and can't be unit-tested here.
@Suite("LoginItemService")
@MainActor
struct LoginItemServiceTests {

    @Test("Unbundled (test) process reports unavailable and disabled")
    func defaultsUnavailable() {
        let svc = LoginItemService()
        #expect(svc.isAvailable == false)
        #expect(svc.isEnabled == false)
    }

    @Test("Toggling is a no-op when unavailable")
    func toggleNoOpWhenUnavailable() {
        let svc = LoginItemService()
        svc.isEnabled = true // must not crash or register anything
        // apply() bails on !isAvailable and leaves the value as set; the point is
        // it doesn't touch SMAppService.
        #expect(svc.isAvailable == false)
    }

    @Test("refresh is a no-op when unavailable")
    func refreshNoOpWhenUnavailable() {
        let svc = LoginItemService()
        svc.refresh() // must not crash
        #expect(svc.isEnabled == false)
    }
}
