import Foundation

/// One immutable history + OCR snapshot. The owner discards this value whenever
/// either changes. No payloads, OCR strings or decoded representations are kept.
package struct HistorySearchIndex: Sendable {
    package init() {}

    // One bit per hashed trigram. Collisions can only add candidates. Only
    // consider contiguous runs of ASCII alphanumerics or Russian letters under English/Russian
    // collation. Other scripts, combining marks, ignorable controls and
    // alternate representations go to Foundation without negative filtering.
    private struct Signature: Sendable {
        var words = SIMD4<UInt64>(repeating: 0)

        mutating func add(_ text: String) -> Bool {
            guard text.utf8.count <= 16_384 else { return false }
            var window: UInt32 = 0
            for scalar in text.unicodeScalars {
                let value = scalar.value
                let byte: UInt32
                switch value {
                case 65...90, 97...122, 48...57: byte = value | 32
                // Fold more aggressively than the final predicate so that both
                // diacritic-sensitive and insensitive collations stay sound.
                case 0x401, 0x451: byte = 0x85 // ё → е
                case 0x419, 0x439: byte = 0x88 // й → и
                case 0x410...0x44f: byte = 0x80 + ((value - 0x410) & 31)
                case 32...126, 9, 10, 13, 0x2014:
                    window = 0
                    continue
                default: return false
                }
                window = (window << 8 | byte) & 0x00ff_ffff
                if window >= 0x10000 {
                    let bit = Int((window &* 0x9e37_79b9) >> 24)
                    words[bit >> 6] |= UInt64(1) << (bit & 63)
                }
            }
            return true
        }

        static func required(_ query: String, _ rule: String) -> Signature? {
            guard let language = Locale.current.language.languageCode?.identifier,
                  language == "en" || language == "ru" else { return nil }
            var signature = Signature()
            guard signature.add(query), signature.add(rule),
                  signature.words != SIMD4<UInt64>(repeating: 0) else { return nil }
            return signature
        }

        static func record(_ clip: Clip, recognized: (Clip) -> String?) -> Signature {
            var value = Signature()
            guard let content = clip.content?.value, content.additionalItems?.isEmpty != false,
                  content.representations["public.url"] == nil,
                  value.add(content.text), value.add(content.source),
                  value.add(clip.title?.value ?? ""), value.add(recognized(clip) ?? ""),
                  content.representations["public.utf8-plain-text"].map({ ClipContent.sameUTF8($0, as: content.text) }) ?? true
            else { return Signature(words: .init(repeating: .max)) }
            return value
        }

        func permits(_ required: Signature) -> Bool {
            (words & required.words) == required.words
        }
    }

    /// One-pass searches can reject misses without retaining signatures or
    /// populating the complete-result cache with a truncated list of hits.
    package struct CandidateFilter: Sendable {
        private let required: Signature

        package init?(query: String, rule: String) {
            guard let required = Signature.required(query, rule) else { return nil }
            self.required = required
        }

        /// Both layout variants search the same fields and OCR snapshot.
        /// An unsupported query still goes through the full predicate.
        package static func permits(_ clip: Clip, primary: Self?, alternate: Self?,
                                    recognized: (Clip) -> String?) -> (primary: Bool, alternate: Bool) {
            guard primary != nil || alternate != nil else { return (true, true) }
            let signature = Signature.record(clip, recognized: recognized)
            return (primary.map { signature.permits($0.required) } ?? true,
                    alternate.map { signature.permits($0.required) } ?? true)
        }
    }

    private struct Key: Equatable, Sendable {
        let term, rule: [UInt8]
        let locale: Locale
        let allWords: Bool

        init?(_ query: String, _ rule: String, allWords: Bool) {
            self.allWords = allWords
            guard query.utf8.count <= 1024, rule.utf8.count <= 1024 else { return nil }
            term = Array(query.utf8)
            self.rule = Array(rule.utf8)
            locale = .current
        }
    }

    // A warm library holds only the visible array during a search. Capturing
    // the whole journal would copy its dictionaries on the next clipboard write.
    package enum Input: Sendable {
        case ordered([Clip])
        case cold(Replica)
    }

    private var signatures = [UUID: Signature]()
    private var recent: [(key: Key, ids: [UUID], offsets: [Int]?)] = []

    /// Offsets and hit lists belong to the scanned partition. Signatures are
    /// still valid for the same history and OCR revision across partitions.
    package mutating func discardResults() { recent.removeAll(keepingCapacity: true) }

    /// Called off the main actor. For a cold replica, keep sorting only hits.
    /// Scope affects only returned clips. Cached IDs and offsets always cover all text hits.
    package mutating func search(_ input: Input, query: String, rule: String, allWords: Bool = false,
                                 scope: ((Clip) -> Bool)? = nil,
                                 recognized: (Clip) -> String?, matches: (Clip) -> Bool) throws -> [Clip] {
        try Task.checkCancellation()
        func materialize(_ positions: [Int], in clips: [Clip]) throws -> [Clip] {
            guard let scope else {
                return try positions.map { offset in
                    try Task.checkCancellation()
                    return clips[offset]
                }
            }
            return try positions.compactMap { offset in
                try Task.checkCancellation()
                let clip = clips[offset]
                return scope(clip) ? clip : nil
            }
        }
        let key = Key(query, rule, allWords: allWords)
        if let key, let position = recent.firstIndex(where: { $0.key == key }) {
            var hit = recent.remove(at: position)
            switch input {
            case .cold(let replica):
                recent.append(hit)
                return try hit.ids.compactMap { id in
                    try Task.checkCancellation()
                    guard let clip = replica.clips[id], scope?(clip) != false else { return nil }
                    return clip
                }
            case .ordered(let clips):
                if hit.offsets == nil {
                    let ids = Set(hit.ids)
                    hit.offsets = try clips.indices.filter { offset in
                        try Task.checkCancellation()
                        return ids.contains(clips[offset].id)
                    }
                }
                recent.append(hit)
                return try materialize(hit.offsets ?? [], in: clips)
            }
        }

        let required = Signature.required(query, rule)
        func candidate(_ clip: Clip) throws -> Bool {
            try Task.checkCancellation()
            if let required {
                if let signature = signatures[clip.id] {
                    guard signature.permits(required) else { return false }
                } else if signatures.count < 50_000 {
                    let signature = Signature.record(clip, recognized: recognized)
                    signatures[clip.id] = signature
                    guard signature.permits(required) else { return false }
                }
            }
            return matches(clip)
        }
        let result: [Clip]
        var offsets: [Int]?
        var ids: [UUID]?
        switch input {
        case .cold(let replica):
            if let scope {
                // Preserve Replica.visible order in the global cache using lightweight keys.
                var keys: [(id: UUID, date: Date)] = []
                for clip in replica.clips.values {
                    try Task.checkCancellation()
                    guard !clip.deleted, clip.content != nil, try candidate(clip) else { continue }
                    keys.append((clip.id, clip.lastUsed))
                }
                var comparisons = 0
                try keys.sort { lhs, rhs in
                    comparisons += 1
                    if comparisons.isMultiple(of: 1024) { try Task.checkCancellation() }
                    if lhs.date != rhs.date { return lhs.date > rhs.date }
                    return lhs.id < rhs.id
                }
                result = try keys.compactMap { item in
                    try Task.checkCancellation()
                    guard let clip = replica.clips[item.id], scope(clip) else { return nil }
                    return clip
                }
                if key != nil, keys.count <= 50_000 { ids = keys.map(\.id) }
            } else {
                result = try replica.visible(matching: candidate)
                if key != nil, result.count <= 50_000 { ids = result.map(\.id) }
            }
        case .ordered(let clips):
            let positions = try clips.indices.filter { try candidate(clips[$0]) }
            result = try materialize(positions, in: clips)
            if key != nil, positions.count <= 50_000 {
                offsets = positions
                ids = positions.map { clips[$0].id }
            }
        }
        try Task.checkCancellation()
        if let key, let ids {
            while recent.count >= 24 || recent.reduce(ids.count, { $0 + $1.ids.count }) > 200_000 {
                recent.removeFirst()
            }
            recent.append((key, ids, offsets))
        }
        return result
    }
}
