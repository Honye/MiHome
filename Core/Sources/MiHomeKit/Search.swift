import Foundation

/// 以空格分隔的每个词都要在任一字段中出现，例如"主卧 灯"匹配主卧的壁灯。空白查询匹配全部。
public func matchesSearch(_ query: String, in fields: [String]) -> Bool {
    query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
        fields.contains { $0.localizedStandardContains(term) }
    }
}
