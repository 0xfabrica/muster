import Testing
@testable import MusterUI

@Test func panelUsesExtraRoomWithoutCrowdingTheConversation() {
    #expect(PanelLayout(available: 899, preferred: nil).width == 280)
    #expect(PanelLayout(available: 1429, preferred: nil).width == 320)
    #expect(PanelLayout(available: 1429, preferred: 295).width == 295)
    #expect(PanelLayout(available: 1429, preferred: 800).width == 520)
}

@Test func panelAlwaysLeavesRoomForTheComposerOrFloats() {
    for available in stride(from: 539.0, through: 1500, by: 1) {
        let layout = PanelLayout(available: available, preferred: 520)
        #expect(Theme.panelWidthRange.contains(layout.width))
        if layout.overlaysChat {
            #expect(available < Theme.chatMinimum + Theme.panelDivider + Theme.panelWidthRange.lowerBound)
        } else {
            #expect(available - layout.width - Theme.panelDivider >= Theme.chatMinimum)
        }
    }
}

@Test func resizingWhileAtTheEndFollowsRewrappedMessages() {
    let end = ConversationReach(width: 620, height: 2100, top: 1500, bottom: 2100)
    let narrower = ConversationReach(width: 520, height: 2300, top: 1500, bottom: 2100)
    #expect(narrower.shouldFollow(from: end, atBottom: true, opening: true))
    #expect(!narrower.shouldFollow(from: end, atBottom: false, opening: true))
    #expect(!narrower.shouldFollow(from: end, atBottom: false, opening: false))
}

@Test func expandingACardOrScrollingUpDoesNotForceTheEnd() {
    let end = ConversationReach(width: 620, height: 2100, top: 1500, bottom: 2100)
    let expanded = ConversationReach(width: 620, height: 2300, top: 1500, bottom: 2100)
    let earlier = ConversationReach(width: 620, height: 2100, top: 950, bottom: 1550)
    #expect(!expanded.shouldFollow(from: end, atBottom: true, opening: true))
    #expect(!earlier.shouldFollow(from: end, atBottom: true, opening: false))
    #expect(expanded.shouldFollow(from: end, atBottom: true, opening: false))
}
