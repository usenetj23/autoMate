import Foundation
import ImageIO

/// „Data zrobienia” zdjęcia z nowoczesnych pól EXIF, które niosą strefę czasową (`OffsetTimeOriginal`, `OffsetTimeDigitized`, `OffsetTime`).
/// Starsze pliki bez przesunięcia dostają strefę lokalną. Czyta tylko nagłówek obrazu (ImageIO), więc jest tania.
public enum EXIFDate {
    /// `DateTimeOriginal` (moment wciśnięcia migawki), potem `DateTimeDigitized`, na końcu `DateTime` z TIFF.
    public static func read(at url: URL, fallbackTimeZone: TimeZone = .current) -> Date? {
        guard !DatalessFile.isDataless(url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let candidates: [(String?, String?)] = [
            (exif[kCGImagePropertyExifDateTimeOriginal] as? String, exif["OffsetTimeOriginal" as CFString] as? String),
            (exif[kCGImagePropertyExifDateTimeDigitized] as? String, exif["OffsetTimeDigitized" as CFString] as? String),
            (tiff[kCGImagePropertyTIFFDateTime] as? String, exif["OffsetTime" as CFString] as? String),
        ]
        for (text, offset) in candidates {
            if let text, let date = parse(text, offset: offset, fallbackTimeZone: fallbackTimeZone) { return date }
        }
        return nil
    }

    /// `2026:11:07 14:03:09` + `+01:00` (albo `Z`) → moment w czasie bezwzględnym. Bez poprawnego przesunięcia: strefa zapasowa.
    public static func parse(_ text: String, offset: String?, fallbackTimeZone: TimeZone = .current) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.timeZone = offset.flatMap(timeZone(fromOffset:)) ?? fallbackTimeZone
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // zerowa data „0000:00:00 00:00:00” to brak daty (część aparatów)
        guard !trimmed.hasPrefix("0000") else { return nil }
        return formatter.date(from: trimmed)
    }

    /// `+01:00`, `-05:30`, `Z`, `+0100`; `nil` dla czegokolwiek innego.
    public static func timeZone(fromOffset text: String) -> TimeZone? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t == "Z" || t == "z" { return TimeZone(secondsFromGMT: 0) }
        guard let sign = t.first, sign == "+" || sign == "-" else { return nil }
        let digits = t.dropFirst().replacingOccurrences(of: ":", with: "")
        guard digits.count == 4, let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)), hours <= 14, minutes < 60 else { return nil }
        return TimeZone(secondsFromGMT: (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60))
    }
}

/// Miejsce wykonania zdjęcia z EXIF GPS (`GPSLatitude` + `GPSLatitudeRef`, to samo dla długości). Dane zostają lokalnie.
public enum EXIFGPS {
    public static func read(at url: URL) -> GPSCoordinate? {
        guard !DatalessFile.isDataless(url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] else { return nil }
        return coordinate(latitude: (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue, latitudeRef: gps[kCGImagePropertyGPSLatitudeRef] as? String,
                          longitude: (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue, longitudeRef: gps[kCGImagePropertyGPSLongitudeRef] as? String)
    }

    /// Złożenie współrzędnych ze znakiem z ref (`S` i `W` są ujemne); zakres i „0, 0” (typowy brak fixu) odrzucone.
    public static func coordinate(latitude: Double?, latitudeRef: String?, longitude: Double?, longitudeRef: String?) -> GPSCoordinate? {
        guard let latitude, let longitude else { return nil }
        let lat = (latitudeRef?.uppercased() == "S" ? -1 : 1) * abs(latitude)
        let lon = (longitudeRef?.uppercased() == "W" ? -1 : 1) * abs(longitude)
        guard (-90...90).contains(lat), (-180...180).contains(lon), !(lat == 0 && lon == 0) else { return nil }
        return GPSCoordinate(latitude: lat, longitude: lon)
    }
}
