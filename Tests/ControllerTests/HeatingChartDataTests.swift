//
//  HeatingChartDataTests.swift
//  ControllerTests
//

@testable import Controller
import Foundation
import HAModels
import Testing

@Suite("HeatingChartData")
struct HeatingChartDataTests {
    private func sample(_ minute: Int, ist: Double?, plan: Double? = 21, valves: [Double?] = [nil]) -> HeatingSample {
        HeatingSample(date: Date(timeIntervalSince1970: Double(minute) * 60), ist: ist, sollPlan: plan, valves: valves)
    }

    @Test("a missing actual value splits the line into runs")
    func gapSplitsRuns() {
        let runs = HeatingChartData.istRuns([sample(0, ist: 20), sample(5, ist: 20.5), sample(10, ist: nil), sample(15, ist: 21)])
        #expect(runs.map(\.count) == [2, 1])
    }

    @Test("valve runs follow one radiator and split while it is silent")
    func valveRuns() {
        let samples = [sample(0, ist: 20, valves: [10, 50]), sample(5, ist: 20, valves: [nil, 60]), sample(10, ist: 20, valves: [30, 70])]
        #expect(HeatingChartData.valveRuns(samples, radiator: 0).map(\.count) == [1, 1])
        #expect(HeatingChartData.valveRuns(samples, radiator: 1).map(\.count) == [3])
    }

    @Test("gap segments change at the comfort band edges and close without a hole")
    func gapSegmentsPerColour() {
        let samples = [sample(0, ist: 20.8), sample(5, ist: 21.2), sample(10, ist: 19.0), sample(15, ist: 19.0)]
        let segments = HeatingChartData.gapSegments(samples)
        #expect(segments.map(\.band) == [.ok, .tooCold])
        #expect(segments[0].points.count == 3)
        #expect(segments[1].points.count == 2)
        #expect(segments[0].points.last?.date == segments[1].points.first?.date)
    }

    @Test("a sample without plan or actual value ends the gap segment")
    func gapSegmentsStopAtGaps() {
        let samples = [sample(0, ist: 20), sample(5, ist: 20), sample(10, ist: nil), sample(15, ist: 20), sample(20, ist: 20)]
        #expect(HeatingChartData.gapSegments(samples).count == 2)
    }

    @Test("a room without any actual value still draws its plan line")
    func planWithoutIst() {
        #expect(HeatingChartData.planRuns([sample(0, ist: nil), sample(5, ist: nil)]).count == 1)
        #expect(HeatingChartData.planRuns([sample(0, ist: 20), sample(5, ist: nil)]).count == 1)
    }

    @Test("window and fireplace become off periods clamped to the domain; a running one lasts to its end")
    func offPeriods() {
        let at = { (minute: Int) in Date(timeIntervalSince1970: Double(minute) * 60) }
        let events = [
            HeatingEvent(source: .window, title: "Fenster offen", reason: "", start: at(-10), end: at(10)),
            HeatingEvent(source: .plan, title: "Plan", reason: "", start: at(15)),
            HeatingEvent(source: .fireplace, title: "Kamin an", reason: "", start: at(30))
        ]
        let periods = HeatingChartData.offPeriods(events, in: at(0)...at(60))
        #expect(periods.map(\.source) == [.window, .fireplace])
        #expect(periods.map(\.range) == [at(0)...at(10), at(30)...at(60)])
        #expect(HeatingChartData.offPeriod(at: at(5), in: periods)?.source == .window)
        #expect(HeatingChartData.offPeriod(at: at(20), in: periods) == nil)
    }

    @Test("the plan line and the gap break where the radiators were off")
    func planBreaksInOffPeriod() {
        let samples = (0..<6).map { sample($0 * 5, ist: 19) }
        let window = HeatingEvent(source: .window, title: "Fenster offen", reason: "", start: samples[2].date, end: samples[3].date)
        let off = HeatingChartData.offPeriods([window], in: HeatingChartData.timeDomain(samples))
        #expect(HeatingChartData.planRuns(samples, off: off).map(\.count) == [2, 2])
        #expect(HeatingChartData.gapSegments(samples, off: off).count == 2)
    }

    @Test("a bar near zero is at least a pill high, clipped at the scale, and keeps its sign")
    func barExtent() {
        let zero = HeatingChartData.barExtent(forDelta: 0)
        #expect(zero.upperBound - zero.lowerBound >= HeatingChartData.minimumBarHeight)
        #expect(zero.lowerBound < 0 && zero.upperBound > 0)
        let small = HeatingChartData.barExtent(forDelta: 0.2)
        #expect(small.lowerBound == 0 || small.lowerBound < 0.2)
        #expect(small.upperBound >= 0.2)
        #expect(small.upperBound - small.lowerBound >= HeatingChartData.minimumBarHeight)
        #expect(HeatingChartData.barExtent(forDelta: -3.7) == -3.0...0)
        #expect(HeatingChartData.barExtent(forDelta: 5) == 0...3.0)
        #expect(HeatingChartData.barExtent(forDelta: -1.2) == -1.2...0)
    }

    @Test("weekday labels are short names in the given locale")
    func weekday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin").unwrapped
        let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 0)).unwrapped
        #expect(HeatingFormat.weekday(monday, calendar: calendar, locale: Locale(identifier: "de_DE")) == "Mo.")
        #expect(HeatingFormat.weekday(monday, calendar: calendar, locale: Locale(identifier: "en_US")) == "Mon")
    }

    @Test("the crosshair snaps to the nearest sample")
    func nearest() {
        let samples = [sample(0, ist: 20), sample(5, ist: 21)]
        #expect(HeatingChartData.nearest(to: Date(timeIntervalSince1970: 200), in: samples)?.ist == 21)
    }

    @Test("the temperature domain is at least two kelvin high")
    func domain() {
        let domain = HeatingChartData.temperatureDomain([sample(0, ist: 20, plan: 20)])
        #expect(domain.upperBound - domain.lowerBound >= 2)
    }

    @Test("the comfort band is plus minus half a kelvin, edges included")
    func bandEdges() {
        #expect(HeatingComfort(delta: -0.5) == .ok)
        #expect(HeatingComfort(delta: 0.5) == .ok)
        #expect(HeatingComfort(delta: -0.51) == .tooCold)
        #expect(HeatingComfort(delta: 0.51) == .tooWarm)
    }

    @Test("German numbers use the decimal comma and a real minus")
    func formattingGerman() {
        let germanLocale = Locale(identifier: "de_DE")
        #expect(HeatingFormat.degrees(21.5, locale: germanLocale) == "21,5°")
        #expect(HeatingFormat.kelvin(1.24, locale: germanLocale) == "+1,2 K")
        #expect(HeatingFormat.kelvin(-0.8, locale: germanLocale) == "−0,8 K")
        #expect(HeatingFormat.kelvin(0.02, locale: germanLocale) == "±0,0 K")
    }

    @Test("English numbers use the decimal point")
    func formattingEnglish() {
        let englishLocale = Locale(identifier: "en_US")
        #expect(HeatingFormat.degrees(21.5, locale: englishLocale) == "21.5°")
        #expect(HeatingFormat.kelvin(1.24, locale: englishLocale) == "+1.2 K")
        #expect(HeatingFormat.kelvin(-0.8, locale: englishLocale) == "−0.8 K")
        #expect(HeatingFormat.kelvin(0.02, locale: englishLocale) == "±0.0 K")
        #expect(HeatingFormat.percent(45.4, locale: englishLocale) == "45%")
    }
}
