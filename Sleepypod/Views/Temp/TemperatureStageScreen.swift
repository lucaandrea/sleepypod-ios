import Charts
import SwiftUI

struct TemperatureStageScreen: View {
    @Environment(DeviceManager.self) private var device
    @Environment(SettingsManager.self) private var settings
    @Environment(ScheduleManager.self) private var schedules
    @Environment(SensorStreamService.self) private var sensor
    @Environment(UserProfile.self) private var profile
    @Environment(CurveWorkspace.self) private var curves
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("ownerConnectionRevision") private var ownerRevision = ""
    @AppStorage("podURL") private var podURL = ""
    @AppStorage("podIPAddress") private var podIP = ""
    @AppStorage("apiBackend") private var backend = ""
    @State private var history = TemperatureHistoryWorkspace()
    private var historyScope: String { "\(backend)|\(podURL)|\(podIP)|\(ownerRevision)" }
    @State private var cameraReset = 0
    @State private var sceneSelection: Side?
    @State private var previewFraction: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let timeline = TemperatureTimeline(schedules: schedules.error == nil ? schedules.schedules : nil, timezone: settings.timeZone, now: context.date)
            let previewDate = previewFraction.map { timeline.date(at: $0) }
            let stale = !SensorObservation.fresh(sensor.bedTempUpdatedAt, age: ThermalBedCard.staleSeconds, now: context.date)
            let left = values(for: .left, timeline: timeline, date: previewDate, stale: stale)
            let right = values(for: .right, timeline: timeline, date: previewDate, stale: stale)
            DuoWorkspaceLayout {
                VStack(spacing: 18) {
                    TemperatureNoticesView()
                    sideLayout {
                        sideLabel(.left, preview: previewDate.map { previewState(.left, timeline: timeline, at: $0) })
                        sideLabel(.right, preview: previewDate.map { previewState(.right, timeline: timeline, at: $0) })
                    }
                    ZStack(alignment: .bottomTrailing) {
                        ThermalBedSceneView(left: left, right: right, interactive: true,
                                            selectedSide: sceneSelection,
                                            autoReturn: profile.stageAutoReturn, resetCamera: cameraReset) { side in
                            selectScene(side)
                        }
                        .frame(height: 310)
                        .accessibilityLabel("Interactive mattress")
                        .accessibilityHint("Drag sideways to rotate. Drag with two fingers to tilt. Pinch to zoom. Select a side using the buttons above. Tap it again to clear the selection.")
                        Button("Reset view", systemImage: "arrow.counterclockwise") { sceneSelection = nil; cameraReset += 1 }
                            .font(.caption).buttonStyle(.bordered).padding(8)
                    }
                    .background(Theme.card).clipShape(RoundedRectangle(cornerRadius: 24))
                    ZStack {
                        VStack(spacing: 18) {
                            if profile.stageZones == .always || (profile.stageZones == .selected && sceneSelection != nil) {
                                zoneReadings(left: left, right: right)
                                Text(stale ? "Measured regions · no fresh readings" : "Measured regions · outer, center, inner on each side")
                                    .font(.caption2).foregroundStyle(Theme.text3)
                            }
                            TempControlsView()
                            TemperatureOwnershipView()
                        }
                        .opacity(previewDate == nil ? 1 : 0)
                        .disabled(previewDate != nil)
                        .accessibilityHidden(previewDate != nil)
                        if previewDate != nil {
                            VStack(spacing: 12) {
                                Label("Schedule preview", systemImage: "clock").font(.subheadline.weight(.semibold))
                                Text("Saved targets and current Run Once only. Autopilot decisions are not predicted. Live sensor colors return when you leave preview.")
                                    .font(.footnote).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                                Button("Back to live") { previewFraction = nil }
                                    .buttonStyle(.borderedProminent).tint(Theme.text1).foregroundStyle(Theme.background)
                            }
                        }
                    }
                }
            } context: {
                VStack(spacing: 18) {
                    TonightOverview()
                    timelineCard(timeline, preview: previewDate)
                    if APIBackend.current != .freeSleep { NextAlarmCard(side: settings.contextSide(selected: device.selectedSide.primarySide)) }
                    if APIBackend.current != .freeSleep { TemperatureContextCards(side: settings.contextSide(selected: device.selectedSide.primarySide)) }
                }
            } refresh: { await device.fetchStatus(); await schedules.fetchSchedules() }
        }
        .task(id: "\(historyScope)|\(scenePhase)") {
            history.reset()
            guard scenePhase == .active, APIBackend.current != .freeSleep else { return }
            let client: any TemperatureHistoryClient
            if APIBackend.current.isDemo { client = DemoTemperatureHistoryClient(sessions: curves.sessions) }
            else if let transport = try? CoreRESTClient.configured() { client = CoreTemperatureHistoryClient(transport: transport) }
            else { return }
            while !Task.isCancelled {
                let timeline = TemperatureTimeline(schedules: schedules.error == nil ? schedules.schedules : nil, timezone: settings.timeZone)
                await history.load(client: client, range: timeline.range)
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    private var sideLayout: AnyLayout { typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10)) }
    private var zoneLayout: AnyLayout { typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8)) }

    private func previewState(_ side: Side, timeline: TemperatureTimeline, at date: Date) -> TemperatureTimeline.State {
        if APIBackend.current != .freeSleep {
            guard let observed = history.observedAt, (0..<90).contains(Date.now.timeIntervalSince(observed)),
                  let result = history.result, result.sessions[side]?.error == nil else { return .init() }
            if let session = result.sessions[side]?.value {
                let points = TemperatureHistory.runOnce(session, side: side, timezone: settings.timeZone)
                guard !points.isEmpty else { return .init() }
                if let target = TemperatureHistory.runOnceTarget(points, at: date) { return .init(temperature: Int(target.rounded()), powered: true) }
            }
        }
        return timeline.state(for: side, at: date)
    }

    private func values(for side: Side, timeline: TemperatureTimeline, date: Date?, stale: Bool) -> [Double?] {
        if let date {
            let state = previewState(side, timeline: timeline, at: date)
            let value = state.powered == false ? nil : state.temperature.map(Double.init)
            return Array(repeating: value, count: 3)
        }
        return stale ? ThermalZones.none : ThermalZones.fahrenheit(side == .left ? sensor.leftTemps : sensor.rightTemps)
    }

    private func sideLabel(_ side: Side, preview: TemperatureTimeline.State?) -> some View {
        let status = device.deviceStatus?.status(for: side)
        let target = preview == nil ? status?.targetTemperatureF : preview?.temperature
        let selected = sceneSelection != nil && (device.isLinked || sceneSelection == side)
        return Button {
            selectScene(side)
        } label: {
            VStack(spacing: 5) {
                Text(settings.sideName(for: side)).font(.subheadline.weight(.semibold))
                Text(target.map { profile.temperatureDisplay.text($0, unit: settings.temperatureFormat) } ?? "—")
                    .font(.mono(30, weight: .light, relativeTo: .title))
                Text(stateWord(status: status, preview: preview)).font(.mono(10, relativeTo: .caption2))
                    .foregroundStyle(Theme.text2)
            }.frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(selected ? Theme.card : Theme.background)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(selected ? Theme.text2 : Theme.track, lineWidth: 1))
        }.buttonStyle(.plain).accessibilityLabel("Select \(settings.sideName(for: side))")
            .accessibilityValue(target.map { profile.temperatureDisplay.text($0, unit: settings.temperatureFormat, includeUnit: true) } ?? "Unknown")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
    /// Scene inspection is separate from the control side; clearing it never changes a target.
    private func selectScene(_ side: Side?) {
        sceneSelection = side == sceneSelection ? nil : side
        if let side, !device.isLinked { device.selectSide(side == .left ? .left : .right) }
    }
    private func stateWord(status: SideStatus?, preview: TemperatureTimeline.State?) -> String {
        if let preview { return preview.powered == false ? "SCHEDULED OFF" : "PLANNED TARGET" }
        guard let status else { return "UNAVAILABLE" }
        guard status.isOn else { return "OFF" }
        guard let target = status.targetTemperatureF, let bed = status.currentTemperatureF else { return "ON" }
        return TemperatureConversion.stateWord(target: target, bed: bed, isOn: true)
    }
    private func zoneReadings(left: [Double?], right: [Double?]) -> some View {
        VStack(spacing: 8) {
            ForEach(Side.allCases.filter { profile.stageZones == .always || (sceneSelection != nil && (device.isLinked || sceneSelection == $0)) }) { side in
                let readings = side == .left ? left : right
                zoneLayout {
                    ForEach(0..<3, id: \.self) { index in
                        let value = readings[index]
                        VStack(spacing: 5) {
                            Text(value.map { TemperatureConversion.displayTemp(Int($0.rounded()), format: settings.temperatureFormat.degreeUnit) } ?? "—")
                                .font(.mono(16, relativeTo: .subheadline))
                            Text("\(side == .left ? "L" : "R") \(["outer", "center", "inner"][index])")
                                .font(.caption2)
                        }.frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(TempRamp.color(value).opacity(0.35)).clipShape(RoundedRectangle(cornerRadius: 12))
                            .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
    private func timelineCard(_ timeline: TemperatureTimeline, preview: Date?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())) {
                Eyebrow("TONIGHT")
                if !typeSize.isAccessibilitySize { Spacer() }
                if let preview { Text(clock(preview)).font(.mono(13, relativeTo: .caption)) }
                else { Label("Live", systemImage: "circle.fill").font(.caption).foregroundStyle(Theme.green) }
            }
            Chart {
                ForEach(Side.allCases) { side in
                    ForEach(timeline.samples(for: side)) { sample in
                        LineMark(x: .value("Time", sample.date), y: .value("°F", sample.temperature), series: .value("Side", side.rawValue))
                            .lineStyle(StrokeStyle(lineWidth: 2, dash: side == .left ? [] : [5, 4]))
                            .foregroundStyle(side == .left ? Theme.cool : Theme.warm)
                    }
                    if let session = history.result?.sessions[side]?.value {
                        ForEach(TemperatureHistory.runOnce(session, side: side, timezone: settings.timeZone)) { point in
                            LineMark(x: .value("Time", point.date), y: .value("°F", point.temperature), series: .value("Source", "Run Once \(side.rawValue)"))
                                .interpolationMethod(.stepEnd).foregroundStyle(Theme.violet).lineStyle(.init(lineWidth: 2, dash: [3, 3]))
                        }
                    }
                }
                if let preview { RuleMark(x: .value("Preview", preview)).foregroundStyle(Theme.text1) }
            }
            .chartXScale(domain: timeline.range).chartYScale(domain: 55...110).chartXAxis(.hidden)
            .chartYAxis(.hidden).frame(height: 80)
            .accessibilityLabel("Saved temperature schedule, left in blue and right in warm tones")
            HStack(spacing: 18) {
                Label(settings.leftName, systemImage: "minus").foregroundStyle(Theme.cool)
                Label(settings.rightName, systemImage: "ellipsis").foregroundStyle(Theme.warm)
            }.font(.caption2)
            Slider(value: Binding(get: { previewFraction ?? 0 }, set: { previewFraction = $0 }), in: 0...1)
                .accessibilityLabel("Preview tonight's schedule").accessibilityValue(preview.map(clock) ?? "Live")
                .disabled(schedules.schedules == nil || schedules.error != nil)
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())) {
                Text(typeSize.isAccessibilitySize ? "Start · \(clock(timeline.range.lowerBound))" : clock(timeline.range.lowerBound))
                if !typeSize.isAccessibilitySize { Spacer() }
                Text(typeSize.isAccessibilitySize ? "End · \(clock(timeline.range.upperBound))" : clock(timeline.range.upperBound))
            }.font(.mono(11, relativeTo: .caption2)).foregroundStyle(Theme.text2)
            Text("Drag to preview · \(settings.timeZone)").font(.caption2).foregroundStyle(Theme.text3)
            if APIBackend.current != .freeSleep {
                Text("Violet dashes show Run Once at the last history read. Recorded power and in-bed intervals appear below; gaps are not filled.").font(.caption).foregroundStyle(Theme.text2)
                ForEach(Side.allCases) { side in
                    Text(settings.sideName(for: side)).font(.subheadline)
                    TemperatureActivityRows(result: history.result, side: side, range: timeline.range, observedAt: history.observedAt ?? .now, selected: preview, timelines: [timeline])
                }
            }
            if let error = schedules.error { Text("Saved schedules unavailable: \(error)").font(.footnote).foregroundStyle(Theme.amber) }
            else if schedules.schedules == nil { Text("No schedule loaded.").font(.footnote).foregroundStyle(Theme.text2) }
        }.cardStyle()
    }
    private func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.timeZone = TimeZone(identifier: settings.timeZone)
        return formatter.string(from: date)
    }
}
