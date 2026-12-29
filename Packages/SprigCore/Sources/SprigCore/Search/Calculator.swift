import Foundation

/// A sum or a unit conversion typed into Search, with its answer.
public struct Calculation: Equatable, Sendable {
    /// What was typed.
    public var question: String
    /// The answer to read: "1,234.5", "3.1069 mi".
    public var answer: String
    /// The answer to copy: the number alone, without separators.
    public var number: String

    public init(question: String, answer: String, number: String) {
        self.question = question
        self.answer = answer
        self.number = number
    }
}

/// Works out sums ("18*24", "20% of 50", "sqrt(2)") and unit conversions ("5 km in miles").
public enum Calculator {
    /// The answer to `typed`, or nil when it isn't a sum or a conversion. A number alone isn't one.
    public static func answer(_ typed: String, locale: Locale = .autoupdatingCurrent) -> Calculation? {
        let question = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= 200 else { return nil }
        if let conversion = UnitConversion.convert(question) {
            return calculation(question, conversion.value, unit: conversion.symbol, digits: 4, locale: locale)
        }
        // A date, such as 2026-12-27, isn't a sum.
        guard question.wholeMatch(of: /\d{4}-\d{1,2}-\d{1,2}/) == nil else { return nil }
        var sum = Sum(question)
        guard let value = sum.value() else { return nil }
        return calculation(question, value, unit: nil, digits: 10, locale: locale)
    }

    private static func calculation(_ question: String, _ value: Double, unit: String?, digits: Int, locale: Locale) -> Calculation? {
        guard value.isFinite else { return nil }
        // Small answers keep their first digits instead of rounding to 0.
        let isSmall = value != 0 && abs(value) < 0.001
        let precision: NumberFormatStyleConfiguration.Precision = isSmall ? .significantDigits(1...6) : .fractionLength(0...digits)
        // Adding 0 turns -0 into 0.
        let style = FloatingPointFormatStyle<Double>(locale: locale).precision(precision)
        let answer = (value + 0).formatted(style)
        return Calculation(
            question: question,
            answer: unit.map { "\(answer) \($0)" } ?? answer,
            number: (value + 0).formatted(style.grouping(.never))
        )
    }
}

/// Reads a sum from left to right, one precedence level per method.
private struct Sum {
    private enum Token: Equatable {
        case number(Double)
        case symbol(Character)
        case word(String)
    }

    private var tokens: [Token] = []
    private var position = 0
    /// Whether there was anything to work out: a number alone isn't a sum.
    private var hasWork = false
    private var isReadable = true

    init(_ text: String) {
        var rest = Substring(text.lowercased())
        while let next = rest.first {
            if next.isWhitespace {
                rest.removeFirst()
            } else if let match = rest.prefixMatch(of: /(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?(?:e[+-]?\d+)?|\.\d+/) {
                guard let number = Double(match.output.filter { $0 != "," }) else { break }
                tokens.append(.number(number))
                rest = rest[match.range.upperBound...]
            } else if let match = rest.prefixMatch(of: /[a-zπ]+/) {
                tokens.append(.word(String(match.output)))
                rest = rest[match.range.upperBound...]
            } else {
                let symbols: [Character: Character] = ["×": "*", "÷": "/", "−": "-", "–": "-"]
                tokens.append(.symbol(symbols[next] ?? next))
                rest.removeFirst()
            }
        }
        isReadable = rest.isEmpty
    }

    mutating func value() -> Double? {
        // "18*24=" is still being asked.
        if tokens.last == .symbol("=") { tokens.removeLast() }
        guard isReadable, let value = terms(), position == tokens.count, hasWork else { return nil }
        return value
    }

    private var next: Token? { position < tokens.count ? tokens[position] : nil }

    private mutating func take(_ token: Token) -> Bool {
        guard next == token else { return false }
        position += 1
        return true
    }

    /// a + b - c. A percentage is of what comes before it: 100 + 10% is 110.
    private mutating func terms() -> Double? {
        guard var value = factors() else { return nil }
        while true {
            let sign: Double
            if take(.symbol("+")) { sign = 1 } else if take(.symbol("-")) { sign = -1 } else { return value }
            hasWork = true
            let start = position
            guard let term = factors() else { return nil }
            let isPercentage = position == start + 2 && tokens[position - 1] == .symbol("%")
            value += sign * (isPercentage ? value * term : term)
        }
    }

    /// a * b / c, with x and "of" for times.
    private mutating func factors() -> Double? {
        guard var value = signed() else { return nil }
        while true {
            if take(.symbol("*")) || take(.word("x")) || take(.word("of")) {
                hasWork = true
                guard let factor = signed() else { return nil }
                value *= factor
            } else if take(.symbol("/")) {
                hasWork = true
                guard let divisor = signed(), divisor != 0 else { return nil }
                value /= divisor
            } else if take(.word("mod")) {
                hasWork = true
                guard let divisor = signed(), divisor != 0 else { return nil }
                value = value.truncatingRemainder(dividingBy: divisor)
            } else {
                return value
            }
        }
    }

    private mutating func signed() -> Double? {
        if take(.symbol("-")) { return signed().map { -$0 } }
        if take(.symbol("+")) { return signed() }
        return power()
    }

    /// a ^ b, from the right, so 2^3^2 is 2^9. It binds tighter than a minus before it.
    private mutating func power() -> Double? {
        guard let base = percentage() else { return nil }
        guard take(.symbol("^")) else { return base }
        hasWork = true
        return signed().map { pow(base, $0) }
    }

    private mutating func percentage() -> Double? {
        guard var value = atom() else { return nil }
        while take(.symbol("%")) {
            hasWork = true
            value /= 100
        }
        return value
    }

    private mutating func atom() -> Double? {
        guard let token = next else { return nil }
        position += 1
        switch token {
        case .number(let number):
            return number
        case .symbol("("):
            guard let value = terms(), take(.symbol(")")) else { return nil }
            return value
        case .word("pi"), .word("π"):
            hasWork = true
            return .pi
        case .word(let name):
            guard let function = Self.functions[name], take(.symbol("(")), let value = terms(), take(.symbol(")")) else { return nil }
            hasWork = true
            return function(value)
        case .symbol:
            return nil
        }
    }

    private static let functions: [String: @Sendable (Double) -> Double] = [
        "sqrt": { $0.squareRoot() }, "abs": { abs($0) }, "round": { $0.rounded() },
        "sin": { sin($0) }, "cos": { cos($0) }, "tan": { tan($0) },
        "ln": { log($0) }, "log": { log10($0) },
    ]
}

/// "5 km in miles", "72f to c": a number and its unit, then the unit to turn it into. The factors
/// are the units' exact definitions; Foundation's `Dimension` rounds them, which shows.
private enum UnitConversion {
    static func convert(_ text: String) -> (value: Double, symbol: String)? {
        guard let match = text.lowercased().wholeMatch(of: /(-?[\d,]*\.?\d+)\s*([a-z°"'\/²³0-9 ]+?)\s+(?:in|to|as|into)\s+([a-z°"'\/²³0-9 ]+)/),
              let number = Double(match.1.filter { $0 != "," }),
              let from = units[String(match.2)], let to = units[String(match.3)],
              from.kind == to.kind
        else { return nil }
        return ((number * from.factor + from.offset - to.offset) / to.factor, to.symbol)
    }

    private enum Kind {
        case length, mass, temperature, volume, speed, area, time, data, angle, energy
    }

    /// A unit: `factor` of the kind's base unit, plus `offset` for temperatures.
    private struct Unit {
        var kind: Kind
        var symbol: String
        var factor: Double
        var offset: Double = 0
    }

    /// The units by every name they can be typed with.
    private static let units: [String: Unit] = {
        let named: [(Unit, [String])] = [
            (Unit(kind: .length, symbol: "mm", factor: 0.001), ["mm", "millimetre", "millimeter"]),
            (Unit(kind: .length, symbol: "cm", factor: 0.01), ["cm", "centimetre", "centimeter"]),
            (Unit(kind: .length, symbol: "m", factor: 1), ["m", "metre", "meter"]),
            (Unit(kind: .length, symbol: "km", factor: 1000), ["km", "kilometre", "kilometer"]),
            (Unit(kind: .length, symbol: "in", factor: 0.0254), ["in", "\"", "inch", "inches"]),
            (Unit(kind: .length, symbol: "ft", factor: 0.3048), ["ft", "'", "foot", "feet"]),
            (Unit(kind: .length, symbol: "yd", factor: 0.9144), ["yd", "yard"]),
            (Unit(kind: .length, symbol: "mi", factor: 1609.344), ["mi", "mile"]),
            (Unit(kind: .length, symbol: "nmi", factor: 1852), ["nmi", "nautical mile"]),
            (Unit(kind: .mass, symbol: "mg", factor: 0.001), ["mg", "milligram"]),
            (Unit(kind: .mass, symbol: "g", factor: 1), ["g", "gram"]),
            (Unit(kind: .mass, symbol: "kg", factor: 1000), ["kg", "kilo", "kilogram"]),
            (Unit(kind: .mass, symbol: "t", factor: 1_000_000), ["t", "tonne"]),
            (Unit(kind: .mass, symbol: "oz", factor: 28.349523125), ["oz", "ounce"]),
            (Unit(kind: .mass, symbol: "lb", factor: 453.59237), ["lb", "lbs", "pound"]),
            (Unit(kind: .mass, symbol: "st", factor: 6350.29318), ["st", "stone"]),
            (Unit(kind: .temperature, symbol: "°C", factor: 1, offset: 273.15), ["c", "°c", "celsius"]),
            (Unit(kind: .temperature, symbol: "°F", factor: 5 / 9, offset: 459.67 * 5 / 9), ["f", "°f", "fahrenheit"]),
            (Unit(kind: .temperature, symbol: "K", factor: 1), ["k", "kelvin"]),
            (Unit(kind: .volume, symbol: "mL", factor: 0.001), ["ml", "millilitre", "milliliter"]),
            (Unit(kind: .volume, symbol: "L", factor: 1), ["l", "litre", "liter"]),
            (Unit(kind: .volume, symbol: "m³", factor: 1000), ["m3", "m³", "cubic metre", "cubic meter"]),
            // US kitchen and fuel measures.
            (Unit(kind: .volume, symbol: "US tsp", factor: 0.00492892159375), ["tsp", "teaspoon"]),
            (Unit(kind: .volume, symbol: "US tbsp", factor: 0.01478676478125), ["tbsp", "tablespoon"]),
            (Unit(kind: .volume, symbol: "US fl oz", factor: 0.0295735295625), ["fl oz", "floz", "fluid ounce"]),
            (Unit(kind: .volume, symbol: "US cups", factor: 0.2365882365), ["cup"]),
            (Unit(kind: .volume, symbol: "US pt", factor: 0.473176473), ["pt", "pint"]),
            (Unit(kind: .volume, symbol: "US gal", factor: 3.785411784), ["gal", "gallon"]),
            (Unit(kind: .speed, symbol: "m/s", factor: 1), ["m/s"]),
            (Unit(kind: .speed, symbol: "km/h", factor: 1 / 3.6), ["km/h", "kmh", "kph"]),
            (Unit(kind: .speed, symbol: "mph", factor: 0.44704), ["mph"]),
            (Unit(kind: .speed, symbol: "kn", factor: 1852.0 / 3600), ["kn", "knot"]),
            (Unit(kind: .area, symbol: "m²", factor: 1), ["m2", "m²", "sqm", "square metre", "square meter"]),
            (Unit(kind: .area, symbol: "km²", factor: 1_000_000), ["km2", "km²", "square kilometre", "square kilometer"]),
            (Unit(kind: .area, symbol: "ft²", factor: 0.09290304), ["ft2", "ft²", "sqft", "square feet", "square foot"]),
            (Unit(kind: .area, symbol: "acres", factor: 4046.8564224), ["ac", "acre"]),
            (Unit(kind: .area, symbol: "ha", factor: 10_000), ["ha", "hectare"]),
            (Unit(kind: .time, symbol: "ms", factor: 0.001), ["ms", "millisecond"]),
            (Unit(kind: .time, symbol: "s", factor: 1), ["s", "sec", "secs", "second"]),
            (Unit(kind: .time, symbol: "min", factor: 60), ["min", "mins", "minute"]),
            (Unit(kind: .time, symbol: "hr", factor: 3600), ["h", "hr", "hrs", "hour"]),
            (Unit(kind: .time, symbol: "days", factor: 86_400), ["d", "day", "days"]),
            (Unit(kind: .time, symbol: "weeks", factor: 604_800), ["wk", "week"]),
            (Unit(kind: .data, symbol: "bytes", factor: 1), ["b", "byte"]),
            (Unit(kind: .data, symbol: "kB", factor: 1e3), ["kb", "kilobyte"]),
            (Unit(kind: .data, symbol: "MB", factor: 1e6), ["mb", "megabyte"]),
            (Unit(kind: .data, symbol: "GB", factor: 1e9), ["gb", "gigabyte"]),
            (Unit(kind: .data, symbol: "TB", factor: 1e12), ["tb", "terabyte"]),
            (Unit(kind: .data, symbol: "KiB", factor: 1024), ["kib", "kibibyte"]),
            (Unit(kind: .data, symbol: "MiB", factor: 1_048_576), ["mib", "mebibyte"]),
            (Unit(kind: .data, symbol: "GiB", factor: 1_073_741_824), ["gib", "gibibyte"]),
            (Unit(kind: .angle, symbol: "°", factor: .pi / 180), ["deg", "degree"]),
            (Unit(kind: .angle, symbol: "rad", factor: 1), ["rad", "radian"]),
            (Unit(kind: .energy, symbol: "J", factor: 1), ["j", "joule"]),
            (Unit(kind: .energy, symbol: "kJ", factor: 1000), ["kj", "kilojoule"]),
            (Unit(kind: .energy, symbol: "cal", factor: 4.184), ["cal", "calorie"]),
            (Unit(kind: .energy, symbol: "kcal", factor: 4184), ["kcal", "kilocalorie"]),
            (Unit(kind: .energy, symbol: "kWh", factor: 3_600_000), ["kwh", "kilowatt hour"]),
        ]
        var units: [String: Unit] = [:]
        for (unit, names) in named {
            for name in names {
                units[name] = unit
                // Plurals of the written-out names.
                if name.count > 3, !name.hasSuffix("s") { units[name + "s"] = unit }
            }
        }
        return units
    }()
}
