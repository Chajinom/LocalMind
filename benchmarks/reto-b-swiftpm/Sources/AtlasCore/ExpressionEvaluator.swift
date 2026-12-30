import Foundation

public enum ExpressionError: Error, Equatable, Sendable {
    case emptyExpression
    case unexpectedToken(String)
    case unknownVariable(String)
    case unknownFunction(String)
    case divisionByZero
}

/// Small arithmetic evaluator used by mission planning.
///
/// TODO(RETO): this implementation is intentionally incomplete in the pilot seed.
public struct ExpressionEvaluator: Sendable {
    private enum Token: Equatable {
        case number(Double)
        case identifier(String)
        case plus, minus, star, slash
        case leftParen, rightParen, comma
    }

    public init() {}

    public func evaluate(_ expression: String, variables: [String: Double] = [:]) throws -> Double {
        let tokens = try tokenize(expression)
        guard !tokens.isEmpty else { throw ExpressionError.emptyExpression }
        var parser = Parser(tokens: tokens, variables: variables)
        let value = try parser.parseFlatExpression()
        guard parser.isAtEnd else { throw ExpressionError.unexpectedToken(parser.peekDescription) }
        return value
    }

    private func tokenize(_ input: String) throws -> [Token] {
        var out: [Token] = []
        var i = input.startIndex
        while i < input.endIndex {
            let ch = input[i]
            if ch.isWhitespace {
                i = input.index(after: i)
                continue
            }
            switch ch {
            case "+": out.append(.plus); i = input.index(after: i)
            case "-": out.append(.minus); i = input.index(after: i)
            case "*": out.append(.star); i = input.index(after: i)
            case "/": out.append(.slash); i = input.index(after: i)
            case "(": out.append(.leftParen); i = input.index(after: i)
            case ")": out.append(.rightParen); i = input.index(after: i)
            case ",": out.append(.comma); i = input.index(after: i)
            case "0"..."9", ".":
                var end = i
                var sawDot = ch == "."
                while end < input.endIndex {
                    let c = input[end]
                    if c.isNumber {
                        end = input.index(after: end)
                    } else if c == ".", !sawDot {
                        sawDot = true
                        end = input.index(after: end)
                    } else {
                        break
                    }
                }
                guard let n = Double(String(input[i..<end])) else {
                    throw ExpressionError.unexpectedToken(String(input[i..<end]))
                }
                out.append(.number(n))
                i = end
            default:
                if ch.isLetter || ch == "_" {
                    var end = i
                    while end < input.endIndex {
                        let c = input[end]
                        if c.isLetter || c.isNumber || c == "_" {
                            end = input.index(after: end)
                        } else {
                            break
                        }
                    }
                    out.append(.identifier(String(input[i..<end])))
                    i = end
                } else {
                    throw ExpressionError.unexpectedToken(String(ch))
                }
            }
        }
        return out
    }

    private struct Parser {
        let tokens: [Token]
        let variables: [String: Double]
        var index = 0

        var isAtEnd: Bool { index >= tokens.count }
        var peekDescription: String {
            guard index < tokens.count else { return "EOF" }
            return String(describing: tokens[index])
        }

        mutating func consume() -> Token? {
            guard index < tokens.count else { return nil }
            defer { index += 1 }
            return tokens[index]
        }

        /// BUG RETO #1: all operators are evaluated left-to-right here, ignoring arithmetic precedence.
        mutating func parseFlatExpression() throws -> Double {
            var lhs = try parseTerm()
            while index < tokens.count {
                guard let op = tokens[index] as? Token, [Token.plus, .minus, .star, .slash].contains(op) else { break }
                _ = consume()
                let rhs = try parseTerm()
                switch op {
                case .plus: lhs += rhs
                case .minus: lhs -= rhs
                case .star: lhs *= rhs
                case .slash:
                    guard rhs != 0 else { throw ExpressionError.divisionByZero }
                    lhs /= rhs
                default: throw ExpressionError.unexpectedToken(String(describing: op))
                }
            }
            return lhs
        }

        mutating func parseTerm() throws -> Double {
            guard let token = consume() else { throw ExpressionError.unexpectedToken("EOF") }
            switch token {
            case .number(let n):
                return n
            case .identifier(let name):
                if index < tokens.count, tokens[index] == .leftParen {
                    _ = consume()
                    var args: [Double] = []
                    if index < tokens.count, tokens[index] != .rightParen {
                        args.append(try parseFlatExpression())
                        while index < tokens.count, tokens[index] == .comma {
                            _ = consume()
                            args.append(try parseFlatExpression())
                        }
                    }
                    guard consume() == .rightParen else { throw ExpressionError.unexpectedToken("expected )") }
                    guard args.count == 2 else { throw ExpressionError.unexpectedToken("\(name) requires 2 arguments") }
                    switch name {
                    case "min": return max(args[0], args[1]) // BUG RETO #2: inverted
                    case "max": return min(args[0], args[1]) // BUG RETO #2: inverted
                    default: throw ExpressionError.unknownFunction(name)
                    }
                }
                guard let value = variables[name] else { throw ExpressionError.unknownVariable(name) }
                return value
            case .leftParen:
                let value = try parseFlatExpression()
                guard consume() == .rightParen else { throw ExpressionError.unexpectedToken("expected )") }
                return value
            case .minus:
                // BUG RETO #3: unary minus forgets the sign.
                return try parseTerm()
            default:
                throw ExpressionError.unexpectedToken(String(describing: token))
            }
        }
    }
}
