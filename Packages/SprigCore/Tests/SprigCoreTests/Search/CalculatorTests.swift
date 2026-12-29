import Foundation
import Testing
import SprigCore

@Suite struct CalculatorTests {
    private func answer(_ typed: String) -> String? {
        Calculator.answer(typed, locale: Locale(identifier: "en_AU"))?.answer
    }

    @Test(arguments: [
        ("18*24", "432"),
        ("18 x 24", "432"),
        ("18×24=", "432"),
        ("2+3*4", "14"),
        ("(2+3)*4", "20"),
        ("10/4", "2.5"),
        ("0.1+0.2", "0.3"),
        ("1,200 * 3", "3,600"),
        ("-3^2", "-9"),
        ("2^3^2", "512"),
        ("20% of 50", "10"),
        ("100 + 10%", "110"),
        ("80 - 25%", "60"),
        ("sqrt(16) + 1", "5"),
        ("2*pi", "6.2831853072"),
        ("17 mod 5", "2"),
        ("1/8000", "0.000125"),
    ])
    func worksOutSums(typed: String, expected: String) {
        #expect(answer(typed) == expected)
    }

    @Test(arguments: [
        ("5 km in miles", "3.1069 mi"),
        ("5km to mi", "3.1069 mi"),
        ("72f to c", "22.2222 °C"),
        ("10 cm in in", "3.937 in"),
        ("2 hours in minutes", "120 min"),
        ("3 days in hours", "72 hr"),
        ("1,500 g to kg", "1.5 kg"),
        ("-40 c to f", "-40 °F"),
        ("100 km/h in mph", "62.1371 mph"),
        ("1000 miles in km", "1,609.344 km"),
        ("1 stone in kg", "6.3503 kg"),
        ("2 gallons in litres", "7.5708 L"),
    ])
    func convertsUnits(typed: String, expected: String) {
        #expect(answer(typed) == expected)
    }

    @Test(arguments: [
        "", "2026", "2026-12-27", "calendar", "3 apples", "5 km in kg", "1/0", "2+", "(2+3", "pages", "week 4", "e", "x",
    ])
    func leavesEverythingElseAlone(typed: String) {
        #expect(answer(typed) == nil)
    }

    @Test func theNumberToCopyHasNoSeparatorsOrUnit() {
        let au = Locale(identifier: "en_AU")
        #expect(Calculator.answer("1200*3", locale: au)?.number == "3600")
        #expect(Calculator.answer("5 km in m", locale: au)?.number == "5000")
    }
}
