import XCTest
@testable import DualMirrorRecorder

/// 本地化与 10 语种（含繁体中文）相关的回归测试。
final class LocalizationTests: XCTestCase {

    // MARK: - AppLanguage

    func testAllCasesCountIsTen() {
        XCTAssertEqual(AppLanguage.allCases.count, 10)
        XCTAssertEqual(
            Set(AppLanguage.allCases),
            Set([.en, .zhHans, .zhHant, .de, .fr, .ja, .ko, .ar, .es, .pt])
        )
    }

    func testResolveTraditionalChineseLocales() {
        for id in ["zh-Hant", "zh-Hant-TW", "zh-Hant-HK", "zh-Hant-MO",
                   "zh-TW", "zh-HK", "zh-MO", "zh-hant", "ZH-TW", "zh-Hant-CN"] {
            XCTAssertEqual(AppLanguage.resolve(id), .zhHant, "expected zhHant for \(id)")
        }
    }

    func testResolveSimplifiedChineseLocales() {
        for id in ["zh-Hans", "zh-CN", "zh-SG", "zh", "ZH-HANS", "zh-Hans-CN"] {
            XCTAssertEqual(AppLanguage.resolve(id), .zhHans, "expected zhHans for \(id)")
        }
    }

    func testResolveOtherSupportedLocales() {
        let cases: [(String, AppLanguage)] = [
            ("de-DE", .de), ("fr-FR", .fr), ("ja-JP", .ja), ("ko-KR", .ko),
            ("ar-SA", .ar), ("es-ES", .es), ("pt-BR", .pt), ("en-US", .en),
            ("EN", .en)
        ]
        for (id, expected) in cases {
            XCTAssertEqual(AppLanguage.resolve(id), expected, "unexpected mapping for \(id)")
        }
    }

    func testResolveUnsupportedFallsBackToEnglish() {
        for id in ["ru-RU", "nl-NL", "tr-TR", "xx-YY", "", "  "] {
            XCTAssertEqual(AppLanguage.resolve(id), .en, "expected English fallback for \(id)")
        }
    }

    // MARK: - L10n.t

    func testLanguageExplicitLookupSelectsEveryBranch() {
        func lookup(_ lang: AppLanguage) -> String {
            L10n.t(
                language: lang,
                zh: "简体", zhHant: "繁體", en: "English", de: "Deutsch",
                fr: "Français", ja: "日本語", ko: "한국어", ar: "العربية",
                es: "Español", pt: "Português"
            )
        }
        XCTAssertEqual(lookup(.zhHans), "简体")
        XCTAssertEqual(lookup(.zhHant), "繁體")
        XCTAssertEqual(lookup(.en), "English")
        XCTAssertEqual(lookup(.de), "Deutsch")
        XCTAssertEqual(lookup(.fr), "Français")
        XCTAssertEqual(lookup(.ja), "日本語")
        XCTAssertEqual(lookup(.ko), "한국어")
        XCTAssertEqual(lookup(.ar), "العربية")
        XCTAssertEqual(lookup(.es), "Español")
        XCTAssertEqual(lookup(.pt), "Português")
    }

    func testNewlyAddedLocalizedKeysAreNonEmpty() {
        let keys: [(String, String)] = [
            ("cameraSetupFailed", L10n.cameraSetupFailed),
            ("recordingFailed", L10n.recordingFailed),
            ("purchaseFailed", L10n.purchaseFailed),
            ("restoreFailed", L10n.restoreFailed),
            ("exportFailed", L10n.exportFailed),
            ("exportPermissionDenied", L10n.exportPermissionDenied),
            ("saveToAlbumPermissionDenied", L10n.saveToAlbumPermissionDenied),
            ("termsOfUse", L10n.termsOfUse),
            ("support", L10n.support),
            ("goToSettings", L10n.goToSettings),
            ("pauseRequiresIOS18", L10n.pauseRequiresIOS18),
            ("photo", L10n.photo),
            ("photoSaved", L10n.photoSaved),
            ("photoNotReady", L10n.photoNotReady),
            ("photoFailed", L10n.photoFailed)
        ]
        for (name, value) in keys {
            XCTAssertFalse(
                value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(name) should not be empty"
            )
            XCTAssertFalse(value.contains("Optional("), "\(name) looks like a raw debug dump")
        }
    }

    func testPrivacyStringsAndCommonLabelsAreNonEmpty() {
        let samples = [
            L10n.privacyPolicy, L10n.gallery, L10n.settings, L10n.cancel,
            L10n.ok, L10n.done, L10n.retry, L10n.version
        ]
        for value in samples {
            XCTAssertFalse(value.isEmpty, "localized string should not be empty")
        }
    }

    // MARK: - Bundle resources (Traditional Chinese)

    func testBundleContainsAllTenLocalizations() {
        let expected: Set<String> = ["en", "zh-Hans", "zh-Hant", "de", "fr", "ja", "ko", "ar", "es", "pt"]
        let actual = Set(Bundle.main.localizations)
        for loc in expected {
            XCTAssertTrue(actual.contains(loc), "missing localization: \(loc)")
        }
    }

    func testInfoPlistDeclaresAllTenLocalizations() {
        let declared = Set(Bundle.main.object(forInfoDictionaryKey: "CFBundleLocalizations") as? [String] ?? [])
        let expected: Set<String> = ["en", "zh-Hans", "zh-Hant", "de", "fr", "ja", "ko", "ar", "es", "pt"]
        XCTAssertEqual(declared, expected)
    }

    func testTraditionalChineseDisplayNameAndUsageStrings() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "zh-Hant", ofType: "lproj"))
        let zhHantBundle = try XCTUnwrap(Bundle(path: path))

        let displayName = zhHantBundle.localizedString(
            forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist"
        )
        XCTAssertEqual(displayName, "雙視相機")

        let cameraUsage = zhHantBundle.localizedString(
            forKey: "NSCameraUsageDescription", value: nil, table: "InfoPlist"
        )
        XCTAssertFalse(cameraUsage.isEmpty)
        XCTAssertTrue(cameraUsage.contains("鏡頭") || cameraUsage.contains("相機"))
        XCTAssertFalse(cameraUsage.contains("相机"), "zh-Hant should not contain Simplified Chinese")

        let speechUsage = zhHantBundle.localizedString(
            forKey: "NSSpeechRecognitionUsageDescription", value: nil, table: "InfoPlist"
        )
        XCTAssertFalse(speechUsage.isEmpty)
        XCTAssertFalse(speechUsage.contains("离线"), "zh-Hant should not contain Simplified Chinese")
    }

    func testSimplifiedChineseDisplayNameUnchanged() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let zhHansBundle = try XCTUnwrap(Bundle(path: path))
        let displayName = zhHansBundle.localizedString(
            forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist"
        )
        XCTAssertEqual(displayName, "双视相机")
    }
}
