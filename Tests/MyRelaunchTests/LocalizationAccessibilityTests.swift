import Foundation
import XCTest
@testable import MyRelaunch

final class LocalizationAccessibilityTests: XCTestCase {
    private var projectURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private var catalogURL: URL {
        projectURL.appendingPathComponent("Sources/Relaunch/Resources/Localizable.xcstrings")
    }

    func testCatalogUsesSimplifiedChineseDevelopmentLanguageAndTranslatesEveryKey() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any])
        XCTAssertEqual(object["sourceLanguage"] as? String, "zh-Hans")
        let strings = try XCTUnwrap(object["strings"] as? [String: Any])
        XCTAssertGreaterThanOrEqual(strings.count, 60)

        let bundles = try ["zh-Hans": localizationBundle("zh-Hans"), "en": localizationBundle("en")]
        for (key, entry) in strings {
            let localizations = try XCTUnwrap((entry as? [String: Any])?["localizations"] as? [String: Any], key)
            for language in ["zh-Hans", "en"] {
                let localization = try XCTUnwrap(localizations[language] as? [String: Any], "\(key): \(language)")
                let unit = try XCTUnwrap(localization["stringUnit"] as? [String: Any], "\(key): \(language)")
                XCTAssertEqual(unit["state"] as? String, "translated", "\(key): \(language)")
                let value = try XCTUnwrap(unit["value"] as? String, "\(key): \(language)")
                XCTAssertFalse(value.isEmpty, "\(key): \(language)")
                XCTAssertNotEqual(value, key, "\(key): \(language)")
                XCTAssertEqual(
                    bundles[language]?.localizedString(forKey: key, value: nil, table: "Localizable"),
                    value,
                    "\(key): \(language)"
                )
            }
        }
    }

    func testEveryCodeReferenceHasCatalogEntry() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any])
        let strings = try XCTUnwrap(object["strings"] as? [String: Any])
        var referenced = Set(["page.status", "folder.applications.one", "folder.applications.other",
                              "search.result.one", "search.result.other"])
        let expression = try NSRegularExpression(pattern: #"L10n\.(?:text|format)\("([^"]+)""#)
        for file in ["Views.swift", "AppDelegate.swift", "RelaunchModel.swift"] {
            let url = projectURL.appendingPathComponent("Sources/Relaunch/\(file)")
            let source = try String(contentsOf: url, encoding: .utf8)
            let range = NSRange(source.startIndex..<source.endIndex, in: source)
            expression.enumerateMatches(in: source, range: range) { match, _, _ in
                guard let match, let keyRange = Range(match.range(at: 1), in: source) else { return }
                referenced.insert(String(source[keyRange]))
            }
        }
        XCTAssertFalse(referenced.isEmpty)
        XCTAssertEqual(referenced.subtracting(strings.keys), [])
    }

    func testCompiledChineseAndEnglishResourcesPreserveProductAndApplicationNames() throws {
        let chinese = try localizationBundle("zh-Hans")
        let english = try localizationBundle("en")

        XCTAssertEqual(chinese.localizedString(forKey: "menu.quit", value: nil, table: "Localizable"), "退出 My Relaunch")
        XCTAssertEqual(english.localizedString(forKey: "menu.quit", value: nil, table: "Localizable"), "Quit My Relaunch")
        XCTAssertEqual(chinese.localizedString(forKey: "app.name", value: nil, table: "Localizable"), "My Relaunch")
        XCTAssertEqual(english.localizedString(forKey: "app.name", value: nil, table: "Localizable"), "My Relaunch")

        let applicationName = "Visual Studio Code"
        for bundle in [chinese, english] {
            let format = bundle.localizedString(forKey: "error.launch.title", value: nil, table: "Localizable")
            XCTAssertTrue(String(format: format, applicationName).contains(applicationName))
            let page = bundle.localizedString(forKey: "page.status", value: nil, table: "Localizable")
            let pageText = String(format: page, locale: .current, arguments: [2, 5])
            XCTAssertTrue(pageText.contains("2"), pageText)
            XCTAssertTrue(pageText.contains("5"), pageText)
        }
        XCTAssertEqual(english.localizedString(forKey: "folder.applications.one", value: nil, table: "Localizable"), "%ld application")
        XCTAssertEqual(english.localizedString(forKey: "folder.applications.other", value: nil, table: "Localizable"), "%ld applications")
    }

    private func localizationBundle(_ language: String) throws -> Bundle {
        let localizedName = try XCTUnwrap(
            L10n.resourceBundle.localizations.first { $0.caseInsensitiveCompare(language) == .orderedSame },
            "Missing compiled \(language) localization"
        )
        let url = try XCTUnwrap(L10n.resourceBundle.url(forResource: localizedName, withExtension: "lproj"))
        return try XCTUnwrap(Bundle(url: url))
    }
}
