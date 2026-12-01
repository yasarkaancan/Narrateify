import SwiftUI

/// Cloud usage from the saved narration history, in the units providers
/// actually meter: characters sent (and, for ElevenLabs, credits).
///
/// Narrateify deliberately shows no dollar amounts: ElevenLabs bills credits
/// against a plan whose price per credit varies, and OpenAI bills tokens, so
/// any dollar figure would be a guess. Characters and credits are exact.
enum Usage {
    struct Stats: Equatable {
        var todayCharacters = 0
        var monthCharacters = 0
        var allTimeCharacters = 0
        var monthCredits = 0.0
        /// This-month characters per cloud engine (only engines used).
        var byEngine: [EngineTotal] = []
    }

    struct EngineTotal: Equatable {
        var engine: String
        var characters: Int
    }

    /// Whether a recording's engine is a metered cloud engine.
    static func isCloud(_ engine: String?) -> Bool {
        TTSProviderKind.allCases.first { $0.engineName == engine }?.isCloud ?? false
    }

    static func compute(_ records: [NarrationRecord], now: Date = Date()) -> Stats {
        let cal = Calendar.current
        let startDay = cal.startOfDay(for: now)
        let startMonth = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? startDay

        var s = Stats()
        var engineTotals: [String: Int] = [:]
        for r in records where isCloud(r.engine) {
            s.allTimeCharacters += r.characterCount
            if r.date >= startDay { s.todayCharacters += r.characterCount }
            if r.date >= startMonth {
                s.monthCharacters += r.characterCount
                s.monthCredits += r.credits
                engineTotals[r.engine ?? "Unknown", default: 0] += r.characterCount
            }
        }
        s.byEngine = engineTotals.sorted { $0.value > $1.value }
            .map { EngineTotal(engine: $0.key, characters: $0.value) }
        return s
    }

    /// What a request will consume, e.g. "≈ 21,000 credits" for ElevenLabs
    /// Flash (0.5 credit per character), or nil when characters are the unit.
    static func creditsNote(provider: TTSProviderKind, model: String, characters: Int) -> String? {
        guard provider == .elevenLabs else { return nil }
        let credits = Pricing.credits(characters: characters, modelId: model)
        return "≈ \(Int(credits.rounded()).formatted()) credits"
    }

    static func characters(_ n: Int) -> String { "\(n.formatted()) characters" }
}

/// The "Cloud usage" section in Settings → General.
struct UsageSection: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let stats = Usage.compute(state.history.records)
        Section("Cloud usage") {
            LabeledContent("Today", value: Usage.characters(stats.todayCharacters))
            LabeledContent("This month", value: Usage.characters(stats.monthCharacters))
            if stats.monthCredits > 0 {
                LabeledContent("ElevenLabs credits this month",
                               value: Int(stats.monthCredits.rounded()).formatted())
            }
            LabeledContent("All time", value: Usage.characters(stats.allTimeCharacters))

            ForEach(stats.byEngine, id: \.engine) { row in
                LabeledContent {
                    Text(row.characters.formatted()).foregroundStyle(.secondary).monospacedDigit()
                } label: {
                    Text(row.engine).font(.caption).foregroundStyle(.secondary)
                }
            }

            Picker("Monthly limit", selection: $state.monthlyCharacterLimit) {
                Text("None").tag(0)
                Text("\(50_000.formatted()) characters").tag(50_000)
                Text("\(100_000.formatted()) characters").tag(100_000)
                Text("\(250_000.formatted()) characters").tag(250_000)
                Text("\(500_000.formatted()) characters").tag(500_000)
                Text("\(1_000_000.formatted()) characters").tag(1_000_000)
            }

            if state.monthlyCharacterLimit > 0 {
                if stats.monthCharacters > state.monthlyCharacterLimit {
                    Label("Over your monthly limit (\(stats.monthCharacters.formatted()) of "
                          + "\(state.monthlyCharacterLimit.formatted()))",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                } else {
                    let remaining = state.monthlyCharacterLimit - stats.monthCharacters
                    Label("\(remaining.formatted()) characters left this month",
                          systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                        .font(.callout)
                }
            }

            Text("Characters sent to ElevenLabs and OpenAI — the unit they meter. "
                 + "Set the limit to your plan's allowance to get a warning before going "
                 + "over. For billing amounts, check your provider's dashboard. Apple and "
                 + "the local models (Kokoro, Chatterbox) are free and not counted.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
