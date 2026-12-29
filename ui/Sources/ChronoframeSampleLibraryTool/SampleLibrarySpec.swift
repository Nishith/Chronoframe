import Foundation

/// A wall-clock time as a camera writes it into EXIF, with the UTC offset the
/// camera recorded beside it (nil when the camera recorded none, which
/// Chronoframe reads as a UTC wall-clock).
struct WallClock: Equatable, Sendable {
    var year: Int
    var month: Int
    var day: Int
    var hour: Int
    var minute: Int
    var second: Int = 0
    var offsetSeconds: Int?

    /// `yyyy:MM:dd HH:mm:ss`, the EXIF `DateTimeOriginal` form.
    var exifString: String {
        String(format: "%04d:%02d:%02d %02d:%02d:%02d", year, month, day, hour, minute, second)
    }

    /// `+01:00`, the EXIF `OffsetTimeOriginal` form, or nil.
    var exifOffsetString: String? {
        guard let offsetSeconds else { return nil }
        let sign = offsetSeconds < 0 ? "-" : "+"
        let magnitude = abs(offsetSeconds)
        return String(format: "%@%02d:%02d", sign, magnitude / 3600, (magnitude % 3600) / 60)
    }

    /// The instant this wall-clock names: the offset when there is one, else UTC.
    var date: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetSeconds ?? 0)!
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        return calendar.date(from: components)!
    }

    /// The same clock reading moved by `seconds`, keeping the offset.
    func shifted(bySeconds seconds: Int) -> WallClock {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetSeconds ?? 0)!
        let moved = date.addingTimeInterval(TimeInterval(seconds))
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: moved)
        return WallClock(
            year: parts.year!, month: parts.month!, day: parts.day!,
            hour: parts.hour!, minute: parts.minute!, second: parts.second!,
            offsetSeconds: offsetSeconds
        )
    }
}

/// What a sample file is there to show. One file can serve more than one.
enum SampleFeature: String, CaseIterable, Sendable {
    case ordinaryPhoto = "Ordinary photo"
    case exactDuplicate = "Exact duplicate"
    case burst = "Burst (near duplicate, seconds apart)"
    case lookAlike = "Look-alike (near duplicate, same scene)"
    case rawJpegPair = "RAW+JPEG pair"
    case xmpCompanion = ".xmp edit sidecar"
    case aaeCompanion = ".aae edit sidecar"
    case wrongCameraClock = "Wrong camera clock"
    case takeoutPair = "Google Takeout photo + .json"
    case takeoutNoise = "Google Takeout album file (left out)"
    case otherCameraBrand = "Other camera brands"
    case conflictingDates = "Conflicting dates"
}

/// One synthetic picture: what it looks like and what its EXIF says.
struct SamplePicture: Equatable, Sendable {
    enum Format: Equatable, Sendable {
        case jpeg
        /// A TIFF body in a `.DNG` name. DNG is TIFF-based, ImageIO reads its
        /// EXIF, and Chronoframe treats `.dng` as RAW by extension.
        case rawDNG
    }

    var format: Format = .jpeg
    var seed: UInt64
    var caption: String
    /// Moves every shape right by this many pixels: a recomposed frame.
    var jitter: Int = 0
    /// Added to every colour channel: a frame with slightly different exposure.
    var brightness: Int = 0
    /// nil writes no capture date at all (no EXIF or TIFF date).
    var captured: WallClock?
    var make: String?
    var model: String?
}

enum SampleContent: Equatable, Sendable {
    case picture(SamplePicture)
    /// A byte-for-byte copy of another entry, by relative path.
    case copy(of: String)
    case text(String)
}

struct SampleEntry: Equatable, Sendable {
    /// Relative to the library root, `/`-separated.
    var path: String
    var content: SampleContent
    var features: Set<SampleFeature>
    /// File-system creation and modification date. nil means the capture
    /// time (or, for a copy, the original's date).
    var fileDate: Date?
}

/// The fixed contents of the reviewer sample library (B13).
///
/// A small trip to Lisbon, 14–16 June 2024, shot on a phone and two cameras,
/// plus photos from friends' cameras, an old backup, an English and a German
/// Google Takeout folder and a photo a friend re-saved.
/// Every picture is drawn by `SampleImageRenderer` from a seed: no photograph,
/// no bundled asset and no download.
enum SampleLibrarySpec {
    /// Written into every picture's TIFF `ImageDescription`. `damage` refuses
    /// to touch any file that does not carry it.
    static let marker = "Chronoframe sample library (synthetic image)"

    static let lisbonOffset = 3600

    /// How far the Canon's clock was behind the real time: 1 day 3 hours.
    /// Fix Camera Clock: Shift Time, Later, 1 day, 3 hours.
    static let canonClockErrorSeconds = -(27 * 3600)

    /// The day Google Takeout wrote the files; Takeout photos without a
    /// capture date carry only this.
    static let takeoutExportDay = WallClock(year: 2024, month: 11, day: 2, hour: 12, minute: 0, offsetSeconds: 0).date

    static let iPhone = (make: "Apple", model: "iPhone 15")
    static let canon = (make: "Canon", model: "Canon EOS R6")
    static let leica = (make: "LEICA CAMERA AG", model: "LEICA Q2")
    static let pixel = (make: "Google", model: "Pixel 3")
    // Make and model as these cameras write them, capitals and all.
    static let nikon = (make: "NIKON CORPORATION", model: "NIKON Z 6")
    static let sony = (make: "SONY", model: "ILCE-7M4")
    static let fujifilm = (make: "FUJIFILM", model: "X-T5")
    static let samsung = (make: "samsung", model: "SM-S918B")

    /// The Canon shots at the real local time they were taken.
    static let canonTrueTimes: [WallClock] = [
        lisbon(14, 10, 5), lisbon(14, 15, 30),
        lisbon(15, 9, 45), lisbon(15, 12, 40), lisbon(15, 18, 20),
        lisbon(16, 8, 50), lisbon(16, 14, 15), lisbon(16, 20, 30),
    ].map { WallClock(year: $0.year, month: $0.month, day: $0.day, hour: $0.hour, minute: $0.minute, offsetSeconds: nil) }

    static let entries: [SampleEntry] = makeEntries()

    private static func lisbon(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> WallClock {
        WallClock(year: 2024, month: 6, day: day, hour: hour, minute: minute, second: second, offsetSeconds: lisbonOffset)
    }

    private static func phone(
        _ name: String, seed: UInt64, caption: String, at time: WallClock,
        jitter: Int = 0, brightness: Int = 0, features: Set<SampleFeature> = [.ordinaryPhoto]
    ) -> SampleEntry {
        SampleEntry(
            path: "iPhone/\(name)",
            content: .picture(SamplePicture(
                seed: seed, caption: caption, jitter: jitter, brightness: brightness,
                captured: time, make: iPhone.make, model: iPhone.model
            )),
            features: features
        )
    }

    private static func makeEntries() -> [SampleEntry] {
        var entries: [SampleEntry] = []

        // iPhone: correct clock, Lisbon time (+01:00).
        entries += [
            phone("IMG_0101.JPG", seed: 101, caption: "Alfama, morning", at: lisbon(14, 9, 12)),
            phone("IMG_0102.JPG", seed: 102, caption: "Tram 28", at: lisbon(14, 13, 40)),
            phone("IMG_0103.JPG", seed: 103, caption: "Miradouro", at: lisbon(14, 18, 5)),
            phone("IMG_0104.JPG", seed: 104, caption: "Belém", at: lisbon(15, 10, 20)),
            phone("IMG_0105.JPG", seed: 105, caption: "LX Factory", at: lisbon(15, 16, 45)),
            phone("IMG_0106.JPG", seed: 106, caption: "Sintra", at: lisbon(16, 11, 30)),
            phone("IMG_0107.JPG", seed: 107, caption: "Last dinner", at: lisbon(16, 19, 10),
                  features: [.ordinaryPhoto, .aaeCompanion]),
        ]
        entries.append(SampleEntry(path: "iPhone/IMG_0107.AAE", content: .text(aae), features: [.aaeCompanion]))

        // A burst: three frames a second apart, each a little different.
        for frame in 0..<3 {
            entries.append(phone(
                "IMG_011\(frame).JPG", seed: 110, caption: "Pastéis de nata",
                at: lisbon(15, 12, 0, frame), jitter: frame * 2, brightness: frame * 3, features: [.burst]
            ))
        }
        // Look-alikes: the same view twenty seconds apart, recomposed.
        entries.append(phone("IMG_0115.JPG", seed: 115, caption: "Sunset, Tagus", at: lisbon(15, 20, 30, 0),
                             features: [.lookAlike]))
        entries.append(phone("IMG_0116.JPG", seed: 115, caption: "Sunset, Tagus", at: lisbon(15, 20, 30, 20),
                             jitter: 5, brightness: 8, features: [.lookAlike]))

        // Canon: the clock was 1 day 3 hours behind for the whole trip.
        for (index, trueTime) in canonTrueTimes.enumerated() {
            let recorded = trueTime.shifted(bySeconds: canonClockErrorSeconds)
            entries.append(SampleEntry(
                path: String(format: "Canon/IMG_%04d.JPG", 4001 + index),
                content: .picture(SamplePicture(
                    seed: 4001 + UInt64(index), caption: "Canon \(index + 1)",
                    captured: recorded, make: canon.make, model: canon.model
                )),
                features: [.wrongCameraClock]
            ))
        }

        // Leica: a RAW+JPEG pair, with a darktable-style `<name>.DNG.xmp`.
        let leicaTime = lisbon(15, 14, 10)
        for format in [SamplePicture.Format.rawDNG, .jpeg] {
            entries.append(SampleEntry(
                path: format == .rawDNG ? "Leica/L1000042.DNG" : "Leica/L1000042.JPG",
                content: .picture(SamplePicture(
                    format: format, seed: 42, caption: "Ponte 25 de Abril",
                    captured: leicaTime, make: leica.make, model: leica.model
                )),
                features: [.rawJpegPair]
            ))
        }
        entries.append(SampleEntry(path: "Leica/L1000042.DNG.xmp", content: .text(xmp), features: [.xmpCompanion]))

        // Friends on the same trip, each with another brand of camera.
        let friends: [(name: String, seed: UInt64, camera: (make: String, model: String), taken: WallClock)] = [
            ("DSC_0201.JPG", 201, nikon, lisbon(14, 11, 0)),
            ("DSC00042.JPG", 202, sony, lisbon(15, 11, 0)),
            ("DSCF0007.JPG", 203, fujifilm, lisbon(15, 17, 30)),
            ("20240616_101500.jpg", 204, samsung, lisbon(16, 10, 15)),
        ]
        for friend in friends {
            entries.append(SampleEntry(
                path: "Trip friends/\(friend.name)",
                content: .picture(SamplePicture(
                    seed: friend.seed, caption: friend.camera.model,
                    captured: friend.taken, make: friend.camera.make, model: friend.camera.model
                )),
                features: [.otherCameraBrand]
            ))
        }

        // An old backup: byte-for-byte copies, including the Leica pair's JPEG.
        for original in ["iPhone/IMG_0101.JPG", "iPhone/IMG_0104.JPG", "Leica/L1000042.JPG"] {
            let name = (original as NSString).lastPathComponent
            entries.append(SampleEntry(
                path: "Old laptop backup/\(name)", content: .copy(of: original), features: [.exactDuplicate]
            ))
        }

        // A photo a friend re-saved: the name says 14 Aug 2019, the EXIF says 2 Mar 2021.
        entries.append(SampleEntry(
            path: "From friends/IMG_20190814_103000.JPG",
            content: .picture(SamplePicture(
                seed: 2019, caption: "Summer 2019",
                captured: WallClock(year: 2021, month: 3, day: 2, hour: 9, minute: 0, offsetSeconds: nil),
                make: iPhone.make, model: "iPhone 12"
            )),
            features: [.conflictingDates]
        ))

        // Google Takeout. harbour.jpg: EXIF and .json agree. market.jpg: no
        // date inside the photo, so only the export day; its .json (new
        // `.supplemental-metadata` form) has the real day.
        let takeout = "Takeout/Google Photos/Photos from 2019"
        let harbourTaken = WallClock(year: 2019, month: 8, day: 3, hour: 18, minute: 20, offsetSeconds: nil)
        entries.append(SampleEntry(
            path: "\(takeout)/harbour.jpg",
            content: .picture(SamplePicture(
                seed: 3001, caption: "Harbour", captured: harbourTaken, make: pixel.make, model: pixel.model
            )),
            features: [.takeoutPair]
        ))
        entries.append(SampleEntry(
            path: "\(takeout)/harbour.jpg.json",
            content: .text(takeoutSidecar(title: "harbour.jpg", taken: harbourTaken.shifted(bySeconds: -3600).date)),
            features: [.takeoutPair],
            fileDate: takeoutExportDay
        ))
        entries.append(SampleEntry(
            path: "\(takeout)/market.jpg",
            content: .picture(SamplePicture(seed: 3002, caption: "Market", captured: nil)),
            features: [.takeoutPair],
            fileDate: takeoutExportDay
        ))
        entries.append(SampleEntry(
            path: "\(takeout)/market.jpg.supplemental-metadata.json",
            content: .text(takeoutSidecar(
                title: "market.jpg",
                taken: WallClock(year: 2019, month: 9, day: 21, hour: 15, minute: 4, offsetSeconds: 0).date
            )),
            features: [.takeoutPair],
            fileDate: takeoutExportDay
        ))
        entries.append(SampleEntry(
            path: "\(takeout)/metadata.json",
            content: .text(#"{"title": "Photos from 2019"}"# + "\n"),
            features: [.takeoutNoise],
            fileDate: takeoutExportDay
        ))


        // The same from an account set to German: Google names both folders in
        // the account's language.
        let german = "Takeout/Google Fotos/Fotos von 2019"
        for (name, seed, suffix, taken) in [
            ("Strand.jpg", UInt64(3101), ".json",
             WallClock(year: 2019, month: 10, day: 12, hour: 15, minute: 30, offsetSeconds: nil)),
            ("Berge.jpg", UInt64(3102), ".supplemental-metadata.json",
             WallClock(year: 2019, month: 10, day: 13, hour: 10, minute: 0, offsetSeconds: nil)),
        ] {
            entries.append(SampleEntry(
                path: "\(german)/\(name)",
                content: .picture(SamplePicture(
                    seed: seed, caption: String(name.dropLast(4)), captured: taken, make: pixel.make, model: pixel.model
                )),
                features: [.takeoutPair]
            ))
            entries.append(SampleEntry(
                path: "\(german)/\(name)\(suffix)",
                content: .text(takeoutSidecar(title: name, taken: taken.date)),
                features: [.takeoutPair],
                fileDate: takeoutExportDay
            ))
        }

        return entries
    }

    static let xmp = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4"/>
     </rdf:RDF>
    </x:xmpmeta>

    """

    static let aae = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    \t<key>adjustmentFormatIdentifier</key>
    \t<string>com.apple.photo</string>
    \t<key>adjustmentFormatVersion</key>
    \t<string>1.5</string>
    </dict>
    </plist>

    """

    /// A Google-shaped photo sidecar: `title` and `photoTakenTime.timestamp`
    /// (a string of Unix seconds) are what Chronoframe reads; `creationTime`
    /// and `geoData` are there because real exports carry them.
    static func takeoutSidecar(title: String, taken: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "MMM d, yyyy, h:mm:ss a 'UTC'"
        let takenSeconds = Int(taken.timeIntervalSince1970)
        let exportSeconds = Int(takeoutExportDay.timeIntervalSince1970)
        return """
        {
          "title": "\(title)",
          "description": "",
          "imageViews": "3",
          "creationTime": {
            "timestamp": "\(exportSeconds)",
            "formatted": "\(formatter.string(from: takeoutExportDay))"
          },
          "photoTakenTime": {
            "timestamp": "\(takenSeconds)",
            "formatted": "\(formatter.string(from: taken))"
          },
          "geoData": {
            "latitude": 0.0,
            "longitude": 0.0,
            "altitude": 0.0,
            "latitudeSpan": 0.0,
            "longitudeSpan": 0.0
          }
        }

        """
    }
}
