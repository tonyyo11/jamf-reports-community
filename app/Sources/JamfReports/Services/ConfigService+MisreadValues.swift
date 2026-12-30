import Foundation

/// Values the reader took as typed and the app refuses, or reads as off or as a default.
extension ConfigService {
    /// Each value of `block` that the app refuses or misreads, and the block without them. The
    /// two come from one pass, so what a confirmation names is what goes. The loader names one
    /// value at a time, so the block is read again after each.
    static func misread(
        of block: String, _ value: YAMLCodec.YAMLValue
    ) -> (paths: [String], kept: YAMLCodec.YAMLValue?) {
        // These come at once, numbered as typed, so the last goes first.
        var paths = block == "security_policy"
            ? SecurityPolicyConfigLoader.unreadPaths(in: value) : []
        var kept = paths.reversed().reduce(value) { value, path in
            let keys = path.components(separatedBy: ".").dropFirst()
            return removing(keys, from: value) ?? value
        }
        while let path = misreadValues(of: block, kept).first {
            // An entry of a list goes with its list, and an absent key with what lacks it.
            var keys = path.components(separatedBy: ".").dropFirst()
                .map { String($0.prefix { $0 != "[" }) }
            while !keys.isEmpty {
                if let smaller = removing(keys[...], from: kept) { kept = smaller; break }
                keys.removeLast()
            }
            paths.append(([block] + keys).joined(separator: "."))
            if keys.isEmpty { return (paths, nil) }
        }
        return (paths, kept)
    }

    /// `value` without the setting at `keys`, the last of which can name a list's entry
    /// (`score_factors[2]`); nil when it holds none there.
    static func removing(
        _ keys: ArraySlice<String>, from value: YAMLCodec.YAMLValue
    ) -> YAMLCodec.YAMLValue? {
        guard let key = keys.first, var mapping = value.mapping else { return nil }
        if key.hasSuffix("]") {
            let parts = key.dropLast().components(separatedBy: "[")
            guard parts.count == 2, let index = Int(parts[1]),
                  var items = mapping.value(for: parts[0])?.sequence,
                  items.indices.contains(index) else { return nil }
            if keys.count == 1 {
                items.remove(at: index)
            } else {
                guard let smaller = removing(keys.dropFirst(), from: items[index])
                else { return nil }
                items[index] = smaller
            }
            mapping.set(parts[0], value: .sequence(items))
            return .mapping(mapping)
        }
        guard let inner = mapping.value(for: key) else { return nil }
        if keys.count == 1 {
            mapping.entries.removeAll { $0.key == key }
        } else {
            guard let smaller = removing(keys.dropFirst(), from: inner) else { return nil }
            mapping.set(key, value: smaller)
        }
        return .mapping(mapping)
    }

    /// The first keys of `block` the app refuses or reads as something else.
    static func misreadValues(
        of block: String, _ value: YAMLCodec.YAMLValue
    ) -> [String] {
        var alone = YAMLCodec.emptyDocument()
        alone.root = .mapping(.init(entries: [.init(key: block, value: value)]))
        var paths: [String] = []
        do {
            let text = try YAMLCodec.encode(alone, replacingTopLevelKeys: [block])
            let root = try ConfigLoader.rawMapping(fromYAML: text)
            paths = (ConfigDoctorService.fileReadBooleanRows(root)
                + ConfigDoctorService.displayValueRows(root)
                + ConfigDoctorService.chartStyleValueRows(root))
                .filter { $0.severity == .warn }.map(\.title)
            paths += typedWords.filter { word in
                guard word.path[0] == block,
                      let typed = ConfigLoader.rawValue(at: word.path, in: root),
                      !(typed is NSNull) else { return false }
                return !((typed as? String).map(word.isRead) ?? false)
            }.map { $0.path.joined(separator: ".") }
            _ = try ConfigLoader.loadFromString(text)
        } catch {
            let detail = ConfigLoader.displayDetail(of: error) ?? block
            paths.append(detail.components(separatedBy: ": ")[0])
        }
        return paths
    }

    /// The settings that take one of a few words and read any other text as their default.
    static let typedWords: [(path: [String], isRead: @Sendable (String) -> Bool)] = [
        (["notify", "provider"], { NotifyConfig.Provider(rawValue: $0.lowercased()) != nil }),
        (["notify", "detail"], { NotifyConfig.Detail(rawValue: $0.lowercased()) != nil }),
        // The two tiers the app once wrote read as on-device, and a save drops them.
        (["ai", "tier"], {
            AIConfig.Tier(rawValue: $0.lowercased()) != nil
                || ["pcc", "external"].contains($0.lowercased())
        }),
        (["ai", "reasoning_level"], {
            AIConfig.ReasoningLevel(rawValue: $0.lowercased()) != nil
        })
    ]
}
