import Foundation

/// A ready-made skill shipped inside Muster's library. Installing one writes its `SKILL.md` and
/// helper files into the crew's `Skills/` folder, identical to a skill imported from disk.
public struct SkillTemplate: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var category: String
    public var symbol: String
    public var body: String
    public var files: [String: String]

    public init(
        id: String, name: String, summary: String, category: String, symbol: String,
        body: String, files: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.category = category
        self.symbol = symbol
        self.body = body
        self.files = files
    }

    /// Valid Agent Skills `SKILL.md` with YAML front matter.
    public var skillMarkdown: String {
        let escapedSummary = summary
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        ---
        name: \(name)
        description: "\(escapedSummary)"
        ---

        \(body.trimmingCharacters(in: .whitespacesAndNewlines))
        """
    }
}

/// Built-in starter skills for coding, AI video production and harness tuning (ADR 0071).
public enum SkillCatalog {
    public static let categories = ["Engineering", "Video & Media", "Harness"]

    public static let templates: [SkillTemplate] = [
        SkillTemplate(
            id: "code-ship",
            name: "Code Ship",
            summary: "Implement or refactor code end to end with minimal diffs, root-cause fixes, and verified checks.",
            category: "Engineering",
            symbol: "hammer",
            body: """
            # Code Ship

            Use this workflow whenever you implement a feature, fix a bug, or refactor code in a project.

            ## 1. Inspect before editing
            - Locate files with `find_files` and `search_files`; read the exact code and its tests with `read_file`.
            - Check `read_git(show: "status")` so you respect any existing uncommitted work.
            - Never guess symbol names, signatures, or file contents.

            ## 2. Plan and keep diffs tight
            - For changes touching more than one file or behavior, write a short `update_plan` first.
            - Edit existing files with `edit_file` (use `edits` for multiple hunks in one atomic pass) and keep changes strictly scoped to the request.
            - Follow the repository's existing naming, types, and error-handling conventions.

            ## 3. Verify honestly
            - Run the project's check command (`run_command`) and read the `[exit code: N]` marker.
            - Fix all reported compiler warnings and test failures before re-running.
            - Never report a change as done unless the check exited with code 0 after your final edit; if you could not run it, state exactly what was not verified.

            ## 4. Close clean
            - Inspect `read_git(show: "diff")` to verify no debug leftovers or unintended edits remain.
            - Report what changed (exact files), what check you ran, and anything still open.
            """
        ),
        SkillTemplate(
            id: "code-review",
            name: "Code Review",
            summary: "Review a pull request, branch, or diff for bugs, races, security flaws, and missing tests.",
            category: "Engineering",
            symbol: "checkmark.shield",
            body: """
            # Code Review

            Use this workflow when reviewing a diff, commit range, or pull request.

            ## 1. Gather full context
            - Run `read_git(show: "status")` and `read_git(show: "diff")` (or pass a `ref` like `main...HEAD`).
            - Read the surrounding functions and callers with `read_file` — never judge a diff hunk in isolation.

            ## 2. Rank by real impact
            Focus in this order:
            1. **Correctness & data loss**: logic bugs, edge cases, silent failures, broken invariants.
            2. **Concurrency & state**: data races, reentrancy across `await`, stale reads, cancellation bugs.
            3. **Security & fences**: untrusted input, path traversal, leaked secrets, bypassed approvals.
            4. **Tests & contracts**: missing regression coverage, brittle timing assertions, API drift.

            Skip pure style bikeshedding unless it violates a documented project rule.

            ## 3. Report concisely
            - For each finding: severity, exact `path:line`, why it breaks, and the smallest concrete fix.
            - If no blocking defects exist, say so plainly and note any unverified areas.
            """
        ),
        SkillTemplate(
            id: "debug-root-cause",
            name: "Debug Root Cause",
            summary: "Diagnose a bug, crash, failing test, or performance regression from evidence before patching.",
            category: "Engineering",
            symbol: "ant",
            body: """
            # Debug Root Cause

            Use this workflow when something is broken, flaky, throwing, or unexpectedly slow.

            ## 1. Reproduce first
            - Run the smallest command or test that triggers the failure and read the first error verbatim.
            - Do not edit code until you can point at the failing behavior or stack trace.

            ## 2. Isolate the cause
            - Trace the data flow from input to failure with `search_files` and `read_file`.
            - Test one concrete hypothesis at a time instead of stacking speculative patches.

            ## 3. Fix cause, not symptom
            - Patch the underlying invariant rather than hiding the error with a fallback or retry.
            - Add a focused regression test that fails before the fix and passes after it.
            - Re-run the full project check to confirm zero regressions.
            """
        ),
        SkillTemplate(
            id: "video-production",
            name: "Video Production",
            summary: "Plan and generate AI videos with Higgsfield, Picsart, or fal.ai using storyboard keyframes, cost checks, and async polling.",
            category: "Video & Media",
            symbol: "film",
            body: """
            # Video Production

            Use this workflow when creating AI video clips, product visuals, or multi-shot scenes with **Higgsfield**, **Picsart**, or **fal.ai**.

            ## 1. Lock the brief and pick the right connector
            Confirm before spending credits (use `ask_choices` when helpful):
            - Goal, duration, aspect ratio (`9:16`, `16:9`, `1:1`), visual style, and whether audio/voice is needed.
            - **Higgsfield**: cinematic camera moves, character consistency (Soul ID), motion transfer, ad shots.
            - **Picsart**: broad multi-model catalog (Veo, Kling, Seedance, Flux, audio), upscaling, background removal, image-to-video.
            - **fal.ai**: fast multi-model pipelines (Kling, Veo, Wan, Flux) and batch variations.

            ## 2. Check cost and confirm first
            - If the connected server offers a balance or cost-estimate tool, call it before rendering video.
            - State the model, shot count, and resolution clearly before asking for approval on paid renders.

            ## 3. Keyframe-first for visual consistency
            - Generate and get approval on hero keyframes (character, product, set lighting) before running image-to-video. If `make_image` is among your tools (load it with `tool_search`), use it: it edits from `references`, so one approved frame carries the character and product into the next.
            - Make each frame in the shape of the video (`9:16`, `16:9`, `1:1`).
            - Reuse approved reference frames across shots instead of regenerating from text alone.

            ## 4. Motion-first prompts
            - Structure every shot prompt as: **subject + concrete physical motion + camera movement + lighting/lens + pacing**.
            - Keep one clear camera move per shot (slow dolly in, locked tripod, gentle pan) and avoid tiny unreadable text inside video frames.

            ## 5. Async polling discipline
            - Video renders are asynchronous. When a tool returns a job, request, or status ID, poll that ID until completion.
            - Never submit a duplicate generation call while a job is queued or processing.

            ## 6. Track deliverables in the workspace
            - Read `templates/shot-sheet.md` with `read_skill_file` and keep an updated `shot-sheet.md` in your workspace with prompts, models, parameters, and output URLs.
            - Hosted render URLs often expire (for example after 7 days): put each finished link alone on a line, as `[Shot 1](https://…/shot.mp4)`, so it plays in the chat, and say that **Save a copy** on it keeps the file.
            - Show files from the workspace the same way: `![Shot 1](media/shot-1.mp4)`.
            """,
            files: [
                "templates/shot-sheet.md": """
                # Shot Sheet

                - **Project:**
                - **Aspect ratio:** 9:16 / 16:9 / 1:1
                - **Style & lighting anchor:**
                - **Reference frames:**

                | Shot | Beats / Duration | Connector & Model | Keyframe | Motion Prompt | Output URL | Status |
                |---|---|---|---|---|---|---|
                | 01 | 0–3s (Hook) | | | | | Planned |
                | 02 | 3–8s (Core) | | | | | Planned |
                | 03 | 8–12s (Payoff) | | | | | Planned |
                """,
            ]
        ),
        SkillTemplate(
            id: "video-ad-reels",
            name: "Video Ads & Reels",
            summary: "Turn a product or campaign brief into short-form 9:16 reels, UGC hooks, and multi-shot video ads.",
            category: "Video & Media",
            symbol: "sparkles.tv",
            body: """
            # Video Ads & Reels

            Use this workflow for vertical social reels, product launches, UGC hooks, and paid-ad creatives.

            ## 1. Hook first (0–3 seconds)
            - Propose 3 sharp opening hooks (visual pattern interrupt + one clear viewer benefit) and let the person pick with `ask_choices` before rendering.

            ## 2. Beat sheet
            Break the reel into tight beats (typically 3–5 seconds per shot):
            - **0–3s Hook**: immediate motion or reveal, zero slow fade-ins.
            - **3–8s Proof / Demo**: show the product or outcome in action.
            - **8–12s Payoff & CTA**: clean closing visual with space for text overlay.

            ## 3. Consistency and format safety
            - Lock product and character reference frames first (with `make_image` if you have it, or Picsart, Higgsfield, or fal.ai), then animate each beat from those frames.
            - Keep key subjects inside the safe central frame for `9:16` (leave top/bottom margins clear for platform UI and captions).

            ## 4. Deliver ready-to-post assets
            - Save the beat sheet, on-screen captions, voiceover script, and rendered video links in the workspace.
            - Offer clean variants (for example two alternative 3-second opening hooks sharing the same body shots) to keep render spend low.
            """
        ),
        SkillTemplate(
            id: "harness-tune",
            name: "Harness Tune",
            summary: "Audit recent runs, errors, and history to propose minimal, evidence-backed upgrades to instructions, skills, or memory.",
            category: "Harness",
            symbol: "slider.horizontal.3",
            body: """
            # Harness Tune

            Use this workflow when a teammate or routine keeps hitting friction and you want to tighten its setup from real run evidence.

            ## 1. Evidence before edits
            - Inspect what actually happened using `search_history`, `read_history`, `read_git`, and recent workspace files.
            - Cite the exact failure, wasted step, or repeated correction behind every proposed change; drop anything speculative.

            ## 2. Choose the cheapest durable lever
            Prefer levers in this order (avoid bloating always-on instructions):
            1. **Cued memory (`remember` with `cue`)**: one short `When <cue>: <lesson>` rule for recurring preferences or traps.
            2. **On-demand skill (`SKILL.md`)**: multi-step workflows that only apply to a specific class of task.
            3. **Deterministic helper script**: calculations, formatting, or checks the model hand-rolls slowly or inconsistently.
            4. **Always-on instructions last**: only for rules needed on every single turn; trim stale prose to pay for new text.

            ## 3. Preserve deliverable shape
            - Improve *how* the teammate works without changing the output format or fields the person asked for.

            ## 4. Propose a clear diff
            - Present each proposed change with: **Cue**, **Lesson**, **Evidence** (the exact run moment), and the exact text or file change.
            - Wait for the person's approval before changing instructions or files.
            """
        ),
    ]

    public static func template(id: String) -> SkillTemplate? {
        templates.first { $0.id == id }
    }
}
