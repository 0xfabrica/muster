import Foundation

extension AppState {
    /// A believable crew for screenshots and design work. Never written to the user's state.
    public static func demo(now: Date = .now) -> AppState {
        let providers = ProviderConfig.presets()
        let xai = providers[0]
        let anthropic = providers[1]
        let openAI = providers[2]
        let deepSeek = providers[3]

        func at(_ daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
            let calendar = Calendar.autoupdatingCurrent
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
        }

        // Connectors the crew already added, built from the catalog so names and fields match it.
        let github = ConnectorCatalog.templates.first { $0.id == "github" }!.makeConnector()
        let notion = ConnectorCatalog.templates.first { $0.id == "notion" }!.makeConnector()
        let files = ConnectorCatalog.templates.first { $0.id == "filesystem" }!.makeConnector()

        var lead = Agent(
            name: "Lead", role: "Runs the crew", providerID: anthropic.id, model: "claude-opus-5-5",
            symbol: "sparkles", tint: .sage, look: .bloom,
            connectors: [AgentConnector(connectorID: notion.id)]
        )
        // Checks in on its own every hour; the last check-in was twenty minutes ago.
        lead.heartbeat = Heartbeat(everyMinutes: 60, lastBeat: now.addingTimeInterval(-20 * 60))
        let rentals = Agent(
            name: "Rentals", role: "Guests, hosts and bookings", providerID: xai.id, model: xai.defaultModel,
            symbol: "house", tint: .amber, trustsWeb: true,
            connectors: [AgentConnector(connectorID: files.id, allowsReadOnly: true)]
        )
        let fleet = Agent(
            name: "Fleet", role: "The trucking SaaS", providerID: openAI.id, model: "gpt-5",
            symbol: "truck.box", tint: .sky,
            connectors: [AgentConnector(connectorID: github.id)]
        )
        let markets = Agent(
            name: "Markets", role: "Stocks and the weekly memo", providerID: deepSeek.id, model: deepSeek.defaultModel,
            symbol: "chart.line.uptrend.xyaxis", tint: .iris
        )
        let crypto = Agent(
            name: "Crypto", role: "Wallets, alerts, no trades", providerID: xai.id, model: "grok-4-fast",
            symbol: "bitcoinsign.circle", tint: .coral
        )
        let inbox = Agent(
            name: "Inbox", role: "Email and invoices", providerID: anthropic.id, model: anthropic.defaultModel,
            symbol: "envelope", tint: .rose
        )

        let fleetAnswer = """
        Two: Transportes Ruiz, the card on file expired; Logística Sur, the bank rejected the SEPA \
        mandate. Drafts asking both to update their payment details are ready.
        """

        let brief = Routine(
            agentID: lead.id, title: "Morning brief",
            instructions: "Go round the crew and tell Marta what needs her today, in three lines at most.",
            schedule: .daily(hour: 8, weekdays: Schedule.workdays),
            nextRun: Schedule.daily(hour: 8, weekdays: Schedule.workdays).next(after: now), lastRun: at(1, 8, 0),
            aloud: true
        )
        var memo = Routine(
            agentID: markets.id, title: "Weekly memo",
            instructions: "Write the weekly markets memo from Friday's close and save it to memos/.",
            schedule: .daily(hour: 18, weekdays: [6]),
            nextRun: Schedule.daily(hour: 18, weekdays: [6]).next(after: now)
        )
        memo.dryRun = true
        var sweep = Routine(
            agentID: inbox.id, title: "Inbox sweep",
            instructions: "Sort new email, draft replies, and flag anything urgent.",
            schedule: .every(hours: 2), nextRun: now.addingTimeInterval(40 * 60), lastRun: at(0, 16, 50)
        )
        sweep.lastRunQuiet = true

        var cleanerPick = ChatMessage(role: .assistant, content: """
            Lucía is the pick: she covers both flats, charges 4 € less per turnover than the current one, \
            and can start Thursday.
            """, createdAt: at(1, 20, 31), reactions: [Reaction(emoji: "❤️")])
        cleanerPick.pinned = true
        let leadChat: [ChatMessage] = [
            ChatMessage(role: .user, content: brief.instructions, createdAt: at(1, 8, 0), routineID: brief.id),
            ChatMessage(role: .assistant, content: """
            ✓ **Rentals** → 4 check-ins confirmed · door codes sent
            ✓ **Fleet** → Tuesday's failed invoices retried · 2 still bouncing
            ✓ **Markets** → weekly memo drafted · waiting on Friday's close

            two things need you: the Fleet pricing call at 16:00, and a yes or no on the Málaga flat's new cleaner.
            """, createdAt: at(1, 8, 3)),
            ChatMessage(role: .user, content: "take the cleaner, i'll do the call", createdAt: at(1, 20, 30)),
            cleanerPick,
            ChatMessage(
                role: .user, content: "book her", createdAt: at(0, 9, 14),
                reactions: [Reaction(emoji: "👍", author: lead.id)],
                replyTo: Quote(messageID: cleanerPick.id, author: lead.name, text: cleanerPick.content)
            ),
            ChatMessage(role: .assistant, content: """
            ✓ **Cleaner** → Lucía confirmed · Thursday 11:00
            ✓ **Calendar** → turnovers moved for both flats
            ✓ **Guests** → arrival notes updated
            """, createdAt: at(0, 9, 15)),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 9, 15), activity: Activity(
                kind: .remember, subject: "Lucía cleans both Málaga flats, Thursdays at 11:00", status: .done
            )),
            ChatMessage(role: .assistant, content: "done. you're clear until the 16:00 call.", createdAt: at(0, 9, 15)),
            ChatMessage(role: .user, content: "before the call: which Fleet invoices are still stuck?", createdAt: at(0, 15, 40)),
            ChatMessage(role: .assistant, content: "Asking Fleet.", createdAt: at(0, 15, 40)),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 15, 40), handoff: Handoff(
                teammateID: fleet.id,
                request: "Which of Tuesday's failed invoices are still bouncing, and what is blocking each one?",
                reply: fleetAnswer
            )),
            ChatMessage(role: .assistant, content: """
            Two are stuck: **Transportes Ruiz** (card expired) and **Logística Sur** (their bank rejected \
            the mandate). Fleet has a draft ready for each; say the word and they go out.
            """, createdAt: at(0, 15, 41)),
            ChatMessage(role: .user, content: "one more: find Lucía's contract in Notion", createdAt: at(0, 15, 42)),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 15, 42), activity: Activity(
                kind: .list, subject: "contracts", status: .done
            )),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 15, 42), activity: Activity(
                kind: .search, subject: "Lucía", status: .done
            )),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 15, 42), activity: Activity(
                kind: .read, subject: "contracts/cleaning-2025.md", status: .done
            )),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 15, 42), activity: Activity(
                kind: .read, subject: "contracts/cleaning-2026.md", status: .done
            )),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 15, 42), activity: Activity(
                kind: .connector, subject: "search", status: .done,
                output: "One page: \"Cleaning contract — Lucía\" in the Málaga flats database, signed 12 October.",
                app: "Notion",
                arguments: #"{"query": "Lucía cleaning contract", "filter": {"property": "Status", "value": "Signed"}}"#
            )),
            ChatMessage(role: .assistant, content: """
            found it: the October contract, both flats, 4 € less per turnover. it's linked in the \
            flats database.
            """, createdAt: at(0, 15, 43)),
            ChatMessage(role: .user, content: "get everyone ready for Monday", createdAt: at(0, 18, 10),
                        reactions: [Reaction(emoji: "👍", author: lead.id), Reaction(emoji: "👍", author: fleet.id)]),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 18, 10), handoff: Handoff(
                teammateID: rentals.id,
                request: "Monday: who checks in at the Málaga flats, and is cleaning booked for each?",
                reply: "3 check-ins. Lucía cleans both flats at 11:00; Villa Olivar has no cleaner yet."
            )),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 18, 10), handoff: Handoff(
                teammateID: fleet.id,
                request: "Any invoices still failing, and are the reminders drafted?",
                reply: "Logística Sur still bounces. Reminder drafted, waiting for Marta."
            )),
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 18, 10), handoff: Handoff(
                teammateID: markets.id,
                request: "Is the weekly memo ready for Monday 9:00?",
                reply: "Drafted. It waits for Friday's close, which is in."
            )),
            // The Lead's plan for the Monday job, still in flight: one step done, one running, two
            // ahead, so the card shows every status.
            ChatMessage(role: .assistant, content: "", createdAt: at(0, 18, 11), plan: Plan(items: [
                Plan.Item(text: "Ask the crew about Monday", status: .completed),
                Plan.Item(text: "Find a cleaner for Villa Olivar", status: .inProgress),
                Plan.Item(text: "Send Logística Sur's reminder once Marta says yes", status: .pending),
                Plan.Item(text: "Write the Monday brief", status: .pending),
            ])),
            ChatMessage(role: .assistant, content: """
            The crew is set for Monday:

            - @Rentals has 3 check-ins; Lucía covers the flats, Villa Olivar still needs a cleaner.
            - @Fleet drafted the reminder for Logística Sur, the one invoice still bouncing.
            - @Markets has the weekly memo ready for 9:00.

            Left for you: a cleaner for Villa Olivar, and a yes on Fleet's reminder.
            """, createdAt: at(0, 18, 11)),
        ]

        func line(_ text: String, _ daysAgo: Int, _ hour: Int, _ minute: Int) -> [ChatMessage] {
            [ChatMessage(role: .assistant, content: text, createdAt: at(daysAgo, hour, minute))]
        }

        let offsite = Room(name: "Offsite", memberIDs: [lead.id, rentals.id, fleet.id, markets.id], messages: [
            ChatMessage(role: .user, content: """
            plan the team offsite in Málaga: 12 people, second week of December, 4k all in
            """, createdAt: at(0, 17, 2)),
            ChatMessage(role: .assistant, content: """
            On it. @Rentals find somewhere for 12 near the coast, 3 nights. @Fleet we need the airport \
            run both ways.
            """, createdAt: at(0, 17, 2), author: lead.id),
            ChatMessage(role: .assistant, content: """
            Two free that week:
            ✓ **Villa Olivar**, Churriana · sleeps 14 · 2,600 € for 3 nights
            ✓ **Casa Lomas**, Mijas · sleeps 12 · 2,150 €, but 25 min from the beach
            """, createdAt: at(0, 17, 3), author: rentals.id),
            ChatMessage(role: .assistant, content: """
            A 16-seat minibus from AGP with Transportes Ruiz: 180 € each way. They're paid up again, \
            so I can book it today.
            """, createdAt: at(0, 17, 3), author: fleet.id),
            ChatMessage(role: .assistant, content: """
            Villa Olivar plus the minibus comes to 2,960 €, leaving about 1,000 € for food. \
            Casa Lomas saves 450 € but costs the beach. Marta, which one?
            """, createdAt: at(0, 17, 4), author: lead.id),
        ])

        // A week of answers, counted the way providers report them, for the usage page.
        var usage = UsageLedger()
        let week: [(Agent, UsageKind, Int, Int, Int)] = [
            (lead, .chat, 9, 41_000, 3_200), (lead, .handoff, 4, 18_000, 1_100), (rentals, .chat, 6, 22_000, 1_900),
            (fleet, .chat, 7, 35_000, 2_600), (fleet, .room, 3, 9_000, 700), (markets, .routine, 5, 14_000, 2_100),
            (inbox, .chat, 4, 12_000, 1_400), (crypto, .routine, 7, 6_000, 500),
        ]
        for (agent, kind, answers, input, output) in week {
            for day in 0..<7 {
                for answer in 0..<max(1, answers - day) {
                    let wobble = 1 + Double((answer * 7 + day * 3) % 9) / 20
                    let count = TokenUsage(
                        input: Int(Double(input / answers) * wobble), output: Int(Double(output / answers) * wobble),
                        cached: Int(Double(input / answers) * wobble * 0.55), reasoning: agent.id == lead.id ? 180 : 0
                    )
                    let makeup = PromptMakeup(instructions: 1_100, tools: kind == .room ? 0 : 2_300,
                                              conversation: 1_400 + answer * 300, toolResults: kind == .chat ? 900 : 200)
                    usage.add(count, makeup: makeup, agentID: agent.id, providerID: agent.providerID, model: agent.model,
                              kind: kind, at: at(day, 10 + answer % 8, 0))
                }
            }
        }

        // Rentals' earlier work, so its panel's Work has a week and more behind it.
        var occupancy = ChatMessage(role: .assistant, content: "", createdAt: at(3, 9, 15))
        occupancy.table = DataTable(title: "Occupancy, next two weeks", columns: ["Place", "Nights", "Free"],
                                    rows: [["Villa Olivar", "11", "3"], ["Flats", "9", "5"]])
        var briefing = ChatMessage(role: .assistant, content: "", createdAt: at(12, 8, 30))
        briefing.voiceNote = VoiceNote(text: "Two arrivals before noon, the flats are ready and the pool man comes at four.")
        let rentalsEarlier = [
            ChatMessage(role: .user, content: "how full are we the next two weeks?", createdAt: at(3, 9, 14)), occupancy,
            ChatMessage(role: .user, content: "tell me the day out loud", createdAt: at(12, 8, 29)), briefing,
        ].sorted { $0.createdAt < $1.createdAt }
        return AppState(
            providers: providers,
            agents: [lead, rentals, fleet, markets, crypto, inbox],
            conversations: [
                Conversation(agentID: lead.id, messages: leadChat),
                Conversation(agentID: rentals.id, messages: rentalsEarlier + line("4 check-ins today, all codes sent.", 0, 8, 40) + [
                    ChatMessage(role: .user, content: "what's Villa Olivar's cleaning fee? keep a note", createdAt: at(0, 17, 20)),
                    ChatMessage(role: .assistant, content: "", createdAt: at(0, 17, 20), activity: Activity(
                        kind: .web, subject: "https://villaolivar.es/en/rates", reason: "The fee is on their rates page.",
                        status: .done, output: "Rates 2026 · Low season 820 €/night · Cleaning fee 120 € per stay · Deposit 500 €"
                    )),
                    ChatMessage(role: .assistant, content: "", createdAt: at(0, 17, 21), activity: Activity(
                        kind: .write, subject: "notes/villa-olivar.md", status: .done, output: "Saved 412 bytes."
                    )),
                    ChatMessage(role: .assistant, content: """
                    **120 €** per stay, plus a 500 € deposit they return after checkout. It's in \
                    notes/villa-olivar.md with the rates.
                    """, createdAt: at(0, 17, 21)),
                ]),
                Conversation(agentID: fleet.id, messages: line("Tuesday's failed invoices retried. 2 still bouncing.", 0, 7, 55) + [
                    ChatMessage(
                        role: .user,
                        content: "Which of Tuesday's failed invoices are still bouncing, and what is blocking each one?",
                        createdAt: at(0, 15, 40),
                        author: lead.id
                    ),
                    ChatMessage(role: .assistant, content: fleetAnswer, createdAt: at(0, 15, 40)),
                    ChatMessage(role: .user, content: "make the retry back off: 3 tries, 2 s apart", createdAt: at(0, 16, 30)),
                    ChatMessage(role: .assistant, content: "", createdAt: at(0, 16, 30), activity: Activity(
                        kind: .search, subject: "maxRetries", status: .done,
                        output: "Sources/Billing/Retry.swift:4:     static let maxRetries = 1"
                    )),
                    ChatMessage(role: .assistant, content: "", createdAt: at(0, 16, 31), activity: Activity(
                        kind: .edit, subject: "Sources/Billing/Retry.swift", status: .done,
                        output: """
                        Line 4
                        -     static let maxRetries = 1
                        +     static let maxRetries = 3
                        +     static let backoff: Duration = .seconds(2)
                        """
                    )),
                    ChatMessage(role: .assistant, content: "", createdAt: at(0, 16, 31), activity: Activity(
                        kind: .git, subject: "diff", status: .done, output: "Sources/Billing/Retry.swift | 3 ++-"
                    )),
                    ChatMessage(role: .assistant, content: """
                    Done in `Retry.swift`: three tries, two seconds apart. Nothing else changed; run the \
                    billing tests before you commit.
                    """, createdAt: at(0, 16, 32)),
                ]),
                Conversation(agentID: markets.id, messages: line("memo drafted. waiting on Friday's close.", 1, 18, 5) + [
                    ChatMessage(role: .user, content: "how did the week close? and the script you use", createdAt: at(0, 18, 2)),
                    ChatMessage(role: .assistant, content: """
                    ## Week to Friday

                    Up **1.8 %**, carried by two names:

                    | Ticker | Week | Weight |
                    |---|---:|---:|
                    | ASML | +4.2 % | 18 % |
                    | ITX | +2.9 % | 12 % |
                    | SAN | -1.1 % | 9 % |

                    The memo's numbers come from this:

                    ```python
                    def weekly_change(prices):
                        # first and last close of the week
                        start, end = prices[0], prices[-1]
                        return round((end - start) / start * 100, 1)
                    ```
                    """, createdAt: at(0, 18, 3)),
                ]),
                Conversation(agentID: crypto.id, messages: line("no alerts overnight. ETH gas is low if you want to move.", 2, 23, 10)),
                Conversation(agentID: inbox.id, messages: line("inbox at zero. 5 replies parked as drafts.", 4, 12, 30) + [
                    ChatMessage(role: .user, content: "write to Transportes Ruiz about the expired card", createdAt: at(0, 16, 5)),
                    ChatMessage(role: .assistant, content: "", createdAt: at(0, 16, 5), draft: Draft(
                        to: ["pagos@transportesruiz.es"], cc: ["fleet@martaruiz.es"],
                        subject: "Your card on file has expired",
                        body: """
                        Hola Ana,

                        The card we keep on file for Transportes Ruiz expired at the end of October, so \
                        Tuesday's invoice (F-2026-118, 1,240 €) didn't go through.

                        Could you update it from the link in the invoice when you have a minute? Nothing \
                        else changes on your side.

                        Gracias,
                        Marta
                        """
                    )),
                    ChatMessage(role: .assistant, content: "Draft's on the card above, Fleet on cc. Edit anything and open it in Mail when it looks right.", createdAt: at(0, 16, 5)),
                    ChatMessage(role: .user, content: "and the monthly update for the owners", createdAt: at(0, 16, 20)),
                    ChatMessage(role: .assistant, content: "", createdAt: at(0, 16, 20), choice: Choice(
                        question: "Which sections should the update cover?",
                        options: ["Bookings and occupancy", "Cleaning and repairs", "Payouts this month", "Reviews from guests"],
                        multiple: true
                    )),
                ]),
            ],
            rooms: [offsite],
            memories: [
                Memory(text: "Marta wants totals in euros, with what is left of the budget", ownerID: lead.id, createdAt: at(9, 10, 0)),
                Memory(text: "Marta picks venues herself: bring two options, never more", ownerID: lead.id, createdAt: at(6, 12, 0)),
                Memory(text: "Lucía cleans both Málaga flats, Thursdays at 11:00", ownerID: lead.id, createdAt: at(0, 9, 15)),
                Memory(text: "Transportes Ruiz pays late; chase on day 3, not day 7", ownerID: fleet.id, createdAt: at(12, 9, 0)),
                Memory(text: "The company is Fábrica Rentals, based in Málaga", ownerID: nil, createdAt: at(30, 9, 0)),
                Memory(text: "Marta works 9:00 to 19:00, Madrid time; nothing urgent after that", ownerID: nil, createdAt: at(20, 9, 0)),
            ],
            routines: [brief, memo, sweep],
            connectors: [github, notion, files],
            // Rentals and Fleet have replies the person has not opened yet.
            readUpTo: [
                lead.id: now, markets.id: now, crypto.id: now, inbox.id: now,
                rentals.id: at(0, 17, 0), fleet.id: at(0, 16, 0),
            ],
            folders: [
                Folder(name: "Fábrica", memberIDs: [offsite.id, lead.id, rentals.id, fleet.id, inbox.id]),
                Folder(name: "Money", memberIDs: [markets.id, crypto.id]),
            ],
            usage: usage
        )
    }
}
