import Foundation

struct SunTimes: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case normal
        /// The sun never sets on this day.
        case polarDay
        /// The sun never rises on this day.
        case polarNight
    }

    var kind: Kind
    var sunrise: Date?
    var sunset: Date?
}

/// Offline sunrise/sunset using the standard sunrise equation (about ±1–2 min
/// accuracy at hiking latitudes). No network needed, so the app only needs the
/// one location fix it takes at Start.
enum SolarCalculator {
    private static let j2000 = 2_451_545.0
    private static let unixEpochJD = 2_440_587.5

    static func sunTimes(
        on date: Date,
        latitude: Double,
        longitude: Double,
        timeZone: TimeZone = .current
    ) -> SunTimes {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let localNoon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date

        // Day number chosen so that the solar noon below falls on the requested local day.
        let n = (julianDay(localNoon) - j2000 + longitude / 360).rounded()
        let meanSolarTime = n - longitude / 360

        let m = deg(357.5291 + 0.98560028 * meanSolarTime)
        let mRad = rad(m)
        let center = 1.9148 * sin(mRad) + 0.0200 * sin(2 * mRad) + 0.0003 * sin(3 * mRad)
        let lambda = rad(deg(m + center + 180 + 102.9372))
        let transit = j2000 + meanSolarTime + 0.0053 * sin(mRad) - 0.0069 * sin(2 * lambda)

        let sinDecl = sin(lambda) * sin(rad(23.4397))
        let cosDecl = cos(asin(sinDecl))
        let phi = rad(latitude)
        // -0.833° accounts for refraction and the sun's apparent radius.
        let cosHourAngle = (sin(rad(-0.833)) - sin(phi) * sinDecl) / (cos(phi) * cosDecl)

        if cosHourAngle > 1 { return SunTimes(kind: .polarNight) }
        if cosHourAngle < -1 { return SunTimes(kind: .polarDay) }

        let hourAngleDays = acos(cosHourAngle) * 180 / .pi / 360
        return SunTimes(
            kind: .normal,
            sunrise: dateFromJulian(transit - hourAngleDays),
            sunset: dateFromJulian(transit + hourAngleDays)
        )
    }

    private static func julianDay(_ date: Date) -> Double {
        date.timeIntervalSince1970 / 86_400 + unixEpochJD
    }

    private static func dateFromJulian(_ jd: Double) -> Date {
        Date(timeIntervalSince1970: (jd - unixEpochJD) * 86_400)
    }

    private static func rad(_ d: Double) -> Double { d * .pi / 180 }
    private static func deg(_ d: Double) -> Double { Bearing.normalized(d) }
}
