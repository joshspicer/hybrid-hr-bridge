import Foundation

/// Airport weather for the At a Glance face's right subdial: the airport, its flight category and the
/// observation time. Fetched from aviationweather.gov (Services/AviationWeather.swift):
/// * when At a Glance asks (`wx_refresh`): every `settings.aviation.refreshMinutes` (sent as `poll`), and
///   every few minutes once its report is out of date. A request from the watch wakes the app, so this
///   works in the background, where iOS runs no timers;
/// * while the app is open, on the same interval (`aviationPolling`);
/// * on connect, in background app refresh (when iOS allows), and on "Refresh now";
/// * only sent to the watch when it changes (`updateWatchFace` dedupes).
/// METARs are issued about hourly; checking more often catches specials (SPECI), issued when conditions
/// change quickly.
extension AppModel {
    /// The face's `wx` value: what it needs to ask for reports on time (the pill's text is in `facePills`).
    func aviationWatchStatus() -> [String: Any] {
        let a = settings.aviation
        guard a.enabled, let id = AviationWeather.normalized(a.airport) else { return [:] }
        guard let report = aviationReport(for: id) else { return ["apt": id, "poll": a.refreshMinutes * 60] }
        return report.watchJSON.merging(["poll": a.refreshMinutes * 60]) { $1 }
    }

    func aviationReport(for id: String) -> AviationReport? {
        settings.aviationReport.flatMap { $0.airport == id ? $0 : nil }
    }

    /// The configured airport's runway ends, if fetched.
    var aviationRunwayEnds: [RunwayEnd] {
        guard let r = settings.aviationRunways, r.airport == settings.aviationReport?.airport else { return [] }
        return r.ends
    }

    var aviationRefreshDue: Bool {
        let a = settings.aviation
        guard a.enabled, let id = AviationWeather.normalized(a.airport) else { return false }
        guard let last = settings.aviationReport, last.airport == id else { return true }
        let now = Date()
        // Also when the next hourly report should be out: the face shows "-" once a report is 55 minutes
        // old, so waiting out a 30-minute interval would leave it blank for much of each hour.
        let out = Self.nextReportOut(after: last)
        // …and every 5 minutes after that until it appears.
        let newReport = now >= out && (last.fetched < out || now.timeIntervalSince(last.fetched) >= 300 - 30)
        return now.timeIntervalSince(last.fetched) >= Double(a.refreshMinutes * 60) - 30 || newReport
    }

    /// When the report after `report` should be published: METARs are issued about hourly (most just
    /// before the hour) and reach aviationweather.gov within a few minutes.
    static func nextReportOut(after report: AviationReport) -> Date { report.observed.addingTimeInterval(65 * 60) }

    /// On a manual refresh, fetch unless that was done in the last 2 minutes (the report can't have changed).
    var aviationFetchWorthwhile: Bool {
        guard let last = settings.aviationReport else { return true }
        return Date().timeIntervalSince(last.fetched) > 120
    }

    /// How long the polling loop sleeps: the interval, or less if the next report is out before that.
    var aviationPollDelay: TimeInterval {
        let interval = Double(settings.aviation.refreshMinutes * 60)
        guard let last = settings.aviationReport else { return interval }
        let untilNew = Self.nextReportOut(after: last).timeIntervalSinceNow
        return untilNew > 60 ? min(interval, untilNew) : min(interval, 300) // late report: check every 5 min
    }

    /// Fetches the report if it's due (or `force`), then updates the face. Returns a short result line.
    @discardableResult
    func refreshAviationWeather(force: Bool = false) async -> String {
        let a = settings.aviation
        guard a.enabled else { return "Airport weather is off" }
        guard let id = AviationWeather.normalized(a.airport) else { return "“\(a.airport)” isn't an airport identifier" }
        guard force || aviationRefreshDue else {
            if let r = settings.aviationReport {
                let next = min(r.fetched.addingTimeInterval(Double(a.refreshMinutes * 60)), max(Self.nextReportOut(after: r), r.fetched))
                log.debug("Aviation", "\(id) fetched \(r.fetched.formatted(date: .omitted, time: .shortened)); next after \(next.formatted(date: .omitted, time: .shortened))")
            }
            return "Up to date"
        }
        do {
            var report = try await AviationWeather.fetch(id)
            // The TAF's next category change; without it the pill just has no trend.
            if let periods = try? await AviationForecast.fetch(id) {
                report.trend = AviationForecast.trend(periods, current: report.category, now: Date())
            }
            settings.aviationReport = report
            if settings.aviationRunways?.airport != id {
                // Runways don't change: once per airport. A failure leaves the crosswind blank until next time.
                if let r = try? await Runways.fetch(id) {
                    settings.aviationRunways = r
                    log.info("Aviation", "\(id) runways: \(r.ends.map { "\($0.name) \($0.heading)°T" }.joined(separator: ", "))")
                }
            }
            aviationError = nil
            let xw = Runways.best(for: report, on: aviationRunwayEnds)
            log.info("Aviation", "\(id) \(report.category)\(report.trend.map { ", forecast \($0.text)" } ?? "")\(xw.map { ", \($0.end) headwind \($0.headwind) crosswind \($0.crosswind)" } ?? ""), observed \(report.observed.formatted(date: .omitted, time: .shortened)): \(report.raw)")
        } catch {
            aviationError = error.localizedDescription
            log.warning("Aviation", "\(id): \(error.localizedDescription)")
            if case AviationWeather.Failure.noReport = error { settings.aviationReport = nil }
        }
        await updateWatchFace()
        return aviationError ?? "\(id) is \(settings.aviationReport?.category ?? "?")"
    }

    /// Polls while the app is in front; started and stopped from `scenePhaseChanged`.
    func setAviationPolling(_ on: Bool) {
        aviationPolling?.cancel()
        aviationPolling = nil
        guard on, settings.aviation.enabled else { return }
        aviationPolling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAviationWeather()
                try? await Task.sleep(for: .seconds(self?.aviationPollDelay ?? 1800))
            }
        }
    }

    /// The airport, interval or on/off changed in settings.
    func aviationSettingsChanged() {
        Task {
            await refreshAviationWeather(force: true)
            setAviationPolling(appActive)
        }
    }
}
