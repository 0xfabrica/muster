import Foundation
import MusterCore
import Testing

@Suite("Reading a tool call's arguments for a card")
struct ArgumentPreviewTests {
    @Test func anEventReadsAsOne() throws {
        let json = #"{"title":"Lunch with Lucía","start":"2026-11-05T13:00","end":"2026-11-05T14:30","location":"Málaga"}"#
        let event = try #require(EventPreview(json: json, timeZone: TimeZone(identifier: "Europe/Madrid")!))
        #expect(event.title == "Lunch with Lucía")
        #expect(event.location == "Málaga")
        #expect(!event.isAllDay)
        #expect(event.end?.timeIntervalSince(event.start) == TimeInterval(90 * 60))
    }

    @Test func aDayAloneIsAllDayAndGoogleNamesWorkToo() throws {
        let event = try #require(EventPreview(json: #"{"summary":"Offsite","start":"2026-12-10"}"#, timeZone: .gmt))
        #expect(event.title == "Offsite")
        #expect(event.isAllDay)
    }

    @Test func otherCallsBecomeReadableFields() {
        let fields = ArgumentFields.parse(#"{"due_date":"tomorrow","title":"Call the cleaner","priority":2,"tags":["home","flats"]}"#)
        #expect(fields?.map(\.label) == ["Title", "Due date", "Priority", "Tags"])
        #expect(fields?.first { $0.label == "Tags" }?.value == "home, flats")
        #expect(EventPreview(json: #"{"title":"No date"}"#) == nil)
        #expect(ArgumentFields.parse("not json") == nil)
    }
}
