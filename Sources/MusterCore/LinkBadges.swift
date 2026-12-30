import Foundation

/// Classifies external web and GitHub Pull Request links so chat prose can render inline
/// rounded-square site badges and PR status indicators without changing how links work.
public enum InlineLinkKind: Equatable, Hashable, Sendable {
    case pullRequest(owner: String, repo: String, number: Int)
    case website(host: String, brand: String?)
}

/// One GitHub Pull Request surfaced in a teammate's panel, combining live `ShipPR` cards with
/// pull request links discussed in the conversation.
public struct TrackedPR: Identifiable, Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case open
        case waiting
        case approved
        case merged
        case closed
        case denied
    }

    public var id: String { "\(repo.lowercased())#\(number)" }
    public var repo: String
    public var number: Int
    public var title: String
    public var status: Status
    public var url: URL
    public var messageID: UUID

    public init(repo: String, number: Int, title: String, status: Status, url: URL, messageID: UUID) {
        self.repo = repo
        self.number = number
        self.title = title
        self.status = status
        self.url = url
        self.messageID = messageID
    }
}

public enum LinkBadges {
    /// Classifies an `http`/`https` link for inline icon decoration. Internal Muster links,
    /// `file://`, `mailto:`, and localhost addresses return `nil`.
    public static func classify(_ url: URL) -> InlineLinkKind? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return nil
        }
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else { return nil }
        if rawHost == "localhost" || rawHost == "127.0.0.1" || rawHost == "::1" || rawHost.hasSuffix(".local") {
            return nil
        }
        if let pr = GitHubPR.parse(url.absoluteString) {
            return .pullRequest(owner: pr.owner, repo: pr.repo, number: pr.number)
        }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        return .website(host: host, brand: brand(forHost: host))
    }

    /// Maps well-known domains to Muster's bundled vector `BrandMarks` keys so common sites render
    /// immediately with zero network traffic.
    public static func brand(forHost host: String) -> String? {
        let h = host.lowercased()
        if h == "x.com" || h == "twitter.com" || h.hasSuffix(".twitter.com") { return "x" }
        if h == "github.com" || h.hasSuffix(".github.com") { return "github" }
        if h == "vercel.com" || h.hasSuffix(".vercel.app") || h.hasSuffix(".vercel.com") { return "vercel" }
        if h == "stripe.com" || h.hasSuffix(".stripe.com") { return "stripe" }
        if h == "notion.so" || h == "notion.site" || h.hasSuffix(".notion.site") { return "notion" }
        if h == "linear.app" || h.hasSuffix(".linear.app") { return "linear" }
        if h == "figma.com" || h.hasSuffix(".figma.com") { return "figma" }
        if h == "slack.com" || h.hasSuffix(".slack.com") { return "slack" }
        if h == "supabase.com" || h.hasSuffix(".supabase.co") || h.hasSuffix(".supabase.com") { return "supabase" }
        if h == "cloudflare.com" || h.hasSuffix(".cloudflare.com") || h.hasSuffix(".workers.dev") || h.hasSuffix(".pages.dev") { return "cloudflare" }
        if h == "sentry.io" || h.hasSuffix(".sentry.io") { return "sentry" }
        if h == "canva.com" || h.hasSuffix(".canva.com") { return "canva" }
        if h == "airtable.com" || h.hasSuffix(".airtable.com") { return "airtable" }
        if h == "hubspot.com" || h.hasSuffix(".hubspot.com") { return "hubspot" }
        if h == "shopify.com" || h.hasSuffix(".shopify.com") { return "shopify" }
        if h == "webflow.com" || h.hasSuffix(".webflow.com") { return "webflow" }
        if h == "resend.com" || h.hasSuffix(".resend.com") { return "resend" }
        if h == "huggingface.co" || h.hasSuffix(".huggingface.co") { return "huggingface" }
        if h == "openai.com" || h.hasSuffix(".openai.com") || h == "chatgpt.com" { return "openai" }
        if h == "anthropic.com" || h.hasSuffix(".anthropic.com") || h == "claude.ai" { return "anthropic" }
        if h == "mail.google.com" { return "gmail" }
        if h == "calendar.google.com" { return "googlecalendar" }
        if h == "docs.google.com" { return "googledocs" }
        if h == "drive.google.com" { return "googledrive" }
        if h == "intercom.com" || h.hasSuffix(".intercom.com") { return "intercom" }
        if h.hasSuffix(".atlassian.net") { return "jira" }
        if h == "paypal.com" || h.hasSuffix(".paypal.com") { return "paypal" }
        if h == "squareup.com" || h.hasSuffix(".squareup.com") { return "square" }
        if h == "strava.com" || h.hasSuffix(".strava.com") { return "strava" }
        if h == "firecrawl.dev" || h.hasSuffix(".firecrawl.dev") { return "firecrawl" }
        if h == "brave.com" || h.hasSuffix(".brave.com") { return "brave" }
        if h == "perplexity.ai" || h.hasSuffix(".perplexity.ai") { return "perplexity" }
        if h == "n8n.io" || h.hasSuffix(".n8n.io") { return "n8n" }
        if h == "deepseek.com" || h.hasSuffix(".deepseek.com") { return "deepseek" }
        if h == "mistral.ai" || h.hasSuffix(".mistral.ai") { return "mistral" }
        if h == "groq.com" || h.hasSuffix(".groq.com") { return "groq" }
        return nil
    }

    private static let markdownPRRegex = try? NSRegularExpression(
        pattern: #"\[([^\]]{1,120})\]\((https://github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/pull/\d+(?:[/?#][^\s)]*)?)\)"#
    )
    private static let barePRRegex = try? NSRegularExpression(
        pattern: #"https://github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/pull/\d+"#
    )

    /// Extracts GitHub Pull Request links (both `[label](url)` and bare URLs) from message text.
    public static func extractPRLinks(from text: String) -> [(reference: GitHubPR.Reference, label: String?)] {
        guard text.contains("github.com/") && text.contains("/pull/") else { return [] }
        var results: [(GitHubPR.Reference, String?)] = []
        var seen: Set<String> = []
        let range = NSRange(text.startIndex..., in: text)

        // First pick up markdown links `[Label](https://github.com/owner/repo/pull/123)`
        if let regex = markdownPRRegex {
            for match in regex.matches(in: text, range: range) {
                guard let labelRange = Range(match.range(at: 1), in: text),
                      let urlRange = Range(match.range(at: 2), in: text),
                      let ref = GitHubPR.parse(String(text[urlRange])) else { continue }
                let key = ref.slug.lowercased()
                if seen.insert(key).inserted {
                    let cleanLabel = String(text[labelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    results.append((ref, cleanLabel.isEmpty ? nil : cleanLabel))
                }
            }
        }

        // Then pick up any bare PR URLs not already seen.
        if let regex = barePRRegex {
            for match in regex.matches(in: text, range: range) {
                guard let urlRange = Range(match.range, in: text),
                      let ref = GitHubPR.parse(String(text[urlRange])) else { continue }
                let key = ref.slug.lowercased()
                if seen.insert(key).inserted {
                    results.append((ref, nil))
                }
            }
        }

        return results
    }
}

extension AppModel {
    /// Pull requests tracked in one teammate's conversation, newest first: the newest `ShipPR` card
    /// for each PR wins over older cards and prose mentions, and any other GitHub PR URLs discussed
    /// in chat appear too.
    public func pullRequests(in agentID: UUID) -> [TrackedPR] {
        let messages = self.messages(for: agentID)
        var bySlug: [String: TrackedPR] = [:]
        var fromCard: Set<String> = []
        var order: [String] = []

        func record(_ pr: TrackedPR, isCard: Bool) {
            let key = pr.id
            if isCard {
                // Iterating newest -> oldest: the first ShipPR card seen for a PR is authoritative.
                guard !fromCard.contains(key) else { return }
                fromCard.insert(key)
                if bySlug[key] == nil { order.append(key) }
                bySlug[key] = pr
                return
            }
            if let existing = bySlug[key] {
                if !fromCard.contains(key),
                   existing.title == existing.repo + "#\(existing.number)",
                   pr.title != pr.repo + "#\(pr.number)" {
                    var updated = existing
                    updated.title = pr.title
                    bySlug[key] = updated
                }
            } else {
                bySlug[key] = pr
                order.append(key)
            }
        }

        for message in messages.reversed() {
            if let ship = message.shipPR, let url = ship.url {
                let status: TrackedPR.Status = switch ship.status {
                case .pending: .waiting
                case .approved: .approved
                case .shipped: .merged
                case .closed: .closed
                case .denied: .denied
                case .changesRequested, .superseded: .open
                }
                record(
                    TrackedPR(
                        repo: ship.repo,
                        number: ship.number,
                        title: ship.title,
                        status: status,
                        url: url,
                        messageID: message.id
                    ),
                    isCard: true
                )
            }
            if !message.content.isEmpty {
                for (ref, label) in LinkBadges.extractPRLinks(from: message.content) {
                    let fallbackTitle = "\(ref.owner)/\(ref.repo)#\(ref.number)"
                    let title: String
                    if let label, !label.isEmpty, label.lowercased() != "pr #\(ref.number)", label != "#\(ref.number)" {
                        title = label
                    } else {
                        title = fallbackTitle
                    }
                    record(
                        TrackedPR(
                            repo: "\(ref.owner)/\(ref.repo)",
                            number: ref.number,
                            title: title,
                            status: .open,
                            url: ref.url,
                            messageID: message.id
                        ),
                        isCard: false
                    )
                }
            }
        }
        return order.compactMap { bySlug[$0] }
    }

    /// Best known status for one GitHub PR across this teammate's chat (or the selected teammate).
    /// Scans `shipPR` cards directly without running regex extraction over message prose.
    public func pullRequestStatus(owner: String, repo: String, number: Int, in agentID: UUID? = nil) -> TrackedPR.Status {
        let targetID = agentID ?? selectedAgentID
        guard let targetID else { return .open }
        let wantedRepo = "\(owner)/\(repo)".lowercased()
        for message in messages(for: targetID).reversed() {
            guard let ship = message.shipPR, ship.number == number,
                  ship.repo.lowercased() == wantedRepo else { continue }
            return switch ship.status {
            case .pending: .waiting
            case .approved: .approved
            case .shipped: .merged
            case .closed: .closed
            case .denied: .denied
            case .changesRequested, .superseded: .open
            }
        }
        return .open
    }
}
