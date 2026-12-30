import AppKit
import MusterCore
import Testing
@testable import MusterUI

/// Uses real AppKit events, without posting any to the Mac. That AppKit drops what a local monitor
/// turns into `nil` is its documented behavior; which window a tagged event lands in depends on the
/// window server, so it is not tested here.
@Suite("Drive's own input never works on Muster")
struct DriveSelfInputGuardTests {
    private func events() throws -> [CGEvent] {
        let source = CGEventSource(stateID: .hidSystemState)
        let mouse = try [(CGEventType.leftMouseDown, CGMouseButton.left), (.leftMouseUp, .left), (.leftMouseDragged, .left), (.rightMouseDown, .right)].map {
            try #require(CGEvent(mouseEventSource: source, mouseType: $0.0, mouseCursorPosition: .zero, mouseButton: $0.1))
        }
        let keys = try [true, false].map { try #require(CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: $0)) }
        return mouse + keys
    }

    @Test func driveEventsAreDroppedAndThePersonsAreKept() throws {
        for event in try events() {
            let person = try #require(NSEvent(cgEvent: event))
            #expect(DriveSelfInputGuard.personOnly(person) === person)

            event.setIntegerValueField(.eventSourceUserData, value: DriveSyntheticEventTag.musterMagic)
            let drive = try #require(NSEvent(cgEvent: event))
            #expect(DriveSelfInputGuard.personOnly(drive) == nil)
        }
    }
}
