// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "autoMate",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AutoMateCore", targets: ["AutoMateCore"]),
        .library(name: "AutoMateSources", targets: ["AutoMateSources"]),
        .library(name: "AutoMateRules", targets: ["AutoMateRules"]),
        .library(name: "AutoMateActions", targets: ["AutoMateActions"]),
        .library(name: "AutoMateFiles", targets: ["AutoMateFiles"]),
        .library(name: "AutoMateHazelImport", targets: ["AutoMateHazelImport"]),
        .library(name: "AutoMateTriggers", targets: ["AutoMateTriggers"]),
        .library(name: "AutoMateApp", targets: ["AutoMateApp"]),
        .library(name: "AutoMateUI", targets: ["AutoMateUI"]),
        .library(name: "AutoMateAI", targets: ["AutoMateAI"]),
        .executable(name: "automate", targets: ["automate"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
        // Aktualizacje: pobiera, weryfikuje (EdDSA) i instaluje nowe wydania z GitHuba. Tylko w pliku wykonywalnym.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
    ],
    targets: [
        // Rdzeń Modułu Nasłuchu Zdarzeń: czysty Swift + Foundation, bez zależności systemowych,
        // dzięki czemu w pełni testowalny bez prawdziwych źródeł macOS.
        .target(name: "AutoMateCore"),
        .testTarget(name: "AutoMateCoreTests", dependencies: ["AutoMateCore"]),
        // Konkretne źródła zdarzeń. Kod systemowy (SystemConfiguration, EventKit…) chowamy za
        // protokołami, żeby logika źródeł była testowalna bez prawdziwego macOS.
        .target(name: "AutoMateSources", dependencies: ["AutoMateCore"]),
        .testTarget(name: "AutoMateSourcesTests", dependencies: ["AutoMateSources", "AutoMateCore"]),
        // Silnik reguł: model warunków, parser YAML, maszyna przejść. Zna tylko rdzeń (stan),
        // nie konkretne źródła; parser YAML (Yams) nie wchodzi do rdzenia.
        .target(name: "AutoMateRules", dependencies: [
            "AutoMateCore",
            .product(name: "Yams", package: "Yams"),
        ]),
        .testTarget(name: "AutoMateRulesTests", dependencies: ["AutoMateRules", "AutoMateCore"]),
        // Action Bridge: wykonuje akcje reguł (skróty, AppleScript, powiadomienia) przez
        // procesy systemowe uruchamiane bez powłoki, z limitem czasu.
        .target(name: "AutoMateActions", dependencies: ["AutoMateRules", "AutoMateCore"]),
        .testTarget(name: "AutoMateActionsTests", dependencies: ["AutoMateActions", "AutoMateRules"]),
        // Reguły plikowe (zamiennik Hazela): model reguł, warunków i akcji, schemat, atrybuty plików, silnik. Zob.
        // docs/superpowers/plans/2026-11-06-reguly-plikowe.md.
        .target(name: "AutoMateFiles", dependencies: [
            "AutoMateCore", "AutoMateSources", .product(name: "Yams", package: "Yams"),
        ]),
        .testTarget(name: "AutoMateFilesTests", dependencies: [
            "AutoMateFiles", "AutoMateCore", "AutoMateSources", .product(name: "Yams", package: "Yams"),
        ]),
        // Opcjonalne funkcje AI (domyślnie wyłączone): dostawca zgodny z API OpenAI, bez przekierowań, klucz w Pęku kluczy.
        .target(name: "AutoMateAI", dependencies: ["AutoMateCore"]),
        .testTarget(name: "AutoMateAITests", dependencies: ["AutoMateAI"]),
        // Import reguł z Hazela: dekoder NSKeyedArchiver bez klas Hazela i tłumaczenie na model `AutoMateFiles`.
        .target(name: "AutoMateHazelImport", dependencies: ["AutoMateFiles"]),
        .testTarget(name: "AutoMateHazelImportTests", dependencies: ["AutoMateHazelImport", "AutoMateFiles"]),
        // Model wyzwalaczy z GUI i kodek pliku triggers.yaml (ścisły parser, deterministyczny zapis).
        .target(name: "AutoMateTriggers", dependencies: [
            "AutoMateCore", "AutoMateRules", "AutoMateSources",
            .product(name: "Yams", package: "Yams"),
        ]),
        .testTarget(name: "AutoMateTriggersTests", dependencies: ["AutoMateTriggers", "AutoMateCore"]),
        // Składanie całości: konfiguracja, demon, cykl życia. Jedyny cel znający wszystkie moduły.
        .target(name: "AutoMateApp", dependencies: [
            "AutoMateCore", "AutoMateSources", "AutoMateRules", "AutoMateActions", "AutoMateTriggers", "AutoMateFiles",
            "AutoMateHazelImport", .product(name: "Yams", package: "Yams"),
        ]),
        .testTarget(name: "AutoMateAppTests", dependencies: [
            "AutoMateApp", "AutoMateCore", "AutoMateSources", "AutoMateRules", "AutoMateActions", "AutoMateTriggers", "AutoMateFiles",
            "AutoMateHazelImport",
        ]),
        // GUI: modele widoków (czysta logika, testowana) oraz widoki SwiftUI, pasek menu i kontroler aplikacji.
        .target(name: "AutoMateUI", dependencies: [
            "AutoMateCore", "AutoMateSources", "AutoMateActions", "AutoMateTriggers", "AutoMateApp", "AutoMateFiles", "AutoMateHazelImport",
            "AutoMateAI",
        ]),
        .testTarget(name: "AutoMateUITests", dependencies: [
            "AutoMateUI", "AutoMateTriggers", "AutoMateSources", "AutoMateActions", "AutoMateCore", "AutoMateApp", "AutoMateFiles",
            "AutoMateHazelImport",
        ]),
        .executableTarget(
            name: "automate",
            dependencies: [
                "AutoMateApp", "AutoMateRules", "AutoMateActions", "AutoMateTriggers", "AutoMateUI", "AutoMateFiles", "AutoMateSources",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            // Info.plist osadzony w pliku wykonywalnym: TCC pyta o kalendarz z właściwym opisem.
            // Sparkle.framework kopiuje do Contents/Frameworks Support/build-app.sh.
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                "-Xlinker", "__info_plist", "-Xlinker", "Support/Info.plist",
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
            ])]),
    ]
)
