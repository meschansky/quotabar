import XCTest
@testable import LLMUsage

private final class FakeLoginItem: LoginItemControlling, @unchecked Sendable {
    var status: LoginItemStatus
    var registerError: (any Error)?
    var unregisterError: (any Error)?
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0

    init(status: LoginItemStatus = .notRegistered) { self.status = status }

    func register() throws {
        registerCount += 1
        if let registerError { throw registerError }
        status = .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if let unregisterError { throw unregisterError }
        status = .notRegistered
    }

    func currentStatus() -> LoginItemStatus { status }
}

private struct StubError: Error {}

@MainActor
final class LoginItemServiceTests: XCTestCase {

    private var settings: SettingsStore!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "loginitem-\(UUID().uuidString)"
        settings = SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
    }

    override func tearDown() async throws {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    func testEnablingRegistersAndRemembersThePreference() {
        let control = FakeLoginItem()
        let service = LoginItemService(control: control, settings: settings)

        service.setEnabled(true)
        XCTAssertEqual(control.registerCount, 1)
        XCTAssertEqual(service.status, .enabled)
        XCTAssertTrue(settings.launchAtLogin)
        XCTAssertNil(service.lastErrorMessage)
    }

    func testDisablingUnregisters() {
        let control = FakeLoginItem(status: .enabled)
        let service = LoginItemService(control: control, settings: settings)
        settings.launchAtLogin = true

        service.setEnabled(false)
        XCTAssertEqual(control.unregisterCount, 1)
        XCTAssertEqual(service.status, .notRegistered)
        XCTAssertFalse(settings.launchAtLogin)
    }

    /// A failed registration must not leave the UI claiming it worked.
    func testAFailedRegistrationLeavesThePreferenceAloneAndExplains() {
        let control = FakeLoginItem()
        control.registerError = StubError()
        let service = LoginItemService(control: control, settings: settings)

        service.setEnabled(true)
        XCTAssertFalse(settings.launchAtLogin)
        XCTAssertEqual(service.status, .notRegistered)
        XCTAssertNotNil(service.lastErrorMessage)
    }

    func testApprovalRequiredIsSurfacedRatherThanTreatedAsFailure() {
        let control = FakeLoginItem(status: .requiresApproval)
        let service = LoginItemService(control: control, settings: settings)
        XCTAssertTrue(service.requiresUserApproval)
        XCTAssertEqual(service.status, .requiresApproval)
    }

    func testStatusIsReadFromTheSystemRatherThanAssumed() {
        let control = FakeLoginItem(status: .notFound)
        let service = LoginItemService(control: control, settings: settings)
        XCTAssertEqual(service.status, .notFound)

        control.status = .enabled
        service.refreshStatus()
        XCTAssertEqual(service.status, .enabled)
    }

    func testASuccessfulRetryClearsTheEarlierError() {
        let control = FakeLoginItem()
        control.registerError = StubError()
        let service = LoginItemService(control: control, settings: settings)
        service.setEnabled(true)
        XCTAssertNotNil(service.lastErrorMessage)

        control.registerError = nil
        service.setEnabled(true)
        XCTAssertNil(service.lastErrorMessage)
        XCTAssertTrue(settings.launchAtLogin)
    }
}
