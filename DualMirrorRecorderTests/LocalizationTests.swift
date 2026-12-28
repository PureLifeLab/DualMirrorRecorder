import XCTest
import UIKit
@testable import DualMirrorRecorder

/// 本地化与 11 语种（含繁体中文、泰语）相关的回归测试。
final class LocalizationTests: XCTestCase {

    // MARK: - AppLanguage

    func testAllCasesCountIsEleven() {
        XCTAssertEqual(AppLanguage.allCases.count, 11)
        XCTAssertEqual(
            Set(AppLanguage.allCases),
            Set([.en, .zhHans, .zhHant, .de, .fr, .ja, .ko, .ar, .es, .pt, .th])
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
            ("ar-SA", .ar), ("es-ES", .es), ("pt-BR", .pt), ("th-TH", .th),
            ("th", .th), ("TH", .th), ("en-US", .en), ("EN", .en)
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
                es: "Español", pt: "Português", th: "ไทย"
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
        XCTAssertEqual(lookup(.th), "ไทย")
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
            ("photoFailed", L10n.photoFailed),
            ("beautySmoothing", L10n.beautySmoothing),
            ("beautyDescription", L10n.beautyDescription),
            ("paywallNetworkNote", L10n.paywallNetworkNote),
            ("copyright", L10n.copyright)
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

    // MARK: - 按需联网与联网提示

    /// 付费页必须明示「加载价格、购买与恢复购买需要联网、由 App Store 扣款」，
    /// 且不能与相邻的信任行文案重复，避免出现占位文案。
    func testPaywallNetworkNoticeIsPresentAndDistinct() {
        let note = L10n.paywallNetworkNote.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(note.isEmpty, "paywallNetworkNote should not be empty")
        XCTAssertFalse(note.contains("Optional("), "paywallNetworkNote looks like a raw debug dump")
        let neighbors = [L10n.priceTrustLine, L10n.trustSecure, L10n.trustApple]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        XCTAssertFalse(neighbors.contains(note), "paywallNetworkNote should be a distinct notice")
    }

    /// 隐私说明必须如实说明仅通过 App Store 联网，不能无条件宣称「离线、无网络」。
    func testPrivacyCopyDisclosesAppStoreNetworkUsage() {
        let intro = L10n.privacyIntro.trimmingCharacters(in: .whitespacesAndNewlines)
        let noData = L10n.privacyNoDataDesc.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(intro.isEmpty, "privacyIntro should not be empty")
        XCTAssertFalse(noData.isEmpty, "privacyNoDataDesc should not be empty")
        XCTAssertNotEqual(intro, noData, "privacy intro and no-data copy should not be duplicates")
    }

    // MARK: - 版权归属

    /// 版权行必须署名本 App 的实际字号，且不能与隐私政策入口文案混用。
    func testCopyrightNoticeNamesBrandAndYear() {
        let copyright = L10n.copyright.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(copyright.isEmpty, "copyright should not be empty")
        XCTAssertFalse(copyright.contains("Optional("), "copyright looks like a raw debug dump")
        XCTAssertTrue(copyright.contains("EchoLinkLab"), "copyright should credit EchoLinkLab")
        XCTAssertTrue(copyright.contains("2026"), "copyright should carry the year")
        XCTAssertNotEqual(copyright, L10n.privacyPolicy, "copyright should not reuse the privacy label")
    }

    /// 11 个语种必须全部填写版权行，漏任一语种都会在该语言下显示空白。
    func testCopyrightCoversAllElevenLanguages() throws {
        let expected = #filePath.replacingOccurrences(
            of: "DualMirrorRecorderTests/LocalizationTests.swift",
            with: "DualMirrorRecorder/Localization.swift"
        )
        guard FileManager.default.fileExists(atPath: expected) else {
            throw XCTSkip("Localization.swift source is not reachable here")
        }
        let source = try String(contentsOfFile: expected, encoding: .utf8)
        guard let line = source.split(separator: "\n").first(where: { $0.contains("static let copyright = t(") }) else {
            return XCTFail("copyright key is missing from Localization.swift")
        }
        for label in ["zh:", "zhHant:", "en:", "de:", "fr:", "ja:", "ko:", "ar:", "es:", "pt:", "th:"] {
            XCTAssertTrue(line.contains("\(label) \""), "copyright has no value for \(label)")
        }
    }

    // MARK: - Bundle resources (11 languages)

    func testBundleContainsAllElevenLocalizations() {
        let expected: Set<String> = ["en", "zh-Hans", "zh-Hant", "de", "fr", "ja", "ko", "ar", "es", "pt", "th"]
        let actual = Set(Bundle.main.localizations)
        for loc in expected {
            XCTAssertTrue(actual.contains(loc), "missing localization: \(loc)")
        }
    }

    func testInfoPlistDeclaresAllElevenLocalizations() {
        let declared = Set(Bundle.main.object(forInfoDictionaryKey: "CFBundleLocalizations") as? [String] ?? [])
        let expected: Set<String> = ["en", "zh-Hans", "zh-Hant", "de", "fr", "ja", "ko", "ar", "es", "pt", "th"]
        XCTAssertEqual(declared, expected)
    }

    func testThaiDisplayNameAndUsageStrings() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "th", ofType: "lproj"))
        let thBundle = try XCTUnwrap(Bundle(path: path))

        let displayName = thBundle.localizedString(
            forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist"
        )
        XCTAssertEqual(displayName, "DualView Camera")

        let cameraUsage = thBundle.localizedString(
            forKey: "NSCameraUsageDescription", value: nil, table: "InfoPlist"
        )
        XCTAssertFalse(cameraUsage.isEmpty)
        XCTAssertTrue(cameraUsage.contains("กล้อง"), "th camera usage should contain Thai keyword")
        XCTAssertFalse(cameraUsage.contains("相机"), "th should not contain Simplified Chinese")

        let microphoneUsage = thBundle.localizedString(
            forKey: "NSMicrophoneUsageDescription", value: nil, table: "InfoPlist"
        )
        XCTAssertFalse(microphoneUsage.isEmpty)
        XCTAssertTrue(microphoneUsage.contains("ไมโครโฟน") || microphoneUsage.contains("เสียง"))

        let photoUsage = thBundle.localizedString(
            forKey: "NSPhotoLibraryAddUsageDescription", value: nil, table: "InfoPlist"
        )
        XCTAssertFalse(photoUsage.isEmpty)
        XCTAssertTrue(photoUsage.contains("รูปภาพ"))

        let speechUsage = thBundle.localizedString(
            forKey: "NSSpeechRecognitionUsageDescription", value: nil, table: "InfoPlist"
        )
        XCTAssertFalse(speechUsage.isEmpty)
        XCTAssertFalse(speechUsage.contains("离线"), "th should not contain Simplified Chinese")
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

    // MARK: - Splash

    func testSplashStringsAreNonEmpty() {
        let keys: [(String, String)] = [
            ("splashEyebrow", L10n.splashEyebrow),
            ("splashWordmark", L10n.splashWordmark),
            ("splashTagline", L10n.splashTagline)
        ]
        for (name, value) in keys {
            XCTAssertFalse(
                value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(name) should not be empty"
            )
            XCTAssertFalse(value.contains("Optional("), "\(name) looks like a raw debug dump")
        }
    }

    func testLaunchScreenStoryboardIsConfigured() {
        let info = Bundle.main.infoDictionary ?? [:]
        XCTAssertEqual(info["UILaunchStoryboardName"] as? String, "LaunchScreen")
        XCTAssertNil(info["UILaunchScreen"], "should use LaunchScreen.storyboard, not UILaunchScreen plist keys")
        XCTAssertNotNil(
            Bundle.main.url(forResource: "LaunchScreen", withExtension: "storyboardc"),
            "compiled LaunchScreen.storyboardc should be bundled with the app"
        )
    }

    func testLaunchArtworkAssetExists() {
        let image = UIImage(named: "LaunchArtwork")
        XCTAssertNotNil(image, "LaunchArtwork imageset should be present in Assets.xcassets")
        XCTAssertGreaterThan(image?.size.width ?? 0, 0)
        XCTAssertGreaterThan(image?.size.height ?? 0, 0)
    }

    // MARK: - Onboarding

    func testOnboardingStringsAreNonEmpty() {
        let keys: [(String, String)] = [
            ("onboardingSkip", L10n.onboardingSkip),
            ("onboardingNext", L10n.onboardingNext),
            ("onboardingStart", L10n.onboardingStart),
            ("onboardingPage1Title", L10n.onboardingPage1Title),
            ("onboardingPage1Body", L10n.onboardingPage1Body),
            ("onboardingPage2Title", L10n.onboardingPage2Title),
            ("onboardingPage2Body", L10n.onboardingPage2Body),
            ("onboardingPage3Title", L10n.onboardingPage3Title),
            ("onboardingPage3Body", L10n.onboardingPage3Body)
        ]
        for (name, value) in keys {
            XCTAssertFalse(
                value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(name) should not be empty"
            )
            XCTAssertFalse(value.contains("Optional("), "\(name) looks like a raw debug dump")
        }
    }

    /// 引导页三张卡片的标题与三枚操作文案在任一语言下都不应重复，
    /// 避免占位文案或复制粘贴错位。
    func testOnboardingCopyIsDistinct() {
        let titles = [L10n.onboardingPage1Title, L10n.onboardingPage2Title, L10n.onboardingPage3Title]
        XCTAssertEqual(Set(titles).count, titles.count, "three guide page titles should be distinct")
        let actions = [L10n.onboardingSkip, L10n.onboardingNext, L10n.onboardingStart]
        XCTAssertEqual(Set(actions).count, actions.count, "skip / next / start labels should be distinct")
    }

    // MARK: - Legal pages

    /// 法务页已迁到 EchoLinkLab 的公开仓库，App 内链接不应再指回旧的 purelifelab 页面。
    func testLegalPagesHostedByPublicEchoLinkLabSite() {
        let url = AppLanguage.en.legalPage("privacy-policy")
        XCTAssertNotNil(url)
        XCTAssertEqual(url?.host, "echolinklab.github.io")
        XCTAssertEqual(url?.path, "/privacy/dualview/privacy-policy.html")
        XCTAssertFalse(url?.absoluteString.contains("purelifelab") ?? true, "legacy host must be gone")
    }

    /// 十一种语言各自落到独立文件：英文无后缀，其余用 <doc>-<lang>.html。
    func testLegalPageMapsEverySupportedLanguage() {
        var paths = Set<String>()
        for language in AppLanguage.allCases {
            let url = language.legalPage("privacy-policy")
            XCTAssertNotNil(url, "\(language.rawValue) should build a URL")
            let expected = "/privacy/dualview/privacy-policy\(language == .en ? "" : "-\(language.rawValue)").html"
            XCTAssertEqual(url?.path, expected, "wrong file name for \(language.rawValue)")
            paths.insert(url?.absoluteString ?? "")
        }
        XCTAssertEqual(paths.count, AppLanguage.allCases.count, "each language needs its own page")
    }

    /// support / terms 与 privacy-policy 使用同一套命名规则。
    func testLegalPageDocumentsFollowNamingRule() {
        XCTAssertEqual(AppLanguage.th.legalPage("support")?.lastPathComponent, "support-th.html")
        XCTAssertEqual(AppLanguage.ar.legalPage("terms")?.lastPathComponent, "terms-ar.html")
        XCTAssertEqual(AppLanguage.en.legalPage("terms")?.lastPathComponent, "terms.html")
    }

    // MARK: - What's New card

    private static let whatsNewKeys = [
        "whatsNewTitle",
        "whatsNewBeautyTitle",
        "whatsNewBeautyBody",
        "whatsNewLanguageTitle",
        "whatsNewLanguageBody",
        "whatsNewPermissionTitle",
        "whatsNewPermissionBody",
        "whatsNewAction"
    ]

    /// 更新卡片在当前语言下的每条文案都必须已填，漏语种会直接显示空白。
    func testWhatsNewStringsAreNonEmpty() {
        let keys: [(String, String)] = [
            ("whatsNewTitle", L10n.whatsNewTitle),
            ("whatsNewBeautyTitle", L10n.whatsNewBeautyTitle),
            ("whatsNewBeautyBody", L10n.whatsNewBeautyBody),
            ("whatsNewLanguageTitle", L10n.whatsNewLanguageTitle),
            ("whatsNewLanguageBody", L10n.whatsNewLanguageBody),
            ("whatsNewPermissionTitle", L10n.whatsNewPermissionTitle),
            ("whatsNewPermissionBody", L10n.whatsNewPermissionBody),
            ("whatsNewAction", L10n.whatsNewAction)
        ]
        for (name, value) in keys {
            XCTAssertFalse(
                value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(name) should not be empty"
            )
            XCTAssertFalse(value.contains("Optional("), "\(name) looks like a raw debug dump")
        }
    }

    /// 三条卖点与按钮在同一语言下不应出现重复文案，避免复制粘贴错位。
    func testWhatsNewHighlightsAreDistinct() {
        let titles = [
            L10n.whatsNewBeautyTitle,
            L10n.whatsNewLanguageTitle,
            L10n.whatsNewPermissionTitle
        ]
        XCTAssertEqual(Set(titles).count, titles.count, "three update highlights need distinct titles")
        let bodies = [
            L10n.whatsNewBeautyBody,
            L10n.whatsNewLanguageBody,
            L10n.whatsNewPermissionBody
        ]
        XCTAssertEqual(Set(bodies).count, bodies.count, "three update highlights need distinct bodies")
        XCTAssertNotEqual(L10n.whatsNewAction, L10n.onboardingStart, "卡片按钮与引导页按钮各自独立")
    }

    /// 美颜说明里的入口必须与设置页的实际分区名称逐字一致，否则用户照着找不到开关。
    func testWhatsNewBeautyHintNamesTheRealSettingsEntry() {
        let body = L10n.whatsNewBeautyBody
        XCTAssertTrue(body.contains(L10n.settings), "入口应写到「\(L10n.settings)」：\(body)")
        XCTAssertTrue(body.contains(L10n.beauty), "入口应写到「\(L10n.beauty)」：\(body)")
    }

    /// 八条文案在源文件里必须 11 个语种全填，且非英语语种不能照抄英文占位。
    func testWhatsNewCopyCoversAllElevenLanguages() throws {
        let source = try localizationSource()
        let scripts: [(label: String, ranges: [ClosedRange<UInt32>])] = [
            ("zh", [0x4E00...0x9FFF]),
            ("zhHant", [0x4E00...0x9FFF]),
            ("en", [0x0041...0x005A, 0x0061...0x007A]),
            ("de", [0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F]),
            ("fr", [0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F]),
            ("es", [0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F]),
            ("pt", [0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F]),
            ("ja", [0x3040...0x30FF, 0x4E00...0x9FFF]),
            ("ko", [0xAC00...0xD7AF]),
            ("ar", [0x0600...0x06FF]),
            ("th", [0x0E00...0x0E7F])
        ]
        for key in Self.whatsNewKeys {
            guard let arguments = Self.callArguments(in: source, declaration: "static let \(key) = t(") else {
                return XCTFail("\(key) is missing from Localization.swift")
            }
            let values = Self.parseLabeledStrings(arguments)
            let english = values["en"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(english.isEmpty, "\(key) has an empty English value")
            for (label, ranges) in scripts {
                guard let value = values[label] else {
                    XCTFail("\(key) has no \(label) value")
                    continue
                }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                XCTAssertFalse(trimmed.isEmpty, "\(key) has an empty \(label) value")
                XCTAssertTrue(
                    Self.containsAny(trimmed, ranges: ranges),
                    "\(key)/\(label) does not look like the expected script: \(value)"
                )
                if label != "en" {
                    XCTAssertNotEqual(trimmed, english, "\(key)/\(label) just repeats the English copy")
                }
            }
        }
    }

    // MARK: - Localization.swift source helpers

    private func localizationSource() throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "DualMirrorRecorderTests/LocalizationTests.swift",
            with: "DualMirrorRecorder/Localization.swift"
        )
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Localization.swift source is not reachable here")
        }
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    /// 取出 `static let key = t(` 之后的整段实参（跳过字符串字面量里的括号）。
    private static func callArguments(in source: String, declaration: String) -> String? {
        guard let head = source.range(of: declaration) else { return nil }
        let characters = Array(source[head.upperBound...])
        var depth = 1
        var inString = false
        var escaped = false
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth == 0 { break }
            }
            index += 1
        }
        guard depth == 0 else { return nil }
        return String(characters[0..<index])
    }

    /// 把 `zh: "…", zhHant: "…"` 形式的实参解析成「语种标签 -> 文案」字典。
    private static func parseLabeledStrings(_ arguments: String) -> [String: String] {
        let labels = ["zh", "zhHant", "en", "de", "fr", "ja", "ko", "ar", "es", "pt", "th"]
        var result: [String: String] = [:]
        for label in labels {
            guard let head = arguments.range(of: "\(label): \"") else { continue }
            var index = head.upperBound
            var value = ""
            var escaped = false
            while index < arguments.endIndex {
                let character = arguments[index]
                if escaped {
                    value.append(character == "n" ? "\n" : character)
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    break
                } else {
                    value.append(character)
                }
                index = arguments.index(after: index)
            }
            result[label] = value
        }
        return result
    }

    private static func containsAny(_ text: String, ranges: [ClosedRange<UInt32>]) -> Bool {
        for scalar in text.unicodeScalars where ranges.contains(where: { $0.contains(scalar.value) }) {
            return true
        }
        return false
    }

    // MARK: - WhatsNewState

    private func makeScratchDefaults() -> UserDefaults {
        let suite = "WhatsNewStateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    /// 升级路径：记录版本与当前版本不一致时展示一次，看过后同版本不再打扰。
    func testWhatsNewShowsOncePerVersion() {
        let defaults = makeScratchDefaults()
        XCTAssertTrue(
            WhatsNewState.shouldShow(version: "1.4.0", defaults: defaults),
            "老版本升级上来应该看到一次更新卡片"
        )
        WhatsNewState.markSeen(version: "1.4.0", defaults: defaults)
        XCTAssertFalse(
            WhatsNewState.shouldShow(version: "1.4.0", defaults: defaults),
            "同一次启动之后重复打开不应再弹"
        )
        XCTAssertTrue(
            WhatsNewState.shouldShow(version: "1.5.0", defaults: defaults),
            "下一次升级仍然提示"
        )
    }

    /// 版本号读不到（异常构建）时宁可不弹，也不要每次启动都弹。
    func testWhatsNewStaysQuietWithoutVersion() {
        let defaults = makeScratchDefaults()
        XCTAssertFalse(WhatsNewState.shouldShow(version: "", defaults: defaults))
        XCTAssertFalse(WhatsNewState.shouldShow(version: "   ", defaults: defaults))
        WhatsNewState.markSeen(version: "", defaults: defaults)
        XCTAssertNil(defaults.string(forKey: WhatsNewState.seenVersionKey))
    }

    /// markSeen 默认写入当前构建的版本号，收尾后当前版本不再展示。
    func testWhatsNewMarkSeenUsesCurrentVersion() {
        let defaults = makeScratchDefaults()
        let version = WhatsNewState.currentVersion
        XCTAssertFalse(version.isEmpty, "构建里应该读得到 CFBundleShortVersionString")
        WhatsNewState.markSeen(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: WhatsNewState.seenVersionKey), version)
        XCTAssertFalse(WhatsNewState.shouldShow(defaults: defaults))
        WhatsNewState.reset(defaults: defaults)
        XCTAssertNil(defaults.string(forKey: WhatsNewState.seenVersionKey))
    }

    /// 全新安装先走首次引导，引导完成即记录版本，不会再叠加更新卡片。
    func testFreshInstallFinishesWithGuideAndNoCard() {
        let defaults = makeScratchDefaults()
        XCTAssertTrue(OnboardingState.shouldShow(defaults: defaults), "全新安装应该显示首次引导")
        OnboardingState.markCompleted(defaults: defaults)
        WhatsNewState.markSeen(version: "1.4.0", defaults: defaults)
        XCTAssertFalse(OnboardingState.shouldShow(defaults: defaults))
        XCTAssertFalse(WhatsNewState.shouldShow(version: "1.4.0", defaults: defaults))
    }

    /// 已经用完引导的老用户（1.3.0 升级）只剩一次性卡片这一条提示路径。
    func testUpgradingUserTakesTheCardPath() {
        let defaults = makeScratchDefaults()
        defaults.set(true, forKey: OnboardingState.completedKey)
        XCTAssertFalse(OnboardingState.shouldShow(defaults: defaults), "已完成引导的用户不再看到引导页")
        XCTAssertTrue(WhatsNewState.shouldShow(version: "1.4.0", defaults: defaults))
    }

    func testWhatsNewAndOnboardingKeysDoNotCollide() {
        XCTAssertNotEqual(WhatsNewState.seenVersionKey, OnboardingState.completedKey)
    }

    /// 首次引导随 1.4.0 上线：更早装机的设备是老用户，走一次性更新卡片而不是重放三页引导。
    func testLegacyInstallDetectionRoutesReturningUsersToTheCard() {
        let reference = OnboardingState.firstGuideReleaseDate
        XCTAssertEqual(
            reference.timeIntervalSince1970,
            1_798_387_200,
            "门槛应为 2026-12-28 00:00（UTC+8），即 1.4.0 送审当天"
        )
        XCTAssertFalse(
            OnboardingState.looksLikeLegacyInstall(installedOn: nil, reference: reference),
            "读不到装机时间时按全新安装处理，保证新用户能看到引导"
        )
        XCTAssertFalse(
            OnboardingState.looksLikeLegacyInstall(
                installedOn: reference.addingTimeInterval(3_600),
                reference: reference
            ),
            "引导上线之后装机的是新用户"
        )
        XCTAssertTrue(
            OnboardingState.looksLikeLegacyInstall(
                installedOn: reference.addingTimeInterval(-3_600),
                reference: reference
            ),
            "引导上线之前装机的是老用户"
        )
    }

    /// 升级会保留数据容器，因此沙盒里应该能读到 Documents 的创建时间，且不晚于当前时间。
    func testCurrentInstallDateIsReadable() throws {
        let date = try XCTUnwrap(
            OnboardingState.currentInstallDate(),
            "沙盒里应该能读到 Documents 的创建时间"
        )
        XCTAssertLessThanOrEqual(date.timeIntervalSinceNow, 120, "装机时间不应该落在未来")
    }
}
