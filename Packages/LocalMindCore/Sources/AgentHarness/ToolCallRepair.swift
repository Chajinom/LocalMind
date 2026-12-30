import Foundation
import CoreDomain

public enum ToolCallRepairError: LocalizedError, Sendable {
    case invalidJSON(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let raw):
            "Argumentos JSON inválidos: \(raw.prefix(200))"
        }
    }
}

/// Repairs common JSON formatting mistakes emitted by local 4B-20B models
/// (markdown fences, trailing commas, unbalanced closing braces, or `<tool_call>` tags).
public enum ToolCallRepair {

    public static func parseArguments(_ raw: String) throws -> [String: Any] {
        let repaired = repairJSONString(raw)
        guard let data = repaired.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ToolCallRepairError.invalidJSON(raw)
        }
        return obj
    }

    /// Guarantees a 100% valid JSON object string before persisting or re-sending `tool_calls` to `llama-server`
    /// (preventing `[json.exception.parse_error.101]` HTTP 500 crashes when a previous tool call was truncated).
    public static func sanitizeForHistory(_ raw: String) -> String {
        if let d = raw.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: d)) is [String: Any] {
            return raw
        }
        let repaired = repairJSONString(raw)
        if let d = repaired.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           let canonical = try? JSONSerialization.data(withJSONObject: obj),
           let str = String(data: canonical, encoding: .utf8) {
            return str
        }
        let preview = String(raw.prefix(240))
        if let fallback = try? JSONSerialization.data(withJSONObject: ["_truncated_arguments": preview]),
           let str = String(data: fallback, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    public static func repairJSONString(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "{}" }

        // 1. Strip markdown code fences if present: ```json ... ```
        if text.hasPrefix("```") {
            let lines = text.components(separatedBy: "\n")
            if lines.count >= 2 {
                let bodyLines = lines.dropFirst().drop { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
                var mutable = Array(bodyLines)
                if let last = mutable.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    mutable.removeLast()
                }
                text = mutable.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // 2. Extract from first '{' if preceded by stray prose
        if let firstBrace = text.firstIndex(of: "{") {
            text = String(text[firstBrace...])
        }

        // 3. Escape raw control characters inside JSON strings. Local models often emit
        // multiline file contents with literal newlines inside "content", which is invalid JSON.
        text = escapeControlCharactersInsideStrings(in: text)

        // 4. Remove trailing commas before '}' or ']' (outside strings)
        text = stripTrailingCommas(in: text)

        // 5. Balance unclosed braces/brackets at the end of truncated output
        text = balanceClosers(in: text)

        return text
    }

    /// Returns true if `content` contains inline `<tool_call>`, `<function_call>`, fenced/bare JSON tool call, or DeepSeek `<｜DSML｜...>` markup.
    public static func containsInlineToolMarkup(_ content: String) -> Bool {
        content.contains("<tool_call>")
            || content.contains("<function_call>")
            || content.contains("DSML")
            || (content.contains("\"arguments\"") && (content.contains("\"name\"") || content.contains("\"function\"")))
    }

    /// Extracts `<tool_call>`, `<function_call>`, fenced/bare JSON tool calls, and DeepSeek
    /// `<｜DSML｜...>` inline tool call blocks when a model emits tool calls inside `content`.
    public static func extractInlineToolCalls(
        from content: String,
        knownToolNames: Set<String>? = nil
    ) -> (cleanedContent: String, calls: [ToolCallRequest]) {
        guard containsInlineToolMarkup(content) else { return (content, []) }

        var remaining = content
        var calls: [ToolCallRequest] = []

        // 1. Standard `<tool_call>...</tool_call>` blocks
        while let startRange = remaining.range(of: "<tool_call>") {
            let afterStart = remaining[startRange.upperBound...]
            let endRange = afterStart.range(of: "</tool_call>")
            let inner = endRange.map { String(afterStart[..<$0.lowerBound]) } ?? String(afterStart)

            let repaired = repairJSONString(inner)
            if let data = repaired.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let name = (dict["name"] as? String) ?? (dict["function"] as? String) {
                let argsString: String
                if let argsDict = dict["arguments"] as? [String: Any],
                   let argsData = try? JSONSerialization.data(withJSONObject: argsDict),
                   let str = String(data: argsData, encoding: .utf8) {
                    argsString = str
                } else if let str = dict["arguments"] as? String {
                    argsString = repairJSONString(str)
                } else {
                    argsString = "{}"
                }
                calls.append(ToolCallRequest(name: name, arguments: argsString))
            }

            if let endRange {
                remaining.removeSubrange(startRange.lowerBound..<endRange.upperBound)
            } else {
                remaining.removeSubrange(startRange.lowerBound..<remaining.endIndex)
                break
            }
        }

        // 2. DeepSeek DSML blocks: `<｜DSML｜ calls>` / `<｜DSML｜function_calls>` / `<|DSML|invoke ...>`
        if remaining.contains("DSML") {
            let (afterDSML, dsmlCalls) = extractDSMLToolCalls(from: remaining)
            remaining = afterDSML
            calls.append(contentsOf: dsmlCalls)
        }

        // 3. XML `<function_call><name>...</name><arguments>...</arguments></function_call>` (emitted by Qwen 2.5 Coder without native Jinja tools)
        if remaining.contains("<function_call>") {
            let (afterXML, xmlCalls) = extractXMLFunctionCalls(from: remaining)
            remaining = afterXML
            calls.append(contentsOf: xmlCalls)
        }

        // 4. Fenced ```json { "name": "...", "arguments": {...} } ``` fallback when no structured calls were found
        if calls.isEmpty && remaining.contains("```json") && remaining.contains("\"arguments\"") {
            let (afterFenced, fencedCalls) = extractFencedJSONToolCalls(from: remaining, knownToolNames: knownToolNames)
            if !fencedCalls.isEmpty {
                remaining = afterFenced
                calls.append(contentsOf: fencedCalls)
            }
        }

        // 5. Bare JSON tool call object `{"name": "fs_read", "arguments": {...}}` emitted inline without fences (common in Qwen 2.5 Coder / Llama local models)
        if calls.isEmpty && remaining.contains("\"arguments\"") {
            let (afterBare, bareCalls) = extractBareJSONToolCalls(from: remaining, knownToolNames: knownToolNames)
            if !bareCalls.isEmpty {
                remaining = afterBare
                calls.append(contentsOf: bareCalls)
            }
        }

        return (remaining.trimmingCharacters(in: .whitespacesAndNewlines), calls)
    }

    private static func extractXMLFunctionCalls(from input: String) -> (cleaned: String, calls: [ToolCallRequest]) {
        let blockPattern = #"<function_call>\s*([\s\S]*?)\s*</function_call>"#
        let namePattern = #"<name>\s*([^<]+?)\s*</name>"#
        let argsBlockPattern = #"<arguments>([\s\S]*?)</arguments>"#
        let argTagPattern = #"<([a-zA-Z0-9_]+)>([\s\S]*?)</\1>"#

        var calls: [ToolCallRequest] = []
        guard let blockRegex = try? NSRegularExpression(pattern: blockPattern),
              let nameRegex = try? NSRegularExpression(pattern: namePattern),
              let argsBlockRegex = try? NSRegularExpression(pattern: argsBlockPattern),
              let argTagRegex = try? NSRegularExpression(pattern: argTagPattern) else {
            return (input, [])
        }

        let ns = input as NSString
        for match in blockRegex.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
            let body = ns.substring(with: match.range(at: 1))
            let bodyNS = body as NSString
            guard let nameMatch = nameRegex.firstMatch(in: body, range: NSRange(location: 0, length: bodyNS.length)) else {
                continue
            }
            let toolName = bodyNS.substring(with: nameMatch.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            var argsDict: [String: Any] = [:]

            if let argsMatch = argsBlockRegex.firstMatch(in: body, range: NSRange(location: 0, length: bodyNS.length)) {
                let argsBody = bodyNS.substring(with: argsMatch.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if argsBody.hasPrefix("{"),
                   let data = repairJSONString(argsBody).data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    argsDict = parsed
                } else {
                    let argsNS = argsBody as NSString
                    for tagMatch in argTagRegex.matches(in: argsBody, range: NSRange(location: 0, length: argsNS.length)) {
                        let k = argsNS.substring(with: tagMatch.range(at: 1))
                        let rawV = argsNS.substring(with: tagMatch.range(at: 2))
                        let trimmedV = rawV.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let i = Int(trimmedV) { argsDict[k] = i }
                        else if trimmedV == "true" { argsDict[k] = true }
                        else if trimmedV == "false" { argsDict[k] = false }
                        else { argsDict[k] = rawV }
                    }
                }
            }

            let argsJSON: String
            if let d = try? JSONSerialization.data(withJSONObject: argsDict),
               let s = String(data: d, encoding: .utf8) {
                argsJSON = s
            } else {
                argsJSON = "{}"
            }
            calls.append(ToolCallRequest(name: toolName, arguments: argsJSON))
        }

        var cleaned = input
        for stripPat in [#"```xml\s*<response>[\s\S]*?</response>\s*```"#, #"<response>\s*<function_call>[\s\S]*?</function_call>\s*</response>"#, blockPattern] {
            if let regex = try? NSRegularExpression(pattern: stripPat) {
                let cns = cleaned as NSString
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: NSRange(location: 0, length: cns.length), withTemplate: "")
            }
        }
        return (cleaned, calls)
    }

    private static func extractFencedJSONToolCalls(
        from input: String,
        knownToolNames: Set<String>?
    ) -> (cleaned: String, calls: [ToolCallRequest]) {
        let pattern = #"```json\s*([\s\S]*?)\s*```"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (input, []) }
        let ns = input as NSString
        var calls: [ToolCallRequest] = []
        var rangesToRemove: [NSRange] = []

        for match in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
            let inner = ns.substring(with: match.range(at: 1))
            if let call = parseJSONToolObject(inner, knownToolNames: knownToolNames) {
                calls.append(call)
                rangesToRemove.append(match.range)
            }
        }

        var cleaned = input as NSString
        for r in rangesToRemove.reversed() {
            cleaned = cleaned.replacingCharacters(in: r, with: "") as NSString
        }
        return (cleaned as String, calls)
    }

    private static func extractBareJSONToolCalls(
        from input: String,
        knownToolNames: Set<String>?
    ) -> (cleaned: String, calls: [ToolCallRequest]) {
        let chars = Array(input)
        var calls: [ToolCallRequest] = []
        var removedRanges: [Range<Int>] = []
        var i = 0

        while i < chars.count {
            if chars[i] == "{" {
                // Scan balanced JSON object respecting string escapes
                var depth = 0
                var inString = false
                var escaped = false
                var j = i
                while j < chars.count {
                    let c = chars[j]
                    if inString {
                        if escaped { escaped = false }
                        else if c == "\\" { escaped = true }
                        else if c == "\"" { inString = false }
                    } else {
                        if c == "\"" { inString = true }
                        else if c == "{" { depth += 1 }
                        else if c == "}" {
                            depth -= 1
                            if depth == 0 {
                                let candidate = String(chars[i...j])
                                if candidate.contains("\"arguments\""),
                                   let call = parseJSONToolObject(candidate, knownToolNames: knownToolNames) {
                                    calls.append(call)
                                    removedRanges.append(i..<(j + 1))
                                }
                                i = j
                                break
                            }
                        }
                    }
                    j += 1
                }
            }
            i += 1
        }

        guard !removedRanges.isEmpty else { return (input, []) }
        var kept: [Character] = []
        var cursor = 0
        for r in removedRanges {
            if cursor < r.lowerBound { kept.append(contentsOf: chars[cursor..<r.lowerBound]) }
            cursor = r.upperBound
        }
        if cursor < chars.count { kept.append(contentsOf: chars[cursor..<chars.count]) }
        return (String(kept), calls)
    }

    private static func parseJSONToolObject(_ raw: String, knownToolNames: Set<String>?) -> ToolCallRequest? {
        let repaired = repairJSONString(raw)
        guard let data = repaired.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = (dict["name"] as? String) ?? (dict["function"] as? String),
              dict["arguments"] != nil else {
            return nil
        }
        if let knownToolNames, !knownToolNames.isEmpty, !knownToolNames.contains(name) {
            return nil
        }
        let argsJSON: String
        if let argsDict = dict["arguments"] as? [String: Any],
           let d = try? JSONSerialization.data(withJSONObject: argsDict),
           let s = String(data: d, encoding: .utf8) {
            argsJSON = s
        } else if let s = dict["arguments"] as? String {
            argsJSON = repairJSONString(s)
        } else {
            argsJSON = "{}"
        }
        return ToolCallRequest(name: name, arguments: argsJSON)
    }

    private static func extractDSMLToolCalls(from input: String) -> (cleaned: String, calls: [ToolCallRequest]) {
        // Match full-width `｜` (U+FF5C) or ASCII `|` around DSML tags, including optional spaces after `<` / `</`
        // (e.g. `< | DSML | invoke name="fs_read">` or `<｜DSML｜invoke name="fs_read">`).
        let openTag = #"<\s*[|｜]\s*DSML\s*[|｜]\s*"#
        let closeTag = #"</\s*[|｜]\s*DSML\s*[|｜]\s*"#
        let anyTag = #"</?\s*[|｜]\s*DSML\s*[|｜]\s*"#
        let invokePattern = #"\#(openTag)invoke\s+name="([^"]+)"\s*>([\s\S]*?)(?:\#(closeTag)invoke\s*>|$)"#
        let paramPattern = #"\#(openTag)parameter\s+name="([^"]+)"(?:\s+string="(true|false)")?\s*>([\s\S]*?)\#(closeTag)parameter\s*>"#

        var calls: [ToolCallRequest] = []
        if let invokeRegex = try? NSRegularExpression(pattern: invokePattern),
           let paramRegex = try? NSRegularExpression(pattern: paramPattern) {
            let ns = input as NSString
            for match in invokeRegex.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
                let name = ns.substring(with: match.range(at: 1))
                let body = ns.substring(with: match.range(at: 2))
                let bodyNS = body as NSString
                var args: [String: Any] = [:]

                for pMatch in paramRegex.matches(in: body, range: NSRange(location: 0, length: bodyNS.length)) {
                    let pName = bodyNS.substring(with: pMatch.range(at: 1))
                    let isStringFlag = pMatch.range(at: 2).location != NSNotFound
                        ? bodyNS.substring(with: pMatch.range(at: 2))
                        : "true"
                    let rawVal = bodyNS.substring(with: pMatch.range(at: 3))
                    if isStringFlag == "false" {
                        let trimmed = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let intVal = Int(trimmed) {
                            args[pName] = intVal
                        } else if let dblVal = Double(trimmed) {
                            args[pName] = dblVal
                        } else if trimmed == "true" {
                            args[pName] = true
                        } else if trimmed == "false" {
                            args[pName] = false
                        } else if let d = trimmed.data(using: .utf8),
                                  let jsonObj = try? JSONSerialization.jsonObject(with: d) {
                            args[pName] = jsonObj
                        } else {
                            args[pName] = rawVal
                        }
                    } else {
                        args[pName] = rawVal
                    }
                }

                let argsJSON: String
                if let d = try? JSONSerialization.data(withJSONObject: args),
                   let s = String(data: d, encoding: .utf8) {
                    argsJSON = s
                } else {
                    argsJSON = "{}"
                }
                calls.append(ToolCallRequest(name: name, arguments: argsJSON))
            }
        }

        // Strip wrapper `<｜DSML｜ calls>...</｜DSML｜ calls>` (closed or truncated) and any stray DSML tags
        var cleaned = input
        let blockPatterns = [
            #"\#(anyTag)(?:function_)?calls\s*>[\s\S]*?(?:\#(closeTag)(?:function_)?calls\s*>|$)"#,
            #"\#(openTag)invoke\b[\s\S]*?(?:\#(closeTag)invoke\s*>|$)"#,
            #"\#(anyTag)[^>]*>"#,
        ]
        for pattern in blockPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let ns = cleaned as NSString
                cleaned = regex.stringByReplacingMatches(
                    in: cleaned,
                    range: NSRange(location: 0, length: ns.length),
                    withTemplate: ""
                )
            }
        }
        return (cleaned, calls)
    }

    // MARK: - Helpers


    private static func escapeControlCharactersInsideStrings(in input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count + 16)
        var inString = false
        var escaped = false

        for ch in input {
            if inString {
                if escaped {
                    result.append(ch)
                    escaped = false
                    continue
                }
                if ch == "\\" {
                    result.append(ch)
                    escaped = true
                    continue
                }
                if ch == "\"" {
                    result.append(ch)
                    inString = false
                    continue
                }
                switch ch {
                case "\n": result.append("\\n")
                case "\r": result.append("\\r")
                case "\t": result.append("\\t")
                default: result.append(ch)
                }
            } else {
                result.append(ch)
                if ch == "\"" { inString = true }
            }
        }
        return result
    }

    private static func stripTrailingCommas(in input: String) -> String {
        let chars = Array(input)
        var out: [Character] = []
        var inString = false
        var escaped = false
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if inString {
                out.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if c == "\"" {
                inString = true
                out.append(c)
                i += 1
                continue
            }

            if c == "," {
                var lookahead = i + 1
                while lookahead < chars.count && chars[lookahead].isWhitespace {
                    lookahead += 1
                }
                if lookahead < chars.count && (chars[lookahead] == "}" || chars[lookahead] == "]") {
                    i += 1
                    continue
                }
            }

            out.append(c)
            i += 1
        }
        return String(out)
    }

    private static func balanceClosers(in input: String) -> String {
        var stack: [Character] = []
        var inString = false
        var escaped = false

        for c in input {
            if inString {
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                continue
            }
            switch c {
            case "\"": inString = true
            case "{": stack.append("}")
            case "[": stack.append("]")
            case "}", "]":
                if stack.last == c { _ = stack.popLast() }
            default: break
            }
        }

        var result = input
        if inString {
            if escaped && result.last == "\\" {
                result.removeLast()
            }
            result.append("\"")
        }
        while let closer = stack.popLast() {
            result.append(closer)
        }
        return result
    }
}
