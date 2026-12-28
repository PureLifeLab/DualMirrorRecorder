import Foundation

/// UI languages supported by the app.
enum AppLanguage: String, CaseIterable {
    case en
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case de
    case fr
    case ja
    case ko
    case ar
    case es
    case pt
    case th

    /// Resolve the current UI language from the user's preferred languages.
    /// Falls back to English for unsupported languages.
    static var current: AppLanguage {
        guard let preferred = Locale.preferredLanguages.first?.lowercased() else { return .en }
        return resolve(preferred)
    }

    /// Map a BCP-47 preferred-language identifier to a supported UI language.
    /// Traditional Chinese (zh-Hant / zh-TW / zh-HK / zh-MO) -> zhHant; other
    /// zh variants -> zhHans; unsupported -> en.
    static func resolve(_ preferred: String) -> AppLanguage {
        let p = preferred.lowercased()
        if p.hasPrefix("zh") {
            if p.contains("hant") || p.contains("tw")
                || p.contains("hk") || p.contains("mo") {
                return .zhHant
            }
            return .zhHans
        }
        if p.hasPrefix("de") { return .de }
        if p.hasPrefix("fr") { return .fr }
        if p.hasPrefix("ja") { return .ja }
        if p.hasPrefix("ko") { return .ko }
        if p.hasPrefix("ar") { return .ar }
        if p.hasPrefix("es") { return .es }
        if p.hasPrefix("pt") { return .pt }
        if p.hasPrefix("th") { return .th }
        return .en
    }
}

extension AppLanguage {
    /// EchoLinkLab 公开法务站（GitHub Pages: echolinklab/privacy）。
    /// 目录名与 echolinklab.com 上的应用 slug 一致，每种语言一个静态文件：
    /// 英文无后缀，其余语种为 `<doc>-<rawValue>.html`。
    static let legalSiteBase = "https://echolinklab.github.io/privacy"

    /// 当前语种对应的法务页地址（privacy-policy / support / terms）。
    func legalPage(_ document: String, app: String = "dualview") -> URL? {
        let suffix = self == .en ? "" : "-\(rawValue)"
        return URL(string: "\(AppLanguage.legalSiteBase)/\(app)/\(document)\(suffix).html")
    }
}

/// Localization helper - Simplified Chinese for zh (except Traditional locales),
/// Traditional Chinese (zh-Hant / zh-TW / zh-HK / zh-MO), German / French /
/// Japanese / Korean / Arabic / Spanish / Portuguese / Thai for matching
/// locales, English otherwise.
enum L10n {

    static var language: AppLanguage { AppLanguage.current }

    static var isChinese: Bool { language == .zhHans || language == .zhHant }

    /// Look up the current-language string among the 11 supported languages.
    static func t(
        zh: String, zhHant: String, en: String, de: String, fr: String,
        ja: String, ko: String, ar: String, es: String, pt: String, th: String
    ) -> String {
        t(language: language, zh: zh, zhHant: zhHant, en: en, de: de, fr: fr, ja: ja, ko: ko, ar: ar, es: es, pt: pt, th: th)
    }

    /// Language-explicit variant: used by `t` above and by unit tests to verify
    /// every language branch without depending on the process preferred language.
    static func t(
        language: AppLanguage,
        zh: String, zhHant: String, en: String, de: String, fr: String,
        ja: String, ko: String, ar: String, es: String, pt: String, th: String
    ) -> String {
        switch language {
        case .zhHans: return zh
        case .zhHant: return zhHant
        case .en: return en
        case .de: return de
        case .fr: return fr
        case .ja: return ja
        case .ko: return ko
        case .ar: return ar
        case .es: return es
        case .pt: return pt
        case .th: return th
        }
    }

    // MARK: - Common
    static let done = t(zh: "完成", zhHant: "完成", en: "Done", de: "Fertig", fr: "Terminé", ja: "完了", ko: "완료", ar: "تم", es: "Listo", pt: "Concluído", th: "เสร็จสิ้น")
    static let retry = t(zh: "重试", zhHant: "重試", en: "Retry", de: "Wiederholen", fr: "Réessayer", ja: "再試行", ko: "다시 시도", ar: "إعادة المحاولة", es: "Reintentar", pt: "Tentar novamente", th: "ลองอีกครั้ง")
    static let version = t(zh: "版本", zhHant: "版本", en: "Version", de: "Version", fr: "Version", ja: "バージョン", ko: "버전", ar: "الإصدار", es: "Versión", pt: "Versão", th: "เวอร์ชัน")
    static let gallery = t(zh: "相册", zhHant: "相簿", en: "Gallery", de: "Galerie", fr: "Galerie", ja: "ギャラリー", ko: "갤러리", ar: "المعرض", es: "Galería", pt: "Galeria", th: "แกลเลอรี")
    static let layout = t(zh: "分屏", zhHant: "分割畫面", en: "Layout", de: "Layout", fr: "Disposition", ja: "レイアウト", ko: "레이아웃", ar: "التخطيط", es: "Diseño", pt: "Layout", th: "เลย์เอาต์")

    // MARK: - Main View
    static let initializingCameras = t(zh: "正在初始化摄像头...", zhHant: "正在初始化相機...", en: "Initializing cameras...", de: "Kameras werden initialisiert...", fr: "Initialisation des caméras…", ja: "カメラを初期化しています...", ko: "카메라 초기화 중...", ar: "جارٍ تهيئة الكاميرات...", es: "Inicializando cámaras...", pt: "Inicializando câmeras...", th: "กำลังเริ่มต้นกล้อง...")
    static let loadingSubtitle = t(zh: "请稍候，首次启动可能需要授权相机权限", zhHant: "請稍候，首次啟動可能需要授權相機權限", en: "Please wait, first launch may require camera permission", de: "Bitte warten. Beim ersten Start ist möglicherweise eine Kameraberechtigung erforderlich.", fr: "Veuillez patienter. Le premier lancement peut nécessiter une autorisation d'accès à l'appareil photo.", ja: "しばらくお待ちください。初回起動時にはカメラのアクセス許可が必要になる場合があります。", ko: "잠시만 기다려 주세요. 첫 실행 시 카메라 권한이 필요할 수 있습니다.", ar: "يُرجى الانتظار. قد يتطلب التشغيل الأول إذن الكاميرا.", es: "Espere un momento. El primer inicio puede requerir permiso de cámara.", pt: "Aguarde. O primeiro uso pode exigir permissão da câmera.", th: "โปรดรอ การเปิดใช้งานครั้งแรกอาจต้องอนุญาตให้เข้าถึงกล้อง")
    static let flash = t(zh: "闪光灯", zhHant: "閃光燈", en: "Flash", de: "Blitz", fr: "Flash", ja: "フラッシュ", ko: "플래시", ar: "الفلاش", es: "Flash", pt: "Flash", th: "แฟลช")
    static let swap = t(zh: "切换", zhHant: "切換", en: "Swap", de: "Tauschen", fr: "Inverser", ja: "切り替え", ko: "전환", ar: "تبديل", es: "Cambiar", pt: "Trocar", th: "สลับ")
    static let processingVideo = t(zh: "正在处理视频...", zhHant: "正在處理影片...", en: "Processing video...", de: "Video wird verarbeitet...", fr: "Traitement de la vidéo…", ja: "動画を処理しています...", ko: "동영상 처리 중...", ar: "جارٍ معالجة الفيديو...", es: "Procesando vídeo...", pt: "Processando vídeo...", th: "กำลังประมวลผลวิดีโอ...")

    // MARK: - Splash
    static let splashEyebrow = t(zh: "DUALVIEW CAMERA", zhHant: "DUALVIEW CAMERA", en: "DUAL-CAMERA RECORDING", de: "DUAL-CAMERA RECORDING", fr: "DUAL-CAMERA RECORDING", ja: "DUAL-CAMERA RECORDING", ko: "DUAL-CAMERA RECORDING", ar: "DUAL-CAMERA RECORDING", es: "DUAL-CAMERA RECORDING", pt: "DUAL-CAMERA RECORDING", th: "DUAL-CAMERA RECORDING")
    static let splashWordmark = t(zh: "双视相机", zhHant: "雙視相機", en: "DualView Camera", de: "DualView Camera", fr: "DualView Camera", ja: "DualView Camera", ko: "DualView Camera", ar: "DualView Camera", es: "DualView Camera", pt: "DualView Camera", th: "DualView Camera")
    static let splashTagline = t(zh: "前后双摄 · 同录同拍", zhHant: "前後雙攝 · 同錄同拍", en: "Dual-camera video and photos.", de: "Front- und Rückkamera: Video & Foto zugleich.", fr: "Avant et arrière, vidéo et photo à la fois.", ja: "前後カメラで同時録画・同時撮影", ko: "전·후면 카메라로 동시 녹화·촬영", ar: "الكاميرا الأمامية والخلفية: فيديو وصور معًا.", es: "Cámara frontal y trasera: vídeo y foto a la vez.", pt: "Câmera frontal e traseira: vídeo e foto ao mesmo tempo.", th: "กล้องหน้า-หลัง บันทึกวิดีโอและถ่ายภาพพร้อมกัน")

    // MARK: - Settings
    static let settings = t(zh: "设置", zhHant: "設定", en: "Settings", de: "Einstellungen", fr: "Réglages", ja: "設定", ko: "설정", ar: "الإعدادات", es: "Ajustes", pt: "Ajustes", th: "การตั้งค่า")

    // Video
    static let video = t(zh: "视频", zhHant: "影片", en: "Video", de: "Video", fr: "Vidéo", ja: "ビデオ", ko: "비디오", ar: "الفيديو", es: "Vídeo", pt: "Vídeo", th: "วิดีโอ")
    static let resolution = t(zh: "分辨率", zhHant: "解析度", en: "Resolution", de: "Auflösung", fr: "Résolution", ja: "解像度", ko: "해상도", ar: "الدقة", es: "Resolución", pt: "Resolução", th: "ความละเอียด")
    static let frameRate = t(zh: "帧率", zhHant: "影格率", en: "Frame Rate", de: "Bildrate", fr: "Fréquence d'images", ja: "フレームレート", ko: "프레임 속도", ar: "معدل الإطارات", es: "Frecuencia de imágenes", pt: "Taxa de quadros", th: "อัตราเฟรม")
    static let codec = t(zh: "编码格式", zhHant: "編碼格式", en: "Codec", de: "Codec", fr: "Codec", ja: "コーデック", ko: "코덱", ar: "الترميز", es: "Códec", pt: "Codec", th: "ตัวเข้ารหัส")
    static let bitrate = t(zh: "码率", zhHant: "位元率", en: "Bitrate", de: "Bitrate", fr: "Débit binaire", ja: "ビットレート", ko: "비트레이트", ar: "معدل البت", es: "Tasa de bits", pt: "Taxa de bits", th: "บิตเรต")
    static let videoFooter = t(zh: "更高的分辨率和码率可获得更好的画质，但文件更大。", zhHant: "更高的解析度和位元率可獲得更好的畫質，但檔案更大。", en: "Higher resolution and bitrate produce better quality but larger files.", de: "Höhere Auflösung und Bitrate liefern eine bessere Qualität, aber größere Dateien.", fr: "Une résolution et un débit plus élevés offrent une meilleure qualité, mais des fichiers plus volumineux.", ja: "解像度とビットレートを上げると画質は向上しますが、ファイルサイズが大きくなります。", ko: "해상도와 비트레이트가 높을수록 화질은 좋아지지만 파일 크기가 커집니다.", ar: "تؤدي الدقة ومعدل البت الأعلى إلى جودة أفضل، لكن حجم الملفات أكبر.", es: "Una mayor resolución y tasa de bits ofrecen mejor calidad, pero archivos más grandes.", pt: "Resolução e taxa de bits mais altas oferecem melhor qualidade, mas arquivos maiores.", th: "ความละเอียดและบิตเรตที่สูงขึ้นจะได้คุณภาพที่ดีขึ้น แต่ไฟล์มีขนาดใหญ่ขึ้น")

    // Audio
    static let audio = t(zh: "音频", zhHant: "音頻", en: "Audio", de: "Audio", fr: "Audio", ja: "オーディオ", ko: "오디오", ar: "الصوت", es: "Audio", pt: "Áudio", th: "เสียง")
    static let microphone = t(zh: "麦克风", zhHant: "麥克風", en: "Microphone", de: "Mikrofon", fr: "Microphone", ja: "マイク", ko: "마이크", ar: "الميكروفون", es: "Micrófono", pt: "Microfone", th: "ไมโครโฟน")
    static let audioFooter = t(zh: "关闭麦克风可进行静音录制。", zhHant: "關閉麥克風可進行靜音錄影。", en: "Disable microphone for silent recording.", de: "Deaktiviere das Mikrofon für stumme Aufnahmen.", fr: "Désactivez le microphone pour un enregistrement silencieux.", ja: "マイクをオフにすると無音で録画できます。", ko: "마이크를 끄면 무음으로 녹화됩니다.", ar: "أوقف الميكروفون للتسجيل الصامت.", es: "Desactiva el micrófono para grabar sin sonido.", pt: "Desative o microfone para gravar sem som.", th: "ปิดไมโครโฟนเพื่อบันทึกแบบไม่มีเสียง")

    // Camera Controls
    static let cameraControls = t(zh: "相机控制", zhHant: "相機控制", en: "Camera Controls", de: "Kamerasteuerung", fr: "Contrôles de l'appareil photo", ja: "カメラコントロール", ko: "카메라 제어", ar: "عناصر تحكم الكاميرا", es: "Controles de cámara", pt: "Controles da câmera", th: "การควบคุมกล้อง")
    static let videoStabilization = t(zh: "视频防抖", zhHant: "影片防手震", en: "Video Stabilization", de: "Video-Stabilisierung", fr: "Stabilisation vidéo", ja: "手ぶれ補正", ko: "동영상 손떨림 보정", ar: "تثبيت الفيديو", es: "Estabilización de vídeo", pt: "Estabilização de vídeo", th: "ลดการสั่นไหวของวิดีโอ")
    static let lockExposure = t(zh: "锁定曝光", zhHant: "鎖定曝光", en: "Lock Exposure", de: "Belichtung sperren", fr: "Verrouiller l'exposition", ja: "露出を固定", ko: "노출 고정", ar: "قفل التعريض", es: "Bloquear exposición", pt: "Travar exposição", th: "ล็อกค่าแสง")
    static let lockFocus = t(zh: "锁定对焦", zhHant: "鎖定對焦", en: "Lock Focus", de: "Fokus sperren", fr: "Verrouiller la mise au point", ja: "フォーカスを固定", ko: "초점 고정", ar: "قفل التركيز", es: "Bloquear enfoque", pt: "Travar foco", th: "ล็อกโฟกัส")
    static let lockWhiteBalance = t(zh: "锁定白平衡", zhHant: "鎖定白平衡", en: "Lock White Balance", de: "Weißabgleich sperren", fr: "Verrouiller la balance des blancs", ja: "ホワイトバランスを固定", ko: "화이트 밸런스 고정", ar: "قفل توازن اللون الأبيض", es: "Bloquear balance de blancos", pt: "Travar balanço de branco", th: "ล็อกไวต์บาลานซ์")
    static let cameraControlsFooter = t(zh: "锁定设置可防止录制过程中自动调整。", zhHant: "鎖定設定可防止錄影過程中自動調整。", en: "Lock settings to prevent auto-adjustment during recording.", de: "Sperre Einstellungen, um automatische Anpassungen während der Aufnahme zu verhindern.", fr: "Verrouillez les réglages pour éviter les ajustements automatiques pendant l'enregistrement.", ja: "設定を固定すると、録画中の自動調整を防げます。", ko: "설정을 고정하면 녹화 중 자동 조정을 방지할 수 있습니다.", ar: "يؤدي قفل الإعدادات إلى منع التعديل التلقائي أثناء التسجيل.", es: "Bloquea los ajustes para evitar ajustes automáticos durante la grabación.", pt: "Trave os ajustes para evitar ajustes automáticos durante a gravação.", th: "การล็อกการตั้งค่าจะป้องกันการปรับอัตโนมัติระหว่างการบันทึก")

    // Post-Processing
    static let postProcessing = t(zh: "后期处理", zhHant: "後製處理", en: "Post-Processing", de: "Nachbearbeitung", fr: "Post-traitement", ja: "後処理", ko: "후처리", ar: "المعالجة اللاحقة", es: "Posprocesamiento", pt: "Pós-processamento", th: "การประมวลผลหลังบันทึก")
    static let dualAspectRatio = t(zh: "双画幅输出", zhHant: "雙畫面比例輸出", en: "Dual Aspect Ratio Output", de: "Ausgabe in zwei Seitenverhältnissen", fr: "Sortie double format", ja: "2アスペクト比で出力", ko: "이중 화면비 출력", ar: "إخراج بنسبتي أبعاد", es: "Salida en dos relaciones de aspecto", pt: "Saída em duas proporções", th: "ส่งออกสองอัตราส่วนภาพ")
    static let postProcessingFooter = t(zh: "录制结束后自动生成竖屏 (9:16) 和横屏 (16:9) 两个版本。", zhHant: "錄影結束後自動產生直式 (9:16) 和橫式 (16:9) 兩個版本。", en: "Automatically generates both vertical (9:16) and horizontal (16:9) versions after recording.", de: "Erstellt nach der Aufnahme automatisch eine vertikale (9:16) und eine horizontale (16:9) Version.", fr: "Génère automatiquement une version verticale (9:16) et une version horizontale (16:9) après l'enregistrement.", ja: "録画後、縦長（9:16）と横長（16:9）の2バージョンを自動で生成します。", ko: "녹화가 끝나면 세로(9:16)와 가로(16:9) 두 버전을 자동으로 생성합니다.", ar: "يُنشئ تلقائيًا نسخة عمودية (9:16) وأخرى أفقية (16:9) بعد التسجيل.", es: "Genera automáticamente una versión vertical (9:16) y otra horizontal (16:9) tras grabar.", pt: "Gera automaticamente uma versão vertical (9:16) e uma horizontal (16:9) após a gravação.", th: "สร้างเวอร์ชันแนวตั้ง (9:16) และแนวนอน (16:9) โดยอัตโนมัติหลังการบันทึก")

    // Video Output
    static let videoOutput = t(zh: "录像输出", zhHant: "錄影輸出", en: "Video Output", de: "Videoausgabe", fr: "Sortie vidéo", ja: "動画の出力", ko: "동영상 출력", ar: "إخراج الفيديو", es: "Salida de vídeo", pt: "Saída de vídeo", th: "เอาต์พุตวิดีโอ")
    static let saveFrontVideo = t(zh: "前置摄像头录像", zhHant: "前置相機錄影", en: "Front Camera Video", de: "Frontkamera-Video", fr: "Vidéo caméra avant", ja: "前面カメラの動画", ko: "전면 카메라 동영상", ar: "فيديو الكاميرا الأمامية", es: "Vídeo de cámara frontal", pt: "Vídeo da câmera frontal", th: "วิดีโอกล้องหน้า")
    static let saveBackVideo = t(zh: "后置摄像头录像", zhHant: "後置相機錄影", en: "Back Camera Video", de: "Rückkamera-Video", fr: "Vidéo caméra arrière", ja: "背面カメラの動画", ko: "후면 카메라 동영상", ar: "فيديو الكاميرا الخلفية", es: "Vídeo de cámara trasera", pt: "Vídeo da câmera traseira", th: "วิดีโอกล้องหลัง")
    static let saveCompositeVideo = t(zh: "合成画面录像", zhHant: "合成畫面錄影", en: "Composite Video", de: "Zusammengesetztes Video", fr: "Vidéo composite", ja: "合成動画", ko: "합성 동영상", ar: "فيديو مركّب", es: "Vídeo compuesto", pt: "Vídeo composto", th: "วิดีโอรวมภาพ")
    static let videoOutputFooter = t(zh: "默认生成三个视频文件：前置、后置独立录像及当前布局的合成画面。", zhHant: "預設產生三個影片檔案：前置、後置獨立錄影及目前布局的合成畫面。", en: "By default generates 3 videos: front, back separate recordings and a composite of the current layout.", de: "Standardmäßig werden 3 Videos erstellt: separate Aufnahmen von Front- und Rückkamera sowie ein zusammengesetztes Video des aktuellen Layouts.", fr: "Génère par défaut 3 vidéos : les enregistrements séparés de la caméra avant et arrière, et une vidéo composite de la disposition actuelle.", ja: "既定では、前面・背面の個別録画と、現在のレイアウトの合成動画の3本を生成します。", ko: "기본적으로 전면·후면 개별 녹화본과 현재 레이아웃의 합성 영상, 총 3개의 동영상을 생성합니다.", ar: "يُنشئ افتراضيًا 3 ملفات فيديو: تسجيلان منفصلان للكاميرا الأمامية والخلفية، وفيديو مركّب للتخطيط الحالي.", es: "De forma predeterminada genera 3 vídeos: grabaciones separadas de cámara frontal y trasera, y un vídeo compuesto con el diseño actual.", pt: "Por padrão, gera 3 vídeos: gravações separadas das câmeras frontal e traseira, e um vídeo composto com o layout atual.", th: "โดยค่าเริ่มต้นจะสร้างวิดีโอ 3 ไฟล์: การบันทึกแยกของกล้องหน้า กล้องหลัง และภาพรวมตามเลย์เอาต์ปัจจุบัน")

    // About
    static let about = t(zh: "关于", zhHant: "關於", en: "About", de: "Über", fr: "À propos", ja: "情報", ko: "정보", ar: "حول", es: "Acerca de", pt: "Sobre", th: "เกี่ยวกับ")
    static let privacyPolicy = t(zh: "隐私政策", zhHant: "隱私權政策", en: "Privacy Policy", de: "Datenschutzerklärung", fr: "Politique de confidentialité", ja: "プライバシーポリシー", ko: "개인정보 처리방침", ar: "سياسة الخصوصية", es: "Política de privacidad", pt: "Política de privacidade", th: "นโยบายความเป็นส่วนตัว")
    static let copyright = t(zh: "© 2026 EchoLinkLab · 保留所有权利", zhHant: "© 2026 EchoLinkLab · 保留所有權利", en: "© 2026 EchoLinkLab. All rights reserved.", de: "© 2026 EchoLinkLab. Alle Rechte vorbehalten.", fr: "© 2026 EchoLinkLab. Tous droits réservés.", ja: "© 2026 EchoLinkLab. All rights reserved.", ko: "© 2026 EchoLinkLab. 모든 권리 보유.", ar: "© 2026 EchoLinkLab. جميع الحقوق محفوظة.", es: "© 2026 EchoLinkLab. Todos los derechos reservados.", pt: "© 2026 EchoLinkLab. Todos os direitos reservados.", th: "© 2026 EchoLinkLab. ขอสงวนลิขสิทธิ์")

    // Privacy Policy
    static let privacyTitle = t(zh: "隐私政策", zhHant: "隱私權政策", en: "Privacy Policy", de: "Datenschutzerklärung", fr: "Politique de confidentialité", ja: "プライバシーポリシー", ko: "개인정보 처리방침", ar: "سياسة الخصوصية", es: "Política de privacidad", pt: "Política de privacidade", th: "นโยบายความเป็นส่วนตัว")
    static let privacyLastUpdated = t(zh: "最后更新：2026年12月", zhHant: "最後更新：2026年12月", en: "Last updated: December 2026", de: "Zuletzt aktualisiert: Dezember 2026", fr: "Dernière mise à jour : décembre 2026", ja: "最終更新：2026年12月", ko: "최종 업데이트: 2026년 12월", ar: "آخر تحديث: ديسمبر 2026", es: "Última actualización: diciembre de 2026", pt: "Última atualização: dezembro de 2026", th: "อัปเดตล่าสุด: ธันวาคม 2026")
    static let privacyIntro = t(zh: "双视相机 尊重您的隐私。除通过 App Store 加载价格、购买与恢复购买需联网外，本应用离线运行，不会收集、存储或传输任何个人数据。", zhHant: "雙視相機 尊重你的隱私。除透過 App Store 載入價格、購買與恢復購買需連網外，本 App 離線運作，不會收集、儲存或傳輸任何個人資料。", en: "DualView Camera respects your privacy. Apart from loading the price, purchasing and restoring through the App Store, which require an internet connection, the app works offline and does not collect, store, or transmit any personal data.", de: "DualView Camera respektiert deine Privatsphäre. Abgesehen vom Laden des Preises sowie Kauf und Wiederherstellung über den App Store, die eine Internetverbindung erfordern, arbeitet die App offline und erfasst, speichert oder überträgt keine personenbezogenen Daten.", fr: "DualView Camera respecte votre vie privée. Hormis le chargement du prix, l'achat et la restauration via l'App Store, qui nécessitent une connexion Internet, l'app fonctionne hors ligne et ne collecte, ne stocke ni ne transmet aucune donnée personnelle.", ja: "DualView Camera はあなたのプライバシーを尊重します。App Store での価格の読み込み、購入、復元にはインターネット接続が必要ですが、それ以外は本アプリはオフラインで動作し、個人データを収集・保存・送信しません。", ko: "DualView Camera는 사용자의 개인정보를 존중합니다. App Store를 통한 가격 불러오기, 구매 및 복원에는 인터넷 연결이 필요하며, 그 외에는 이 앱이 오프라인으로 동작하고 개인 데이터를 수집, 저장 또는 전송하지 않습니다.", ar: "يحترم DualView Camera خصوصيتك. بصرف النظر عن تحميل السعر والشراء والاستعادة عبر App Store والتي تتطلب اتصالاً بالإنترنت، يعمل التطبيق دون اتصال ولا يجمع أي بيانات شخصية أو يخزنها أو ينقلها.", es: "DualView Camera respeta tu privacidad. Salvo para cargar el precio, comprar y restaurar a través del App Store, que requieren conexión a Internet, la app funciona sin conexión y no recopila, almacena ni transmite ningún dato personal.", pt: "O DualView Camera respeita sua privacidade. Exceto para carregar o preço, comprar e restaurar pela App Store, que exigem conexão com a internet, o app funciona offline e não coleta, armazena nem transmite dados pessoais.", th: "DualView Camera เคารพความเป็นส่วนตัวของคุณ แอปทำงานออฟไลน์ และไม่เก็บ รวบรวม จัดเก็บ หรือส่งข้อมูลส่วนบุคคลใดๆ ยกเว้นการโหลดราคา การซื้อ และการกู้คืนผ่าน App Store ซึ่งต้องใช้อินเทอร์เน็ต")
    static let privacyCameraTitle = t(zh: "摄像头与麦克风", zhHant: "相機與麥克風", en: "Camera & Microphone", de: "Kamera & Mikrofon", fr: "Caméra et microphone", ja: "カメラとマイク", ko: "카메라 및 마이크", ar: "الكاميرا والميكروفون", es: "Cámara y micrófono", pt: "Câmera e microfone", th: "กล้องและไมโครโฟน")
    static let privacyCameraDesc = t(zh: "本应用使用您设备的摄像头和麦克风仅用于录制视频。所有录制内容均在您的设备本地处理。", zhHant: "本 App 使用你裝置的相機和麥克風僅用於錄影。所有錄影內容均在你的裝置本機處理。", en: "The app uses your device's cameras and microphone solely for recording video. All recordings are processed locally on your device.", de: "Diese App verwendet die Kameras und das Mikrofon deines Geräts ausschließlich zur Videoaufnahme. Alle Aufnahmen werden lokal auf deinem Gerät verarbeitet.", fr: "Cette app utilise les caméras et le microphone de votre appareil uniquement pour enregistrer des vidéos. Tous les enregistrements sont traités localement sur votre appareil.", ja: "本アプリは端末のカメラとマイクを動画の録画のみに使用します。録画内容はすべて端末内で処理されます。", ko: "이 앱은 기기의 카메라와 마이크를 동영상 녹화 용도로만 사용합니다. 모든 녹화물은 기기에서 로컬로 처리됩니다.", ar: "يستخدم هذا التطبيق كاميرات جهازك وميكروفونه لتسجيل الفيديو فقط. تتم معالجة جميع التسجيلات محليًا على جهازك.", es: "Esta app usa las cámaras y el micrófono de tu dispositivo únicamente para grabar vídeo. Todas las grabaciones se procesan localmente en tu dispositivo.", pt: "Este app usa as câmeras e o microfone do seu dispositivo apenas para gravar vídeos. Todas as gravações são processadas localmente no seu dispositivo.", th: "แอปใช้กล้องและไมโครโฟนของอุปกรณ์เพื่อบันทึกวิดีโอเท่านั้น เนื้อหาการบันทึกทั้งหมดประมวลผลบนอุปกรณ์ของคุณ")
    static let privacyLibraryTitle = t(zh: "相册", zhHant: "相簿", en: "Photo Library", de: "Fotomediathek", fr: "Photothèque", ja: "写真ライブラリ", ko: "사진 보관함", ar: "مكتبة الصور", es: "Fototeca", pt: "Fotos", th: "คลังรูปภาพ")
    static let privacyLibraryDesc = t(zh: "录制的视频直接保存到您设备的相册中。不会上传任何数据到任何服务器。", zhHant: "錄影的影片直接儲存到你裝置的相簿中。不會上傳任何資料到任何伺服器。", en: "Recorded videos are saved directly to your device's photo library. No data is uploaded to any server.", de: "Aufnahmen werden direkt in der Fotomediathek deines Geräts gespeichert. Es werden keine Daten auf einen Server hochgeladen.", fr: "Les vidéos enregistrées sont sauvegardées directement dans la photothèque de votre appareil. Aucune donnée n'est envoyée à un serveur.", ja: "録画した動画は端末の写真ライブラリに直接保存されます。いかなるサーバーにもデータは送信されません。", ko: "녹화한 동영상은 기기의 사진 보관함에 바로 저장됩니다. 어떤 데이터도 서버로 업로드되지 않습니다.", ar: "تُحفظ الفيديوهات المسجلة مباشرةً في مكتبة الصور على جهازك. لا تُرفع أي بيانات إلى أي خادم.", es: "Los vídeos grabados se guardan directamente en la fototeca de tu dispositivo. No se sube ningún dato a ningún servidor.", pt: "Os vídeos gravados são salvos diretamente na biblioteca de fotos do seu dispositivo. Nenhum dado é enviado a nenhum servidor.", th: "วิดีโอที่บันทึกจะถูกบันทึกโดยตรงลงในคลังรูปภาพของอุปกรณ์ ไม่มีการอัปโหลดข้อมูลใดๆ ไปยังเซิร์ฟเวอร์")
    static let privacyNoDataTitle = t(zh: "无数据收集", zhHant: "無資料收集", en: "No Data Collection", de: "Keine Datenerfassung", fr: "Aucune collecte de données", ja: "データ収集なし", ko: "데이터 수집 없음", ar: "لا نجمع أي بيانات", es: "Sin recopilación de datos", pt: "Sem coleta de dados", th: "ไม่มีการเก็บข้อมูล")
    static let privacyNoDataDesc = t(zh: "我们不收集任何分析数据、崩溃报告、设备标识符或其他信息。本应用没有后端服务器；仅通过 App Store 加载价格、购买与恢复购买时会联网，不会向任何其他服务器发送数据。", zhHant: "我們不收集任何分析資料、當機報告、裝置識別碼或其他資訊。本 App 沒有後端伺服器；僅透過 App Store 載入價格、購買與恢復購買時會連網，不會向任何其他伺服器傳送資料。", en: "We do not collect analytics, crash reports, device identifiers, or any other information. The app has no backend server; it connects to the network only when loading the price, purchasing or restoring through the App Store, and sends no data to any other server.", de: "Wir erfassen keine Analysedaten, Absturzberichte, Gerätekennungen oder sonstige Informationen. Die App hat keinen Backend-Server; sie verbindet sich nur beim Laden des Preises sowie bei Kauf oder Wiederherstellung über den App Store mit dem Netzwerk und sendet keine Daten an andere Server.", fr: "Nous ne collectons aucune donnée d'analyse, aucun rapport de plantage, aucun identifiant d'appareil ni aucune autre information. L'app n'a pas de serveur backend ; elle se connecte au réseau uniquement pour charger le prix, acheter ou restaurer via l'App Store, et n'envoie aucune donnée à un autre serveur.", ja: "分析データ、クラッシュレポート、端末識別子、その他の情報は一切収集しません。本アプリにはバックエンドサーバーはありません。App Store での価格の読み込み、購入、復元のときのみネットワークに接続し、他のサーバーにデータを送信することはありません。", ko: "분석 데이터, 충돌 보고서, 기기 식별자 또는 기타 정보를 수집하지 않습니다. 이 앱에는 백엔드 서버가 없으며, App Store를 통한 가격 불러오기, 구매 또는 복원 시에만 네트워크에 연결하고 다른 서버로 데이터를 전송하지 않습니다.", ar: "لا نجمع أي بيانات تحليلية أو تقارير أعطال أو معرّفات أجهزة أو أي معلومات أخرى. لا يحتوي التطبيق على خادم خلفي؛ يتصل بالشبكة فقط عند تحميل السعر أو الشراء أو الاستعادة عبر App Store، ولا يرسل أي بيانات إلى أي خادم آخر.", es: "No recopilamos análisis, informes de bloqueo, identificadores de dispositivo ni ninguna otra información. La app no tiene servidor backend; solo se conecta a la red para cargar el precio, comprar o restaurar a través del App Store, y no envía datos a ningún otro servidor.", pt: "Não coletamos dados de análise, relatórios de falhas, identificadores de dispositivo nem qualquer outra informação. O app não tem servidor backend; conecta-se à rede apenas para carregar o preço, comprar ou restaurar pela App Store, e não envia dados a nenhum outro servidor.", th: "เราไม่เก็บข้อมูลการวิเคราะห์ รายงานความขัดข้อง ตัวระบุอุปกรณ์ หรือข้อมูลอื่นใด แอปไม่มีเซิร์ฟเวอร์หลังบ้าน และจะเชื่อมต่อเครือข่ายเฉพาะเมื่อโหลดราคา ซื้อ หรือกู้คืนผ่าน App Store เท่านั้น โดยไม่ส่งข้อมูลไปยังเซิร์ฟเวอร์อื่น")
    static let privacyNoAdsTitle = t(zh: "无广告", zhHant: "無廣告", en: "No Advertising", de: "Keine Werbung", fr: "Aucune publicité", ja: "広告なし", ko: "광고 없음", ar: "بلا إعلانات", es: "Sin publicidad", pt: "Sem anúncios", th: "ไม่มีโฆษณา")
    static let privacyNoAdsDesc = t(zh: "本应用不包含任何广告，也不包含任何第三方跟踪 SDK。", zhHant: "本 App 不包含任何廣告，也不包含任何第三方追蹤 SDK。", en: "This app contains no advertisements and no third-party tracking SDKs.", de: "Diese App enthält keine Werbung und keine Tracking-SDKs von Drittanbietern.", fr: "Cette app ne contient aucune publicité et aucun SDK de suivi tiers.", ja: "本アプリには広告もサードパーティのトラッキングSDKも含まれていません。", ko: "이 앱에는 광고와 제3자 추적 SDK가 포함되어 있지 않습니다.", ar: "لا يحتوي هذا التطبيق على أي إعلانات أو أي حزم SDK تتبع تابعة لجهات خارجية.", es: "Esta app no contiene anuncios ni SDK de seguimiento de terceros.", pt: "Este app não contém anúncios nem SDKs de rastreamento de terceiros.", th: "แอปนี้ไม่มีโฆษณาและไม่มี SDK ติดตามของบุคคลที่สาม")

    // Errors
    static let dualCameraNotSupported = t(zh: "此设备不支持双摄像头录制", zhHant: "此裝置不支援雙鏡頭錄影", en: "Dual camera not supported on this device", de: "Dual-Kamera wird auf diesem Gerät nicht unterstützt", fr: "Double caméra non prise en charge sur cet appareil", ja: "このデバイスはデュアルカメラ録画に対応していません", ko: "이 기기에서는 듀얼 카메라 녹화를 지원하지 않습니다", ar: "الكاميرا المزدوجة غير مدعومة على هذا الجهاز", es: "La doble cámara no es compatible con este dispositivo", pt: "Câmera dupla não é compatível com este dispositivo", th: "อุปกรณ์นี้ไม่รองรับการบันทึกด้วยกล้องคู่")
    static let dualCameraRequiresNewerDevice = t(zh: "此设备不支持双摄像头录制，需要 iPhone XS 或更新机型", zhHant: "此裝置不支援雙鏡頭錄影，需要 iPhone XS 或後續機型", en: "Dual camera not supported on this device. Requires iPhone XS or later.", de: "Dual-Kamera wird auf diesem Gerät nicht unterstützt. Erfordert iPhone XS oder neuer.", fr: "Double caméra non prise en charge sur cet appareil. Nécessite un iPhone XS ou ultérieur.", ja: "このデバイスはデュアルカメラ録画に対応していません。iPhone XS 以降が必要です。", ko: "이 기기에서는 듀얼 카메라 녹화를 지원하지 않습니다. iPhone XS 이상이 필요합니다.", ar: "الكاميرا المزدوجة غير مدعومة على هذا الجهاز. يتطلب iPhone XS أو أحدث.", es: "La doble cámara no es compatible con este dispositivo. Requiere iPhone XS o posterior.", pt: "Câmera dupla não é compatível com este dispositivo. Requer iPhone XS ou mais recente.", th: "อุปกรณ์นี้ไม่รองรับการบันทึกด้วยกล้องคู่ ต้องใช้ iPhone XS หรือรุ่นใหม่กว่า")
    static let cameraPermissionDenied = t(zh: "相机权限被拒绝，请在「设置 > 隐私与安全性 > 相机」中开启", zhHant: "相機權限被拒絕，請在「設定 > 隱私與安全性 > 相機」中開啟", en: "Camera permission denied. Please enable in Settings > Privacy > Camera.", de: "Kameraberechtigung verweigert. Bitte unter „Einstellungen > Datenschutz & Sicherheit > Kamera“ aktivieren.", fr: "Autorisation d'accès à l'appareil photo refusée. Veuillez l'activer dans « Réglages > Confidentialité et sécurité > Appareil photo ».", ja: "カメラのアクセス許可が拒否されています。「設定 > プライバシーとセキュリティ > カメラ」で許可してください。", ko: "카메라 권한이 거부되었습니다. '설정 > 개인정보 보호 및 보안 > 카메라'에서 허용해 주세요.", ar: "تم رفض إذن الكاميرا. يُرجى تفعيله من «الإعدادات > الخصوصية والأمان > الكاميرا».", es: "Permiso de cámara denegado. Actívalo en «Ajustes > Privacidad y seguridad > Cámara».", pt: "Permissão da câmera negada. Ative em \"Ajustes > Privacidade e Segurança > Câmera\".", th: "การอนุญาตให้ใช้กล้องถูกปฏิเสธ โปรดเปิดใช้งานใน “การตั้งค่า > ความเป็นส่วนตัวและความปลอดภัย > กล้อง”")

    // MARK: - Paywall
    static let paywallUnlock = t(zh: "立即解锁 Pro", zhHant: "立即解鎖 Pro", en: "Unlock Pro Now", de: "Jetzt Pro freischalten", fr: "Débloquer Pro maintenant", ja: "今すぐ Pro を解除", ko: "지금 Pro 잠금 해제", ar: "افتح Pro الآن", es: "Desbloquear Pro ahora", pt: "Desbloquear Pro agora", th: "ปลดล็อก Pro ทันที")
    static let paywallRestore = t(zh: "恢复购买", zhHant: "恢復購買", en: "Restore Purchase", de: "Kauf wiederherstellen", fr: "Restaurer l'achat", ja: "購入を復元", ko: "구입 복원", ar: "استعادة الشراء", es: "Restaurar compra", pt: "Restaurar compra", th: "กู้คืนการซื้อ")

    // Value propositions
    static let vpUnlockTitle = t(zh: "解锁全部高级功能", zhHant: "解鎖全部進階功能", en: "Unlock all premium features", de: "Alle Premium-Funktionen freischalten", fr: "Débloquez toutes les fonctionnalités premium", ja: "すべてのプレミアム機能を解除", ko: "모든 프리미엄 기능 잠금 해제", ar: "افتح جميع الميزات المميزة", es: "Desbloquea todas las funciones premium", pt: "Desbloqueie todos os recursos premium", th: "ปลดล็อกฟีเจอร์พรีเมียมทั้งหมด")
    static let vpUnlockSubtitle = t(zh: "一次性购买，永久使用", zhHant: "一次性購買，永久使用", en: "One-time purchase, permanent use", de: "Einmaliger Kauf, dauerhafte Nutzung", fr: "Achat unique, utilisation permanente", ja: "一度の購入でずっと使える", ko: "일회성 구매, 영구 사용", ar: "شراء لمرة واحدة، استخدام دائم", es: "Compra única, uso permanente", pt: "Compra única, uso permanente", th: "ซื้อครั้งเดียว ใช้งานได้ตลอดไป")
    static let vpUpdatesTitle = t(zh: "未来更新免费", zhHant: "未來更新免費", en: "Free future updates", de: "Kostenlose zukünftige Updates", fr: "Mises à jour futures gratuites", ja: "今後のアップデートも無料", ko: "향후 업데이트 무료", ar: "تحديثات مستقبلية مجانية", es: "Actualizaciones futuras gratis", pt: "Atualizações futuras grátis", th: "อัปเดตในอนาคตฟรี")
    static let vpUpdatesSubtitle = t(zh: "Pro 用户享受所有后续更新", zhHant: "Pro 用戶享受所有後續更新", en: "Pro users enjoy all future updates", de: "Pro-Nutzer erhalten alle künftigen Updates", fr: "Les utilisateurs Pro profitent de toutes les futures mises à jour", ja: "Pro ユーザーはすべての今後のアップデートを利用できます", ko: "Pro 사용자는 모든 향후 업데이트를 이용할 수 있습니다", ar: "يحصل مستخدمو Pro على جميع التحديثات المستقبلية", es: "Los usuarios Pro disfrutan de todas las futuras actualizaciones", pt: "Usuários Pro recebem todas as atualizações futuras", th: "ผู้ใช้ Pro รับการอัปเดตทั้งหมดในอนาคต")
    static let vpNoAdsTitle = t(zh: "无广告体验", zhHant: "無廣告體驗", en: "Ad-free experience", de: "Werbefreie Erfahrung", fr: "Expérience sans publicité", ja: "広告なしの体験", ko: "광고 없는 경험", ar: "تجربة بلا إعلانات", es: "Experiencia sin anuncios", pt: "Experiência sem anúncios", th: "ประสบการณ์ไม่มีโฆษณา")
    static let vpNoAdsSubtitle = t(zh: "纯净使用，不受广告干扰", zhHant: "純淨使用，不受廣告干擾", en: "Clean usage, no ad interruptions", de: "Ungestörte Nutzung ohne Werbeunterbrechungen", fr: "Utilisation épurée, sans interruption publicitaire", ja: "広告に邪魔されない快適な使い心地", ko: "광고 방해 없는 깔끔한 사용", ar: "استخدام نظيف بلا مقاطعات إعلانية", es: "Uso limpio, sin interrupciones publicitarias", pt: "Uso limpo, sem interrupções de anúncios", th: "ใช้งานสะอาด ไม่มีโฆษณารบกวน")
    static let vpFamilyTitle = t(zh: "支持 Apple 家庭共享", zhHant: "支援 Apple 家人共享", en: "Apple Family Sharing supported", de: "Apple Familienfreigabe wird unterstützt", fr: "Partage familial Apple pris en charge", ja: "Apple のファミリー共有に対応", ko: "Apple 가족 공유 지원", ar: "يدعم ميزة المشاركة العائلية من Apple", es: "Compatible con En Familia de Apple", pt: "Compatível com Compartilhamento Familiar da Apple", th: "รองรับการแชร์ในครอบครัวของ Apple")
    static let vpFamilySubtitle = t(zh: "购买后家人也可使用", zhHant: "購買後家人也可使用", en: "Your family can use it too", de: "Deine Familie kann es ebenfalls nutzen", fr: "Votre famille peut aussi l'utiliser", ja: "購入後は家族も利用できます", ko: "구매 후 가족도 사용할 수 있습니다", ar: "يمكن لعائلتك استخدامه أيضًا", es: "Tu familia también puede usarla", pt: "Sua família também pode usar", th: "หลังซื้อแล้วครอบครัวของคุณก็ใช้งานได้")

    // Price card
    static let priceCardTitle = t(zh: "终身 Pro", zhHant: "終身 Pro", en: "Lifetime Pro", de: "Pro auf Lebenszeit", fr: "Pro à vie", ja: "買い切り Pro", ko: "평생 Pro", ar: "Pro مدى الحياة", es: "Pro de por vida", pt: "Pro vitalício", th: "Pro ตลอดชีพ")
    static let priceLifetime = t(zh: "一次购买 永久使用", zhHant: "一次購買 永久使用", en: "One purchase, permanent use", de: "Einmal kaufen, für immer nutzen", fr: "Un achat, une utilisation à vie", ja: "一度の購入で永久に使える", ko: "한 번 구매로 영구 사용", ar: "شراء واحد، استخدام دائم", es: "Un pago, uso permanente", pt: "Uma compra, uso permanente", th: "ซื้อครั้งเดียว ใช้งานตลอดไป")
    static let priceTrustLine = t(zh: "一次性购买 · 无隐藏费用 · 家庭共享", zhHant: "一次性購買 · 無隱藏費用 · 家人共享", en: "One-time purchase · No hidden fees · Family Sharing", de: "Einmalkauf · Keine versteckten Kosten · Familienfreigabe", fr: "Achat unique · Sans frais cachés · Partage familial", ja: "買い切り · 隠れた費用なし · ファミリー共有", ko: "일회성 구매 · 숨은 비용 없음 · 가족 공유", ar: "شراء لمرة واحدة · بلا رسوم خفية · مشاركة عائلية", es: "Pago único · Sin cargos ocultos · En Familia", pt: "Compra única · Sem taxas ocultas · Compartilhamento Familiar", th: "ซื้อครั้งเดียว · ไม่มีค่าใช้จ่ายแอบแฝง · แชร์ในครอบครัว")
    static let trustSecure = t(zh: "安全支付", zhHant: "安全付款", en: "Secure payment", de: "Sichere Zahlung", fr: "Paiement sécurisé", ja: "安全な決済", ko: "안전한 결제", ar: "دفع آمن", es: "Pago seguro", pt: "Pagamento seguro", th: "ชำระเงินอย่างปลอดภัย")
    static let trustApple = t(zh: "由 Apple 提供支付保障", zhHant: "由 Apple 提供付款保障", en: "Payment secured by Apple", de: "Zahlung durch Apple abgesichert", fr: "Paiement sécurisé par Apple", ja: "Apple による安全な決済", ko: "Apple이 보호하는 결제", ar: "دفع محمي من Apple", es: "Pago protegido por Apple", pt: "Pagamento protegido pela Apple", th: "การชำระเงินได้รับการคุ้มครองโดย Apple")
    static let paywallNetworkNote = t(zh: "加载价格、购买与恢复购买需连接网络，并通过 App Store 完成扣款。", zhHant: "載入價格、購買與恢復購買需連接網路，並透過 App Store 完成扣款。", en: "Loading the price, purchasing and restoring require an internet connection. Payment is handled by the App Store.", de: "Zum Laden des Preises sowie für Kauf und Wiederherstellung ist eine Internetverbindung erforderlich. Die Zahlung erfolgt über den App Store.", fr: "Le chargement du prix, l'achat et la restauration nécessitent une connexion Internet. Le paiement est géré par l'App Store.", ja: "価格の読み込み、購入、復元にはインターネット接続が必要です。お支払いは App Store で処理されます。", ko: "가격 불러오기, 구매, 복원에는 인터넷 연결이 필요합니다. 결제는 App Store에서 처리됩니다.", ar: "يتطلب تحميل السعر والشراء والاستعادة اتصالاً بالإنترنت. تتم عملية الدفع عبر App Store.", es: "Cargar el precio, comprar y restaurar requieren conexión a Internet. El pago se gestiona a través del App Store.", pt: "Carregar o preço, comprar e restaurar exigem conexão com a internet. O pagamento é processado pela App Store.", th: "การโหลดราคา การซื้อ และการกู้คืนต้องใช้อินเทอร์เน็ต การชำระเงินดำเนินการผ่าน App Store")

    // Time limit
    static let freeVersionLimit = t(zh: "免费版限制60秒", zhHant: "免費版限制 60 秒", en: "Free version limited to 60s", de: "Kostenlose Version auf 60 s begrenzt", fr: "Version gratuite limitée à 60 s", ja: "無料版は60秒まで", ko: "무료 버전 60초 제한", ar: "الإصدار المجاني محدود بـ 60 ثانية", es: "Versión gratuita limitada a 60 s", pt: "Versão gratuita limitada a 60 s", th: "เวอร์ชันฟรีจำกัด 60 วินาที")
    static let recordingTimeUp = t(zh: "免费版录制时间已到", zhHant: "免費版錄影時間已到", en: "Free recording time limit reached", de: "Zeitlimit der kostenlosen Version erreicht", fr: "Limite de durée de la version gratuite atteinte", ja: "無料版の録画時間の上限に達しました", ko: "무료 버전 녹화 시간이 종료되었습니다", ar: "تم بلوغ الحد الزمني للتسجيل في الإصدار المجاني", es: "Se alcanzó el límite de grabación de la versión gratuita", pt: "Limite de gravação da versão gratuita atingido", th: "ถึงขีดจำกัดเวลาบันทึกของเวอร์ชันฟรีแล้ว")
    static let videoUnavailable = t(zh: "视频文件不存在或已被删除", zhHant: "影片檔案不存在或已被刪除", en: "Video file is missing or was deleted", de: "Videodatei fehlt oder wurde gelöscht", fr: "Le fichier vidéo est manquant ou a été supprimé", ja: "動画ファイルが存在しないか、削除されています", ko: "동영상 파일이 없거나 삭제되었습니다", ar: "ملف الفيديو مفقود أو تم حذفه", es: "El archivo de vídeo no existe o se eliminó", pt: "O arquivo de vídeo está ausente ou foi excluído", th: "ไม่พบไฟล์วิดีโอหรือไฟล์ถูกลบแล้ว")
    static let secondsRemaining = t(zh: "秒", zhHant: "秒", en: "s", de: "s", fr: "s", ja: "秒", ko: "초", ar: "ث", es: "s", pt: "s", th: "วิ")

    // Free trial ended overlay
    static let freeTrialEndedTitle = t(zh: "免费体验时长已用完", zhHant: "免費體驗時間已用完", en: "Free Recording Limit Reached", de: "Kostenloses Aufnahmezeitlimit erreicht", fr: "Limite d'enregistrement gratuite atteinte", ja: "無料録画時間の上限に達しました", ko: "무료 녹화 시간 한도에 도달했습니다", ar: "تم الوصول إلى حد التسجيل المجاني", es: "Límite de grabación gratuita alcanzado", pt: "Limite de gravação gratuita atingido", th: "ถึงขีดจำกัดการบันทึกฟรีแล้ว")
    static let freeTrialEndedSubtitle = t(zh: "你已体验了双摄录制的强大功能，解锁 Pro 享受全部功能", zhHant: "你已體驗了雙鏡頭錄影的強大功能，解鎖 Pro 享受全部功能", en: "You've experienced the power of dual-camera recording. Unlock Pro for the full experience.", de: "Du hast die Leistungsfähigkeit der Dual-Kamera-Aufnahme erlebt. Schalte Pro frei, um alle Funktionen zu nutzen.", fr: "Vous avez découvert la puissance de l'enregistrement double caméra. Débloquez Pro pour profiter de toutes les fonctionnalités.", ja: "デュアルカメラ録画の便利さを体験しました。Pro を解除してすべての機能をお楽しみください。", ko: "듀얼 카메라 녹화의 강력함을 경험하셨습니다. Pro를 잠금 해제하고 모든 기능을 사용해 보세요.", ar: "لقد جربت قوة التسجيل بالكاميرا المزدوجة. افتح Pro للاستمتاع بجميع الميزات.", es: "Ya has probado la potencia de la grabación con doble cámara. Desbloquea Pro para disfrutar de todo.", pt: "Você já experimentou o poder da gravação com câmera dupla. Desbloqueie o Pro para ter todos os recursos.", th: "คุณได้ทดลองความสามารถของการบันทึกด้วยกล้องคู่แล้ว ปลดล็อก Pro เพื่อใช้ฟีเจอร์ทั้งหมด")
    static let unlockProNow = t(zh: "立即解锁 Pro", zhHant: "立即解鎖 Pro", en: "Unlock Pro Now", de: "Jetzt Pro freischalten", fr: "Débloquer Pro maintenant", ja: "今すぐ Pro を解除", ko: "지금 Pro 잠금 해제", ar: "افتح Pro الآن", es: "Desbloquear Pro ahora", pt: "Desbloquear Pro agora", th: "ปลดล็อก Pro ทันที")
    static let continueFree = t(zh: "继续使用免费版", zhHant: "繼續使用免費版", en: "Continue with Free", de: "Kostenlos weiter nutzen", fr: "Continuer avec la version gratuite", ja: "無料版で続ける", ko: "무료 버전으로 계속", ar: "المتابعة بالإصدار المجاني", es: "Continuar con la versión gratuita", pt: "Continuar com a versão gratuita", th: "ใช้เวอร์ชันฟรีต่อ")

    // MARK: - Paywall Success
    static let paywallSuccessTitle = t(zh: "已解锁全部功能", zhHant: "已解鎖全部功能", en: "All Features Unlocked", de: "Alle Funktionen freigeschaltet", fr: "Toutes les fonctionnalités débloquées", ja: "すべての機能を解除しました", ko: "모든 기능 잠금 해제됨", ar: "تم فتح جميع الميزات", es: "Todas las funciones desbloqueadas", pt: "Todos os recursos desbloqueados", th: "ปลดล็อกฟีเจอร์ทั้งหมดแล้ว")
    static let paywallSuccessSubtitle = t(zh: "感谢购买，所有 Pro 功能已永久解锁", zhHant: "感謝購買，所有 Pro 功能已永久解鎖", en: "Thank you! All Pro features are permanently unlocked", de: "Danke! Alle Pro-Funktionen sind dauerhaft freigeschaltet", fr: "Merci ! Toutes les fonctionnalités Pro sont débloquées définitivement", ja: "ご購入ありがとうございます。すべての Pro 機能が永久に解除されました", ko: "구매해 주셔서 감사합니다. 모든 Pro 기능이 영구적으로 잠금 해제되었습니다", ar: "شكرًا لك! تم فتح جميع ميزات Pro بشكل دائم", es: "¡Gracias! Todas las funciones Pro están desbloqueadas de forma permanente", pt: "Obrigado! Todos os recursos Pro foram desbloqueados permanentemente", th: "ขอบคุณสำหรับการซื้อ ฟีเจอร์ Pro ทั้งหมดถูกปลดล็อกอย่างถาวรแล้ว")
    static let paywallSuccessButton = t(zh: "开始使用", zhHant: "開始使用", en: "Get Started", de: "Loslegen", fr: "Commencer", ja: "はじめる", ko: "시작하기", ar: "ابدأ الآن", es: "Empezar", pt: "Começar", th: "เริ่มใช้งาน")

    // MARK: - Video Player
    static let confirmDelete = t(zh: "确认删除", zhHant: "確認刪除", en: "Confirm Delete", de: "Löschen bestätigen", fr: "Confirmer la suppression", ja: "削除の確認", ko: "삭제 확인", ar: "تأكيد الحذف", es: "Confirmar eliminación", pt: "Confirmar exclusão", th: "ยืนยันการลบ")
    static let delete = t(zh: "删除", zhHant: "刪除", en: "Delete", de: "Löschen", fr: "Supprimer", ja: "削除", ko: "삭제", ar: "حذف", es: "Eliminar", pt: "Excluir", th: "ลบ")
    static let cancel = t(zh: "取消", zhHant: "取消", en: "Cancel", de: "Abbrechen", fr: "Annuler", ja: "キャンセル", ko: "취소", ar: "إلغاء", es: "Cancelar", pt: "Cancelar", th: "ยกเลิก")
    static let deleteMessage = t(zh: "确定删除此视频？此操作不可撤销。", zhHant: "確定刪除此影片？此操作不可復原。", en: "Delete this video? This cannot be undone.", de: "Dieses Video löschen? Dies kann nicht rückgängig gemacht werden.", fr: "Supprimer cette vidéo ? Cette action est irréversible.", ja: "この動画を削除しますか？この操作は元に戻せません。", ko: "이 동영상을 삭제하시겠습니까? 이 작업은 되돌릴 수 없습니다.", ar: "حذف هذا الفيديو؟ لا يمكن التراجع عن هذا الإجراء.", es: "¿Eliminar este vídeo? Esta acción no se puede deshacer.", pt: "Excluir este vídeo? Esta ação não pode ser desfeita.", th: "ลบวิดีโอนี้ใช่ไหม การดำเนินการนี้ไม่สามารถย้อนกลับได้")
    static let share = t(zh: "分享", zhHant: "分享", en: "Share", de: "Teilen", fr: "Partager", ja: "共有", ko: "공유", ar: "مشاركة", es: "Compartir", pt: "Compartilhar", th: "แชร์")
    static let exportToAlbum = t(zh: "导出相册", zhHant: "匯出至相簿", en: "Export", de: "Exportieren", fr: "Exporter", ja: "書き出し", ko: "내보내기", ar: "تصدير", es: "Exportar", pt: "Exportar", th: "ส่งออกไปยังอัลบั้ม")

    // MARK: - Export
    static let exportSuccess = t(zh: "已导出", zhHant: "已匯出", en: "Exported", de: "Exportiert", fr: "Exporté", ja: "書き出しました", ko: "내보냄", ar: "تم التصدير", es: "Exportado", pt: "Exportado", th: "ส่งออกแล้ว")
    static let exportSuccessMessage = t(zh: "视频已保存到系统相册", zhHant: "影片已儲存到系統相簿", en: "Video saved to Photo Library", de: "Video in Fotomediathek gespeichert", fr: "Vidéo enregistrée dans la photothèque", ja: "動画を写真ライブラリに保存しました", ko: "동영상이 사진 보관함에 저장되었습니다", ar: "تم حفظ الفيديو في مكتبة الصور", es: "Vídeo guardado en la fototeca", pt: "Vídeo salvo nos Fotos", th: "บันทึกวิดีโอลงในคลังรูปภาพแล้ว")
    static let ok = t(zh: "确定", zhHant: "確定", en: "OK", de: "OK", fr: "OK", ja: "OK", ko: "확인", ar: "حسنًا", es: "Aceptar", pt: "OK", th: "ตกลง")

    // MARK: - Loading
    static let loadingProduct = t(zh: "商品加载中…", zhHant: "商品載入中…", en: "Loading product…", de: "Produkt wird geladen…", fr: "Chargement du produit…", ja: "商品を読み込んでいます…", ko: "제품 불러오는 중…", ar: "جارٍ تحميل المنتج…", es: "Cargando producto…", pt: "Carregando produto…", th: "กำลังโหลดสินค้า…")

    // MARK: - Presets
    static let presetHighQuality = t(zh: "高质量", zhHant: "高品質", en: "High Quality", de: "Hohe Qualität", fr: "Haute qualité", ja: "高画質", ko: "고화질", ar: "جودة عالية", es: "Alta calidad", pt: "Alta qualidade", th: "คุณภาพสูง")
    static let presetStandard = t(zh: "标准", zhHant: "標準", en: "Standard", de: "Standard", fr: "Standard", ja: "標準", ko: "표준", ar: "قياسي", es: "Estándar", pt: "Padrão", th: "มาตรฐาน")
    static let presetSpaceSaver = t(zh: "省空间", zhHant: "省空間", en: "Space Saver", de: "Speichersparend", fr: "Gain de place", ja: "容量節約", ko: "공간 절약", ar: "موفّر للمساحة", es: "Ahorro de espacio", pt: "Economizar espaço", th: "ประหยัดพื้นที่")
    static let savePreset = t(zh: "保存预设", zhHant: "儲存預設", en: "Save Preset", de: "Preset speichern", fr: "Enregistrer le préréglage", ja: "プリセットを保存", ko: "프리셋 저장", ar: "حفظ الإعداد المسبق", es: "Guardar preajuste", pt: "Salvar predefinição", th: "บันทึกพรีเซ็ต")
    static let presetName = t(zh: "预设名称", zhHant: "預設名稱", en: "Preset Name", de: "Preset-Name", fr: "Nom du préréglage", ja: "プリセット名", ko: "프리셋 이름", ar: "اسم الإعداد المسبق", es: "Nombre del preajuste", pt: "Nome da predefinição", th: "ชื่อพรีเซ็ต")
    static let save = t(zh: "保存", zhHant: "儲存", en: "Save", de: "Speichern", fr: "Enregistrer", ja: "保存", ko: "저장", ar: "حفظ", es: "Guardar", pt: "Salvar", th: "บันทึก")
    static let presets = t(zh: "预设", zhHant: "預設", en: "Presets", de: "Presets", fr: "Préréglages", ja: "プリセット", ko: "프리셋", ar: "الإعدادات المسبقة", es: "Preajustes", pt: "Predefinições", th: "พรีเซ็ต")
    static let saveCurrentAsPreset = t(zh: "保存当前设置为预设", zhHant: "儲存目前設定為預設", en: "Save Current as Preset", de: "Aktuelle Einstellungen als Preset speichern", fr: "Enregistrer les réglages actuels comme préréglage", ja: "現在の設定をプリセットとして保存", ko: "현재 설정을 프리셋으로 저장", ar: "حفظ الإعدادات الحالية كإعداد مسبق", es: "Guardar ajustes actuales como preajuste", pt: "Salvar ajustes atuais como predefinição", th: "บันทึกการตั้งค่าปัจจุบันเป็นพรีเซ็ต")

    // MARK: - Beauty
    static let beautySmoothing = t(zh: "美颜磨皮", zhHant: "美顏磨皮", en: "Beauty Smoothing", de: "Beauty-Glättung", fr: "Lissage beauté", ja: "美肌スムージング", ko: "뷰티 스무딩", ar: "تنعيم الجمال", es: "Suavizado de belleza", pt: "Suavização de beleza", th: "ปรับผิวเนียน")
    static let intensity = t(zh: "强度", zhHant: "強度", en: "Intensity", de: "Intensität", fr: "Intensité", ja: "強度", ko: "강도", ar: "الشدة", es: "Intensidad", pt: "Intensidade", th: "ความเข้ม")
    static let naturalFilter = t(zh: "自然滤镜", zhHant: "自然濾鏡", en: "Natural Filter", de: "Natürlicher Filter", fr: "Filtre naturel", ja: "ナチュラルフィルター", ko: "자연 필터", ar: "فلتر طبيعي", es: "Filtro natural", pt: "Filtro natural", th: "ฟิลเตอร์ธรรมชาติ")
    static let beauty = t(zh: "美颜", zhHant: "美顏", en: "Beauty", de: "Beauty", fr: "Beauté", ja: "美肌", ko: "뷰티", ar: "الجمال", es: "Belleza", pt: "Beleza", th: "ความงาม")
    static let beautyDescription = t(zh: "仅对前置摄像头生效，实时端侧处理，不上传任何画面。基础人脸美颜默认开启，可随时关闭；强度调节、滤镜风格、局部精修与虚拟背景为 Pro 功能。", zhHant: "僅對前置相機生效，即時裝置端處理，不上傳任何畫面。基礎人臉美顏預設開啟，可隨時關閉；強度調節、濾鏡風格、局部精修與虛擬背景為 Pro 功能。", en: "Applies to front camera only. Real-time, fully on-device — no frames ever leave your phone. Basic face beauty is on by default and can be turned off anytime; intensity, filter styles, local retouch and virtual backgrounds are Pro features.", de: "Gilt nur für die Frontkamera. Echtzeit-Verarbeitung direkt auf dem Gerät – keine Bilder verlassen dein Smartphone. Die grundlegende Gesichtsverschönerung ist standardmäßig aktiv und lässt sich jederzeit ausschalten; Intensität, Filterstile, lokale Retusche und virtuelle Hintergründe sind Pro-Funktionen.", fr: "S'applique uniquement à la caméra avant. Traitement en temps réel directement sur l'appareil — aucune image ne quitte votre téléphone. L'embellissement de base du visage est activé par défaut et peut être désactivé à tout moment ; l'intensité, les styles de filtre, la retouche locale et les arrière-plans virtuels sont des fonctions Pro.", ja: "前面カメラにのみ適用されます。端末内でリアルタイム処理され、映像が外部に送信されることはありません。基本の顔美肌は初期状態でオンになっており、いつでもオフにできます。強度調整、フィルタースタイル、部分レタッチ、仮想背景は Pro 機能です。", ko: "전면 카메라에만 적용됩니다. 기기에서 실시간으로 처리되며 어떤 영상도 휴대폰 밖으로 전송되지 않습니다. 기본 얼굴 뷰티는 기본으로 켜져 있으며 언제든 끌 수 있습니다. 강도 조절, 필터 스타일, 부분 보정, 가상 배경은 Pro 기능입니다.", ar: "يُطبَّق على الكاميرا الأمامية فقط. معالجة فورية على الجهاز بالكامل — لا تغادر أي إطارات هاتفك. تحسين الوجه الأساسي مُفعَّل افتراضيًا ويمكن إيقافه في أي وقت؛ أما ضبط الشدة وأنماط الفلاتر والتحسين الموضعي والخلفيات الافتراضية فهي ميزات Pro.", es: "Solo se aplica a la cámara frontal. Procesamiento en tiempo real totalmente en el dispositivo: ninguna imagen sale de tu teléfono. El embellecimiento facial básico está activado de forma predeterminada y puedes desactivarlo cuando quieras; la intensidad, los estilos de filtro, el retoque local y los fondos virtuales son funciones Pro.", pt: "Aplica-se apenas à câmera frontal. Processamento em tempo real totalmente no dispositivo — nenhum quadro sai do seu celular. A beleza facial básica vem ativada por padrão e pode ser desligada a qualquer momento; intensidade, estilos de filtro, retoque local e fundos virtuais são recursos Pro.", th: "มีผลเฉพาะกล้องหน้า ประมวลผลแบบเรียลไทม์บนอุปกรณ์ ไม่มีการอัปโหลดภาพใดๆ การปรับผิวหน้าพื้นฐานเปิดไว้เป็นค่าเริ่มต้นและปิดได้ทุกเมื่อ ส่วนความเข้ม สไตล์ฟิลเตอร์ รีทัชเฉพาะจุด และพื้นหลังเสมือนเป็นฟีเจอร์ Pro")

    // Filter styles (滤镜风格库)
    static let filterStyles = t(zh: "滤镜风格", zhHant: "濾鏡風格", en: "Filter Style", de: "Filterstil", fr: "Style de filtre", ja: "フィルタースタイル", ko: "필터 스타일", ar: "نمط الفلتر", es: "Estilo de filtro", pt: "Estilo de filtro", th: "สไตล์ฟิลเตอร์")
    static let filterOriginal = t(zh: "原相机", zhHant: "原相機", en: "Original", de: "Original", fr: "Original", ja: "オリジナル", ko: "원본", ar: "الأصل", es: "Original", pt: "Original", th: "ออริจินัล")
    static let filterNatural = t(zh: "自然", zhHant: "自然", en: "Natural", de: "Natürlich", fr: "Naturel", ja: "ナチュラル", ko: "자연", ar: "طبيعي", es: "Natural", pt: "Natural", th: "ธรรมชาติ")
    static let filterFresh = t(zh: "清新", zhHant: "清新", en: "Fresh", de: "Frisch", fr: "Frais", ja: "フレッシュ", ko: "청량", ar: "منعش", es: "Fresco", pt: "Fresco", th: "สดใส")
    static let filterCream = t(zh: "奶油肌", zhHant: "奶油肌", en: "Cream", de: "Creme", fr: "Crème", ja: "クリーミー", ko: "크림", ar: "كريمي", es: "Crema", pt: "Creme", th: "ครีมมี่")
    static let filterFilm = t(zh: "胶片", zhHant: "底片", en: "Film", de: "Film", fr: "Argentique", ja: "フィルム", ko: "필름", ar: "فيلم", es: "Película", pt: "Filme", th: "ฟิล์ม")
    static let filterCoolWhite = t(zh: "冷白皮", zhHant: "冷白皮", en: "Cool White", de: "Kaltweiß", fr: "Blanc froid", ja: "クールホワイト", ko: "쿨 화이트", ar: "أبيض بارد", es: "Blanco frío", pt: "Branco frio", th: "ขาวโทนเย็น")
    static let filterSunny = t(zh: "暖阳", zhHant: "暖陽", en: "Sunny", de: "Sonnig", fr: "Ensoleillé", ja: "サニー", ko: "써니", ar: "مشمس", es: "Soleado", pt: "Ensolarado", th: "แดดอุ่น")
    static let filterMono = t(zh: "高级灰", zhHant: "質感灰", en: "Muted", de: "Gedämpft", fr: "Désaturé", ja: "落ち着いたグレー", ko: "뮤티드", ar: "هادئ", es: "Apagado", pt: "Suave", th: "เทาหม่น")

    // Local retouch (局部精修)
    static let retouchTitle = t(zh: "局部精修", zhHant: "局部精修", en: "Local Retouch", de: "Lokale Retusche", fr: "Retouche locale", ja: "部分レタッチ", ko: "부분 보정", ar: "تحسين موضعي", es: "Retoque local", pt: "Retoque local", th: "รีทัชเฉพาะจุด")
    static let eyeBrighten = t(zh: "亮眼", zhHant: "亮眼", en: "Brighten Eyes", de: "Augen aufhellen", fr: "Éclaircir les yeux", ja: "目元を明るく", ko: "눈 밝게", ar: "تفتيح العينين", es: "Iluminar ojos", pt: "Iluminar olhos", th: "เพิ่มความสว่างดวงตา")
    static let lipTint = t(zh: "唇色", zhHant: "唇色", en: "Lip Tint", de: "Lippenfarbe", fr: "Teinte des lèvres", ja: "リップカラー", ko: "립 컬러", ar: "لون الشفاه", es: "Tono de labios", pt: "Tom de lábios", th: "สีปาก")
    static let teethWhiten = t(zh: "美牙", zhHant: "美牙", en: "Whiten Teeth", de: "Zähne aufhellen", fr: "Blanchir les dents", ja: "歯を白く", ko: "치아 미백", ar: "تبييض الأسنان", es: "Blanquear dientes", pt: "Clarear dentes", th: "ฟันขาว")
    static let retouchIntensity = t(zh: "精修强度", zhHant: "精修強度", en: "Retouch Level", de: "Retusche-Stärke", fr: "Niveau de retouche", ja: "レタッチ強度", ko: "보정 강도", ar: "مستوى التحسين", es: "Nivel de retoque", pt: "Nível de retoque", th: "ระดับการรีทัช")
    static let retouchFooter = t(zh: "基于端侧人脸关键点，逐项增强，无人脸时自动关闭。", zhHant: "基於裝置端人臉關鍵點，逐項增強，無人臉時自動關閉。", en: "Per-item enhancement from on-device face landmarks; auto-disabled when no face is detected.", de: "Einzelne Verbesserungen auf Basis von Gesichtsmerkmalen direkt auf dem Gerät; automatisch deaktiviert, wenn kein Gesicht erkannt wird.", fr: "Améliorations individuelles basées sur les points du visage traités sur l'appareil ; désactivé automatiquement si aucun visage n'est détecté.", ja: "端末内の顔ランドマークに基づき項目ごとに補正。顔が検出されない場合は自動でオフになります。", ko: "기기 내 얼굴 랜드마크를 기반으로 항목별 보정하며, 얼굴이 감지되지 않으면 자동으로 꺼집니다.", ar: "تحسين كل عنصر على حدة بناءً على معالم الوجه على الجهاز؛ يُعطَّل تلقائيًا عند عدم اكتشاف وجه.", es: "Mejoras por elemento basadas en puntos faciales procesados en el dispositivo; se desactiva si no se detecta rostro.", pt: "Melhorias por item com base em pontos faciais processados no dispositivo; desativado automaticamente quando nenhum rosto é detectado.", th: "ปรับปรุงทีละรายการจากจุดสำคัญบนใบหน้าที่ประมวลผลบนอุปกรณ์ ปิดอัตโนมัติเมื่อตรวจไม่พบใบหน้า")

    // Virtual background (人像抠像 / 虚拟背景)
    static let backgroundTitle = t(zh: "虚拟背景", zhHant: "虛擬背景", en: "Virtual Background", de: "Virtueller Hintergrund", fr: "Arrière-plan virtuel", ja: "バーチャル背景", ko: "가상 배경", ar: "خلفية افتراضية", es: "Fondo virtual", pt: "Fundo virtual", th: "พื้นหลังเสมือน")
    static let bgOff = t(zh: "原背景", zhHant: "原背景", en: "Original", de: "Original", fr: "Original", ja: "元の背景", ko: "원본", ar: "الأصل", es: "Original", pt: "Original", th: "พื้นหลังเดิม")
    static let bgBlur = t(zh: "背景虚化", zhHant: "背景模糊", en: "Blur", de: "Unschärfe", fr: "Flou", ja: "ぼかし", ko: "흐림", ar: "ضبابي", es: "Desenfocado", pt: "Desfoque", th: "เบลอพื้นหลัง")
    static let bgGreen = t(zh: "绿幕", zhHant: "綠幕", en: "Green", de: "Grün", fr: "Vert", ja: "グリーン", ko: "그린", ar: "أخضر", es: "Verde", pt: "Verde", th: "กรีนสกรีน")
    static let bgStudio = t(zh: "摄影棚", zhHant: "攝影棚", en: "Studio", de: "Studio", fr: "Studio", ja: "スタジオ", ko: "스튜디오", ar: "استوديو", es: "Estudio", pt: "Estúdio", th: "สตูดิโอ")
    static let bgNight = t(zh: "夜空", zhHant: "夜空", en: "Night", de: "Nacht", fr: "Nuit", ja: "夜空", ko: "밤하늘", ar: "ليل", es: "Noche", pt: "Noite", th: "ท้องฟ้ายามค่ำคืน")
    static let backgroundFooter = t(zh: "端侧人像分割，仅前置摄像头生效，画面不上传。", zhHant: "裝置端人像分割，僅前置相機生效，畫面不上傳。", en: "On-device person segmentation, front camera only. Nothing leaves your phone.", de: "Personensegmentierung auf dem Gerät, nur für die Frontkamera. Nichts verlässt dein Smartphone.", fr: "Segmentation de personne sur l'appareil, caméra avant uniquement. Rien ne quitte votre téléphone.", ja: "端末内の人物セグメンテーション。前面カメラにのみ有効で、映像は送信されません。", ko: "기기 내 인물 분할, 전면 카메라에만 적용되며 영상이 전송되지 않습니다.", ar: "تقسيم الأشخاص على الجهاز، للكاميرا الأمامية فقط. لا شيء يغادر هاتفك.", es: "Segmentación de personas en el dispositivo, solo cámara frontal. Nada sale de tu teléfono.", pt: "Segmentação de pessoas no dispositivo, apenas câmera frontal. Nada sai do seu celular.", th: "แบ่งส่วนบุคคลบนอุปกรณ์ มีผลเฉพาะกล้องหน้า ภาพไม่ถูกอัปโหลด")

    // Real-time captions (实时字幕)
    static let captionsTitle = t(zh: "实时字幕", zhHant: "即時字幕", en: "Live Captions", de: "Live-Untertitel", fr: "Sous-titres en direct", ja: "リアルタイム字幕", ko: "실시간 자막", ar: "ترجمات مباشرة", es: "Subtítulos en vivo", pt: "Legendas ao vivo", th: "คำบรรยายแบบเรียลไทม์")
    static let captionsDescription = t(zh: "录制结束后在手机本地识别语音并生成字幕，烧入成片；不联网，无云端上传。", zhHant: "錄影結束後在手機本機辨識語音並產生字幕，嵌入影片；不連網，無雲端上傳。", en: "After recording, speech is transcribed on-device and burned into your video. No network, no cloud upload.", de: "Nach der Aufnahme wird Sprache direkt auf dem Gerät erkannt, als Untertitel erzeugt und ins Video eingebrannt; kein Netzwerk, kein Cloud-Upload.", fr: "Après l'enregistrement, la parole est transcrite directement sur l'appareil et incrustée dans la vidéo ; pas de réseau, pas d'envoi dans le cloud.", ja: "録画後、音声を端末内で認識して字幕を生成し、動画に焼き込みます。ネットワーク不要、クラウド送信なし。", ko: "녹화 후 기기에서 음성을 인식해 자막을 생성하고 영상에 입힙니다. 네트워크 없이, 클라우드 업로드도 없습니다.", ar: "بعد التسجيل، يتم التعرف على الكلام على الجهاز وإنشاء ترجمات ودمجها في الفيديو؛ بلا إنترنت وبلا رفع إلى السحابة.", es: "Tras grabar, el habla se transcribe en el dispositivo, se generan subtítulos y se incrustan en el vídeo; sin red ni subida a la nube.", pt: "Após a gravação, a fala é transcrita no dispositivo, gerando legendas gravadas no vídeo; sem rede e sem upload para a nuvem.", th: "หลังการบันทึก แอปจะรู้จำเสียงบนโทรศัพท์และสร้างคำบรรยายแล้วฝังลงในวิดีโอ ไม่ใช้อินเทอร์เน็ต ไม่มีการอัปโหลดขึ้นคลาวด์")
    static let captionsLanguage = t(zh: "字幕语言", zhHant: "字幕語言", en: "Caption Language", de: "Untertitelsprache", fr: "Langue des sous-titres", ja: "字幕の言語", ko: "자막 언어", ar: "لغة الترجمة", es: "Idioma de subtítulos", pt: "Idioma das legendas", th: "ภาษาของคำบรรยาย")
    static let captionLangAuto = t(zh: "自动（跟随系统）", zhHant: "自動（依照系統）", en: "Auto (system)", de: "Automatisch (System)", fr: "Auto (système)", ja: "自動（システム設定）", ko: "자동(시스템)", ar: "تلقائي (النظام)", es: "Automático (sistema)", pt: "Automático (sistema)", th: "อัตโนมัติ (ตามระบบ)")
    static let captionLangZh = t(zh: "中文", zhHant: "中文", en: "Chinese", de: "Chinesisch", fr: "Chinois", ja: "中国語", ko: "중국어", ar: "الصينية", es: "Chino", pt: "Chinês", th: "ภาษาจีน")
    static let captionLangEn = t(zh: "英文", zhHant: "英文", en: "English", de: "Englisch", fr: "Anglais", ja: "英語", ko: "영어", ar: "الإنجليزية", es: "Inglés", pt: "Inglês", th: "ภาษาอังกฤษ")
    static let captionsAuthorizing = t(zh: "正在申请语音识别权限…", zhHant: "正在申請語音辨識權限…", en: "Requesting speech recognition permission…", de: "Spracherkennungsberechtigung wird angefragt…", fr: "Demande d'autorisation de reconnaissance vocale…", ja: "音声認識の許可をリクエストしています…", ko: "음성 인식 권한을 요청하는 중…", ar: "جارٍ طلب إذن التعرف على الكلام…", es: "Solicitando permiso de reconocimiento de voz…", pt: "Solicitando permissão de reconhecimento de fala…", th: "กำลังขออนุญาตการรู้จำเสียง…")
    static let captionsDenied = t(zh: "未授予语音识别权限，无法生成字幕", zhHant: "未授予語音辨識權限，無法產生字幕", en: "Speech recognition permission denied; captions unavailable", de: "Spracherkennungsberechtigung verweigert; Untertitel nicht verfügbar", fr: "Autorisation de reconnaissance vocale refusée ; sous-titres indisponibles", ja: "音声認識の許可がないため、字幕を生成できません", ko: "음성 인식 권한이 없어 자막을 생성할 수 없습니다", ar: "تم رفض إذن التعرف على الكلام؛ الترجمات غير متاحة", es: "Permiso de reconocimiento de voz denegado; subtítulos no disponibles", pt: "Permissão de reconhecimento de fala negada; legendas indisponíveis", th: "ไม่ได้รับอนุญาตให้รู้จำเสียง ไม่สามารถสร้างคำบรรยายได้")
    static let captionsGenerating = t(zh: "正在生成字幕…", zhHant: "正在產生字幕…", en: "Generating captions…", de: "Untertitel werden erstellt…", fr: "Génération des sous-titres…", ja: "字幕を生成しています…", ko: "자막 생성 중…", ar: "جارٍ إنشاء الترجمات…", es: "Generando subtítulos…", pt: "Gerando legendas…", th: "กำลังสร้างคำบรรยาย…")
    static let captionsEmpty = t(zh: "未识别到有效语音", zhHant: "未辨識到有效語音", en: "No speech recognized", de: "Keine Sprache erkannt", fr: "Aucune parole reconnue", ja: "有効な音声を認識できませんでした", ko: "인식된 음성이 없습니다", ar: "لم يتم التعرف على أي كلام", es: "No se reconoció voz", pt: "Nenhuma fala reconhecida", th: "ไม่พบเสียงพูดที่สามารถรู้จำได้")
    static let captionsNotSupported = t(zh: "该设备不支持端侧语音识别", zhHant: "該裝置不支援裝置端語音辨識", en: "This device does not support on-device transcription", de: "Dieses Gerät unterstützt keine Transkription auf dem Gerät", fr: "Cet appareil ne prend pas en charge la transcription sur l'appareil", ja: "このデバイスは端末内音声認識に対応していません", ko: "이 기기는 기기 내 음성 인식을 지원하지 않습니다", ar: "هذا الجهاز لا يدعم التفريغ النصي على الجهاز", es: "Este dispositivo no admite transcripción en el dispositivo", pt: "Este dispositivo não é compatível com transcrição no dispositivo", th: "อุปกรณ์นี้ไม่รองรับการรู้จำเสียงบนอุปกรณ์")
    static let captionsTimedOut = t(zh: "字幕识别超时", zhHant: "字幕辨識逾時", en: "Caption recognition timed out", de: "Zeitüberschreitung bei der Untertitelerkennung", fr: "Délai dépassé pour la reconnaissance des sous-titres", ja: "字幕認識がタイムアウトしました", ko: "자막 인식 시간이 초과되었습니다", ar: "انتهت مهلة التعرف على الترجمات", es: "Se agotó el tiempo de reconocimiento de subtítulos", pt: "Tempo limite da transcrição de legendas esgotado", th: "การรู้จำคำบรรยายหมดเวลา")

    // MARK: - Watermark
    static let enableWatermark = t(zh: "启用水印", zhHant: "啟用浮水印", en: "Enable Watermark", de: "Wasserzeichen aktivieren", fr: "Activer le filigrane", ja: "透かしを有効にする", ko: "워터마크 사용", ar: "تفعيل العلامة المائية", es: "Activar marca de agua", pt: "Ativar marca d'água", th: "เปิดใช้ลายน้ำ")
    static let watermarkText = t(zh: "水印文字", zhHant: "浮水印文字", en: "Watermark Text", de: "Wasserzeichen-Text", fr: "Texte du filigrane", ja: "透かしテキスト", ko: "워터마크 텍스트", ar: "نص العلامة المائية", es: "Texto de marca de agua", pt: "Texto da marca d'água", th: "ข้อความลายน้ำ")
    static let showTime = t(zh: "显示时间", zhHant: "顯示時間", en: "Show Time", de: "Uhrzeit anzeigen", fr: "Afficher l'heure", ja: "時刻を表示", ko: "시간 표시", ar: "إظهار الوقت", es: "Mostrar hora", pt: "Mostrar hora", th: "แสดงเวลา")
    static let watermarkSectionTitle = t(zh: "水印", zhHant: "浮水印", en: "Watermark", de: "Wasserzeichen", fr: "Filigrane", ja: "透かし", ko: "워터마크", ar: "العلامة المائية", es: "Marca de agua", pt: "Marca d'água", th: "ลายน้ำ")
    static let watermarkPosition = t(zh: "位置", zhHant: "位置", en: "Position", de: "Position", fr: "Position", ja: "位置", ko: "위치", ar: "الموضع", es: "Posición", pt: "Posição", th: "ตำแหน่ง")
    static let watermarkTopLeft = t(zh: "左上", zhHant: "左上", en: "Top Left", de: "Oben links", fr: "En haut à gauche", ja: "左上", ko: "왼쪽 위", ar: "أعلى يسار", es: "Arriba a la izquierda", pt: "Superior esquerdo", th: "บนซ้าย")
    static let watermarkTopRight = t(zh: "右上", zhHant: "右上", en: "Top Right", de: "Oben rechts", fr: "En haut à droite", ja: "右上", ko: "오른쪽 위", ar: "أعلى يمين", es: "Arriba a la derecha", pt: "Superior direito", th: "บนขวา")
    static let watermarkBottomLeft = t(zh: "左下", zhHant: "左下", en: "Bottom Left", de: "Unten links", fr: "En bas à gauche", ja: "左下", ko: "왼쪽 아래", ar: "أسفل يسار", es: "Abajo a la izquierda", pt: "Inferior esquerdo", th: "ล่างซ้าย")
    static let watermarkBottomRight = t(zh: "右下", zhHant: "右下", en: "Bottom Right", de: "Unten rechts", fr: "En bas à droite", ja: "右下", ko: "오른쪽 아래", ar: "أسفل يمين", es: "Abajo a la derecha", pt: "Inferior direito", th: "ล่างขวา")

    // MARK: - Video settings options
    static let aspectRatio = t(zh: "画幅", zhHant: "畫面比例", en: "Aspect Ratio", de: "Seitenverhältnis", fr: "Format d'image", ja: "アスペクト比", ko: "화면비", ar: "نسبة الأبعاد", es: "Relación de aspecto", pt: "Proporção", th: "อัตราส่วนภาพ")
    static let aspectOriginal = t(zh: "原始", zhHant: "原始", en: "Original", de: "Original", fr: "Original", ja: "元の比率", ko: "원본", ar: "الأصل", es: "Original", pt: "Original", th: "ต้นฉบับ")
    static let bitrateHigh = t(zh: "高", zhHant: "高", en: "High", de: "Hoch", fr: "Élevé", ja: "高", ko: "높음", ar: "عالٍ", es: "Alto", pt: "Alto", th: "สูง")
    static let bitrateMedium = t(zh: "中等", zhHant: "中等", en: "Medium", de: "Mittel", fr: "Moyen", ja: "中", ko: "중간", ar: "متوسط", es: "Medio", pt: "Médio", th: "ปานกลาง")
    static let bitrateLow = t(zh: "低", zhHant: "低", en: "Low", de: "Niedrig", fr: "Faible", ja: "低", ko: "낮음", ar: "منخفض", es: "Bajo", pt: "Baixo", th: "ต่ำ")

    // MARK: - Gallery
    static let myVideos = t(zh: "我的视频", zhHant: "我的影片", en: "My Videos", de: "Meine Videos", fr: "Mes vidéos", ja: "マイ動画", ko: "내 동영상", ar: "فيديوهاتي", es: "Mis vídeos", pt: "Meus vídeos", th: "วิดีโอของฉัน")
    static let select = t(zh: "选择", zhHant: "選擇", en: "Select", de: "Auswählen", fr: "Sélectionner", ja: "選択", ko: "선택", ar: "تحديد", es: "Seleccionar", pt: "Selecionar", th: "เลือก")
    static let noVideosRecorded = t(zh: "还没有录制视频", zhHant: "還沒有錄影", en: "No videos recorded yet", de: "Noch keine Videos aufgenommen", fr: "Aucune vidéo enregistrée pour l'instant", ja: "まだ動画を録画していません", ko: "아직 녹화된 동영상이 없습니다", ar: "لم يتم تسجيل أي فيديو بعد", es: "Aún no hay vídeos grabados", pt: "Nenhum vídeo gravado ainda", th: "ยังไม่มีการบันทึกวิดีโอ")
    static let recordedVideosAppearHere = t(zh: "录制的视频将显示在这里", zhHant: "錄影的影片將顯示在這裡", en: "Recorded videos will appear here", de: "Aufgenommene Videos werden hier angezeigt", fr: "Les vidéos enregistrées apparaîtront ici", ja: "録画した動画はここに表示されます", ko: "녹화한 동영상이 여기에 표시됩니다", ar: "ستظهر الفيديوهات المسجلة هنا", es: "Los vídeos grabados aparecerán aquí", pt: "Os vídeos gravados aparecerão aqui", th: "วิดีโอที่บันทึกจะแสดงที่นี่")
    static let storageUsed = t(zh: "已用空间: ", zhHant: "已用空間: ", en: "Storage: ", de: "Speicher: ", fr: "Stockage : ", ja: "使用容量: ", ko: "사용 공간: ", ar: "التخزين: ", es: "Almacenamiento: ", pt: "Armazenamento: ", th: "พื้นที่ที่ใช้: ")

    // MARK: - Album (photos + videos)
    static let myAlbum = t(zh: "我的相册", zhHant: "我的相簿", en: "My Album", de: "Mein Album", fr: "Mon album", ja: "マイアルバム", ko: "내 앨범", ar: "ألبومي", es: "Mi álbum", pt: "Meu álbum", th: "อัลบั้มของฉัน")
    static let albumFilterAll = t(zh: "全部", zhHant: "全部", en: "All", de: "Alle", fr: "Tout", ja: "すべて", ko: "전체", ar: "الكل", es: "Todo", pt: "Tudo", th: "ทั้งหมด")
    static let albumFilterPhotos = t(zh: "照片", zhHant: "照片", en: "Photos", de: "Fotos", fr: "Photos", ja: "写真", ko: "사진", ar: "الصور", es: "Fotos", pt: "Fotos", th: "รูปภาพ")
    static let albumFilterVideos = t(zh: "视频", zhHant: "影片", en: "Videos", de: "Videos", fr: "Vidéos", ja: "動画", ko: "동영상", ar: "الفيديوهات", es: "Vídeos", pt: "Vídeos", th: "วิดีโอ")
    static let noAlbumItems = t(zh: "还没有照片或视频", zhHant: "還沒有照片或影片", en: "No photos or videos yet", de: "Noch keine Fotos oder Videos", fr: "Aucune photo ni vidéo pour l'instant", ja: "まだ写真も動画もありません", ko: "아직 사진이나 동영상이 없습니다", ar: "لا توجد صور أو فيديوهات بعد", es: "Aún no hay fotos ni vídeos", pt: "Ainda não há fotos nem vídeos", th: "ยังไม่มีรูปภาพหรือวิดีโอ")
    static let albumItemsAppearHere = t(zh: "拍摄的照片和录制的视频将显示在这里", zhHant: "拍攝的照片和錄影的影片將顯示在這裡", en: "Photos you take and videos you record will appear here", de: "Aufgenommene Fotos und Videos werden hier angezeigt", fr: "Les photos prises et les vidéos enregistrées apparaîtront ici", ja: "撮影した写真と録画した動画はここに表示されます", ko: "촬영한 사진과 녹화한 동영상이 여기에 표시됩니다", ar: "ستظهر الصور التي تلتقطها والفيديوهات التي تسجلها هنا", es: "Las fotos que tomes y los vídeos que grabes aparecerán aquí", pt: "As fotos tiradas e os vídeos gravados aparecerão aqui", th: "รูปภาพที่ถ่ายและวิดีโอที่บันทึกจะแสดงที่นี่")
    static let noPhotosTaken = t(zh: "还没有拍摄照片", zhHant: "還沒有拍攝照片", en: "No photos taken yet", de: "Noch keine Fotos aufgenommen", fr: "Aucune photo prise pour l'instant", ja: "まだ写真を撮影していません", ko: "아직 촬영한 사진이 없습니다", ar: "لم يتم التقاط أي صور بعد", es: "Aún no hay fotos tomadas", pt: "Nenhuma foto tirada ainda", th: "ยังไม่ได้ถ่ายรูปภาพ")
    static let photosAppearHere = t(zh: "拍摄的照片将显示在这里", zhHant: "拍攝的照片將顯示在這裡", en: "Photos you take will appear here", de: "Aufgenommene Fotos werden hier angezeigt", fr: "Les photos prises apparaîtront ici", ja: "撮影した写真はここに表示されます", ko: "촬영한 사진이 여기에 표시됩니다", ar: "ستظهر الصور التي تلتقطها هنا", es: "Las fotos que tomes aparecerán aquí", pt: "As fotos tiradas aparecerão aqui", th: "รูปภาพที่ถ่ายจะแสดงที่นี่")

    static func photoCount(_ count: Int) -> String {
        switch language {
        case .zhHans: return "\(count) 张照片"
        case .zhHant: return "\(count) 張照片"
        case .en: return "\(count) photos"
        case .de: return "\(count) Fotos"
        case .fr: return "\(count) photos"
        case .ja: return "\(count) 枚の写真"
        case .ko: return "사진 \(count)장"
        case .ar: return "\(count) صورة"
        case .es: return "\(count) fotos"
        case .pt: return "\(count) fotos"
        case .th: return "\(count) รูป"
        }
    }

    static func deleteSelectedItemsMessage(_ count: Int) -> String {
        switch language {
        case .zhHans: return "确定删除选中的 \(count) 项？仅删除应用内副本，系统相册中的内容不受影响。"
        case .zhHant: return "確定刪除選取的 \(count) 項？僅刪除應用程式內的副本，系統相簿中的內容不受影響。"
        case .en: return "Delete \(count) selected item(s)? Only the in-app copies are removed; items in the system Photo Library are not affected."
        case .de: return "\(count) ausgewählte(s) Element(e) löschen? Nur die In-App-Kopien werden entfernt; Inhalte in der Fotomediathek bleiben unberührt."
        case .fr: return "Supprimer \(count) élément(s) sélectionné(s) ? Seules les copies dans l'app sont supprimées ; les éléments de la photothèque système ne sont pas affectés."
        case .ja: return "選択した \(count) 件を削除しますか？アプリ内のコピーのみが削除され、システムの写真ライブラリの内容は影響を受けません。"
        case .ko: return "선택한 \(count)개 항목을 삭제하시겠습니까? 앱 내 사본만 삭제되며 시스템 사진 보관함의 항목은 영향받지 않습니다."
        case .ar: return "حذف \(count) من العناصر المحددة؟ ستتم إزالة النسخ داخل التطبيق فقط؛ لن تتأثر العناصر الموجودة في مكتبة الصور بالنظام."
        case .es: return "¿Eliminar \(count) elemento(s) seleccionado(s)? Solo se eliminan las copias dentro de la app; los elementos de la fototeca del sistema no se ven afectados."
        case .pt: return "Excluir \(count) item(ns) selecionado(s)? Apenas as cópias dentro do app são removidas; os itens da fototeca do sistema não são afetados."
        case .th: return "ลบรายการที่เลือก \(count) รายการใช่ไหม จะลบเฉพาะสำเนาในแอปเท่านั้น เนื้อหาในคลังรูปภาพของระบบจะไม่ได้รับผลกระทบ"
        }
    }

    static func videoCount(_ count: Int) -> String {
        switch language {
        case .zhHans: return "\(count) 个视频"
        case .zhHant: return "\(count) 部影片"
        case .en: return "\(count) videos"
        case .de: return "\(count) Videos"
        case .fr: return "\(count) vidéos"
        case .ja: return "\(count) 本の動画"
        case .ko: return "동영상 \(count)개"
        case .ar: return "\(count) فيديو"
        case .es: return "\(count) vídeos"
        case .pt: return "\(count) vídeos"
        case .th: return "\(count) วิดีโอ"
        }
    }

    static func deleteSelectedMessage(_ count: Int) -> String {
        switch language {
        case .zhHans: return "确定删除选中的 \(count) 个视频？此操作不可撤销。"
        case .zhHant: return "確定刪除選取的 \(count) 部影片？此操作不可復原。"
        case .en: return "Delete \(count) selected video(s)? This cannot be undone."
        case .de: return "\(count) ausgewählte(s) Video(s) löschen? Dies kann nicht rückgängig gemacht werden."
        case .fr: return "Supprimer \(count) vidéo(s) sélectionnée(s) ? Cette action est irréversible."
        case .ja: return "選択した \(count) 本の動画を削除しますか？この操作は元に戻せません。"
        case .ko: return "선택한 동영상 \(count)개를 삭제하시겠습니까? 이 작업은 되돌릴 수 없습니다."
        case .ar: return "حذف \(count) من الفيديوهات المحددة؟ لا يمكن التراجع عن هذا الإجراء."
        case .es: return "¿Eliminar \(count) vídeo(s) seleccionado(s)? Esta acción no se puede deshacer."
        case .pt: return "Excluir \(count) vídeo(s) selecionado(s)? Esta ação não pode ser desfeita."
        case .th: return "ลบวิดีโอที่เลือก \(count) รายการใช่ไหม การดำเนินการนี้ไม่สามารถย้อนกลับได้"
        }
    }

    static func deleteWithCount(_ count: Int) -> String {
        switch language {
        case .zhHans: return "删除 (\(count))"
        case .zhHant: return "刪除 (\(count))"
        case .en: return "Delete (\(count))"
        case .de: return "Löschen (\(count))"
        case .fr: return "Supprimer (\(count))"
        case .ja: return "削除 (\(count))"
        case .ko: return "삭제 (\(count))"
        case .ar: return "حذف (\(count))"
        case .es: return "Eliminar (\(count))"
        case .pt: return "Excluir (\(count))"
        case .th: return "ลบ (\(count))"
        }
    }

    // MARK: - Paywall banner
    static let proLifetimeBannerTitle = t(zh: "✨ Pro 终身升级", zhHant: "✨ Pro 終身升級", en: "✨ Pro Lifetime Upgrade", de: "✨ Pro-Upgrade auf Lebenszeit", fr: "✨ Mise à niveau Pro à vie", ja: "✨ Pro 買い切りアップグレード", ko: "✨ Pro 평생 업그레이드", ar: "✨ ترقية Pro مدى الحياة", es: "✨ Mejora Pro de por vida", pt: "✨ Upgrade Pro vitalício", th: "✨ อัปเกรด Pro ตลอดชีพ")
    static let proLifetimeBannerSubtitle = t(zh: "一次购买，永久使用全部功能", zhHant: "一次購買，永久使用全部功能", en: "One purchase, permanent access to all features", de: "Einmal kaufen, dauerhaft alle Funktionen nutzen", fr: "Un seul achat, accès permanent à toutes les fonctionnalités", ja: "一度の購入で全機能をずっと使える", ko: "한 번 구매로 모든 기능을 영구 사용", ar: "شراء واحد، وصول دائم إلى جميع الميزات", es: "Una compra, acceso permanente a todas las funciones", pt: "Uma compra, acesso permanente a todos os recursos", th: "ซื้อครั้งเดียว ใช้ฟีเจอร์ทั้งหมดได้ตลอดไป")

    // MARK: - StoreKit errors
    static let productNotAvailable = t(zh: "商品暂不可用", zhHant: "商品暫不可用", en: "Product not available", de: "Produkt nicht verfügbar", fr: "Produit indisponible", ja: "商品を利用できません", ko: "제품을 사용할 수 없습니다", ar: "المنتج غير متاح", es: "Producto no disponible", pt: "Produto indisponível", th: "สินค้ายังไม่พร้อมใช้งาน")
    static let purchasePendingApproval = t(zh: "购买等待审批中", zhHant: "購買等待核准中", en: "Purchase pending approval", de: "Kauf wartet auf Genehmigung", fr: "Achat en attente d'approbation", ja: "購入は承認待ちです", ko: "구매 승인 대기 중", ar: "الشراء بانتظار الموافقة", es: "Compra pendiente de aprobación", pt: "Compra aguardando aprovação", th: "การซื้อรอการอนุมัติ")
    static let noPreviousPurchaseFound = t(zh: "未找到之前的购买记录", zhHant: "未找到之前的購買記錄", en: "No previous purchase found", de: "Kein früherer Kauf gefunden", fr: "Aucun achat précédent trouvé", ja: "以前の購入が見つかりません", ko: "이전 구매 내역을 찾을 수 없습니다", ar: "لم يتم العثور على عملية شراء سابقة", es: "No se encontró ninguna compra anterior", pt: "Nenhuma compra anterior encontrada", th: "ไม่พบประวัติการซื้อก่อนหน้า")
    static let storeKitConfigMissing = t(zh: "无法加载商品，请检查 StoreKit 配置", zhHant: "無法載入商品，請檢查 StoreKit 配置", en: "Unable to load product. Please check the StoreKit configuration.", de: "Produkt konnte nicht geladen werden. Bitte prüfe die StoreKit-Konfiguration.", fr: "Impossible de charger le produit. Veuillez vérifier la configuration StoreKit.", ja: "商品を読み込めません。StoreKit 設定を確認してください。", ko: "제품을 불러올 수 없습니다. StoreKit 설정을 확인해 주세요.", ar: "تعذّر تحميل المنتج. يُرجى التحقق من إعداد StoreKit.", es: "No se pudo cargar el producto. Comprueba la configuración de StoreKit.", pt: "Não foi possível carregar o produto. Verifique a configuração do StoreKit.", th: "ไม่สามารถโหลดสินค้าได้ โปรดตรวจสอบการตั้งค่า StoreKit")

    static func purchaseVerificationFailed(_ detail: String) -> String {
        switch language {
        case .zhHans: return "交易验证失败: \(detail)"
        case .zhHant: return "交易驗證失敗: \(detail)"
        case .en: return "Transaction verification failed: \(detail)"
        case .de: return "Transaktionsüberprüfung fehlgeschlagen: \(detail)"
        case .fr: return "Échec de la vérification de la transaction : \(detail)"
        case .ja: return "取引の検証に失敗しました：\(detail)"
        case .ko: return "거래 검증 실패: \(detail)"
        case .ar: return "فشل التحقق من المعاملة: \(detail)"
        case .es: return "Error al verificar la transacción: \(detail)"
        case .pt: return "Falha na verificação da transação: \(detail)"
        case .th: return "การยืนยันธุรกรรมล้มเหลว: \(detail)"
        }
    }

    static func loadProductFailed(_ detail: String) -> String {
        switch language {
        case .zhHans: return "加载商品失败: \(detail)"
        case .zhHant: return "載入商品失敗: \(detail)"
        case .en: return "Failed to load product: \(detail)"
        case .de: return "Produkt konnte nicht geladen werden: \(detail)"
        case .fr: return "Échec du chargement du produit : \(detail)"
        case .ja: return "商品の読み込みに失敗しました：\(detail)"
        case .ko: return "제품 불러오기 실패: \(detail)"
        case .ar: return "فشل تحميل المنتج: \(detail)"
        case .es: return "Error al cargar el producto: \(detail)"
        case .pt: return "Falha ao carregar o produto: \(detail)"
        case .th: return "โหลดสินค้าไม่สำเร็จ: \(detail)"
        }
    }

    // MARK: - Errors & Legal (generic, localized without raw NSError text)

    static let cameraSetupFailed = t(zh: "相机初始化失败，请检查相机权限后重试", zhHant: "相機初始化失敗，請檢查相機權限後重試", en: "Camera setup failed. Check camera permission and try again.", de: "Kamera konnte nicht initialisiert werden. Prüfe die Kameraberechtigung und versuche es erneut.", fr: "Impossible d'initialiser l'appareil photo. Vérifiez l'autorisation de la caméra et réessayez.", ja: "カメラの初期化に失敗しました。カメラの許可を確認して再試行してください。", ko: "카메라 초기화에 실패했습니다. 카메라 권한을 확인한 후 다시 시도해 주세요.", ar: "فشل إعداد الكاميرا. تحقق من إذن الكاميرا وحاول مرة أخرى.", es: "No se pudo inicializar la cámara. Comprueba el permiso de cámara e inténtalo de nuevo.", pt: "Falha ao inicializar a câmera. Verifique a permissão da câmera e tente novamente.", th: "เริ่มต้นกล้องไม่สำเร็จ โปรดตรวจสอบการอนุญาตให้ใช้กล้องแล้วลองอีกครั้ง")

    static let recordingFailed = t(zh: "录制失败，请重试", zhHant: "錄影失敗，請重試", en: "Recording failed. Please try again.", de: "Aufnahme fehlgeschlagen. Bitte versuche es erneut.", fr: "Échec de l'enregistrement. Veuillez réessayer.", ja: "録画に失敗しました。もう一度お試しください。", ko: "녹화에 실패했습니다. 다시 시도해 주세요.", ar: "فشل التسجيل. يُرجى المحاولة مرة أخرى.", es: "Error al grabar. Inténtalo de nuevo.", pt: "Falha na gravação. Tente novamente.", th: "บันทึกไม่สำเร็จ โปรดลองอีกครั้ง")

    static let purchaseFailed = t(zh: "购买失败，请稍后重试", zhHant: "購買失敗，請稍後再試", en: "Purchase failed. Please try again.", de: "Kauf fehlgeschlagen. Bitte versuche es erneut.", fr: "L'achat a échoué. Veuillez réessayer.", ja: "購入に失敗しました。もう一度お試しください。", ko: "구매에 실패했습니다. 다시 시도해 주세요.", ar: "فشل الشراء. يُرجى المحاولة مرة أخرى.", es: "No se pudo completar la compra. Inténtalo de nuevo.", pt: "Falha na compra. Tente novamente.", th: "ซื้อไม่สำเร็จ โปรดลองอีกครั้งภายหลัง")

    static let restoreFailed = t(zh: "恢复购买失败，请稍后重试", zhHant: "恢復購買失敗，請稍後再試", en: "Restore failed. Please try again.", de: "Wiederherstellung fehlgeschlagen. Bitte versuche es erneut.", fr: "La restauration a échoué. Veuillez réessayer.", ja: "復元に失敗しました。もう一度お試しください。", ko: "복원에 실패했습니다. 다시 시도해 주세요.", ar: "فشل الاستعادة. يُرجى المحاولة مرة أخرى.", es: "No se pudo restaurar. Inténtalo de nuevo.", pt: "Falha ao restaurar. Tente novamente.", th: "กู้คืนการซื้อไม่สำเร็จ โปรดลองอีกครั้งภายหลัง")

    static let exportFailed = t(zh: "导出失败，请稍后重试", zhHant: "匯出失敗，請稍後再試", en: "Export failed. Please try again.", de: "Export fehlgeschlagen. Bitte versuche es erneut.", fr: "L'export a échoué. Veuillez réessayer.", ja: "書き出しに失敗しました。もう一度お試しください。", ko: "내보내기에 실패했습니다. 다시 시도해 주세요.", ar: "فشل التصدير. يُرجى المحاولة مرة أخرى.", es: "Error al exportar. Inténtalo de nuevo.", pt: "Falha ao exportar. Tente novamente.", th: "ส่งออกไม่สำเร็จ โปรดลองอีกครั้งภายหลัง")

    static let exportPermissionDenied = t(zh: "未授予相册写入权限，无法保存到相册。请在设置中允许访问。", zhHant: "未授予相簿寫入權限，無法儲存到相簿。請在設定中允許存取。", en: "Photo Library access is denied. Allow access in Settings to save the video.", de: "Kein Zugriff auf die Fotomediathek. Erlaube den Zugriff in den Einstellungen, um das Video zu speichern.", fr: "Accès à la photothèque refusé. Autorisez l'accès dans Réglages pour enregistrer la vidéo.", ja: "写真ライブラリへのアクセスが許可されていません。設定で許可すると動画を保存できます。", ko: "사진 보관함 접근이 거부되었습니다. 설정에서 접근을 허용하면 동영상을 저장할 수 있습니다.", ar: "تم رفض الوصول إلى مكتبة الصور. اسمح بالوصول من الإعدادات لحفظ الفيديو.", es: "Acceso a la fototeca denegado. Permite el acceso en Ajustes para guardar el vídeo.", pt: "Acesso à fototeca negado. Permita o acesso em Ajustes para salvar o vídeo.", th: "ไม่ได้รับอนุญาตให้เขียนลงคลังรูปภาพ จึงไม่สามารถบันทึกลงอัลบั้มได้ โปรดอนุญาตการเข้าถึงในการตั้งค่า")

    static let saveToAlbumPermissionDenied = t(zh: "无法保存到相册：未授予相册写入权限", zhHant: "無法儲存到相簿：未授予相簿寫入權限", en: "Could not save to Photos: Photo Library access denied", de: "Speichern in Fotos nicht möglich: kein Zugriff auf die Fotomediathek", fr: "Impossible d'enregistrer dans Photos : accès à la photothèque refusé", ja: "写真に保存できません：写真ライブラリへのアクセスが拒否されました", ko: "사진에 저장할 수 없습니다: 사진 보관함 접근이 거부되었습니다", ar: "تعذّر الحفظ في الصور: تم رفض الوصول إلى مكتبة الصور", es: "No se pudo guardar en Fotos: acceso a la fototeca denegado", pt: "Não foi possível salvar em Fotos: acesso à fototeca negado", th: "ไม่สามารถบันทึกลงอัลบั้มได้: ไม่ได้รับอนุญาตให้เขียนลงคลังรูปภาพ")

    static let termsOfUse = t(zh: "使用条款", zhHant: "使用條款", en: "Terms of Use", de: "Nutzungsbedingungen", fr: "Conditions d'utilisation", ja: "利用規約", ko: "이용 약관", ar: "شروط الاستخدام", es: "Condiciones de uso", pt: "Termos de Uso", th: "ข้อกำหนดการใช้งาน")

    static let support = t(zh: "支持", zhHant: "支援", en: "Support", de: "Support", fr: "Assistance", ja: "サポート", ko: "지원", ar: "الدعم", es: "Soporte", pt: "Suporte", th: "การสนับสนุน")

    static let goToSettings = t(zh: "前往设置", zhHant: "前往設定", en: "Open Settings", de: "Einstellungen öffnen", fr: "Ouvrir Réglages", ja: "設定を開く", ko: "설정 열기", ar: "فتح الإعدادات", es: "Abrir Ajustes", pt: "Abrir Ajustes", th: "ไปที่การตั้งค่า")

    static let pauseRequiresIOS18 = t(zh: "暂停录制需要 iOS 18 或更高版本", zhHant: "暫停錄影需要 iOS 18 或以上版本", en: "Pausing requires iOS 18 or later", de: "Zum Pausieren ist iOS 18 oder neuer erforderlich", fr: "La pause nécessite iOS 18 ou version ultérieure", ja: "一時停止には iOS 18 以降が必要です", ko: "일시정지는 iOS 18 이상이 필요합니다", ar: "يتطلب الإيقاف المؤقت iOS 18 أو أحدث", es: "La pausa requiere iOS 18 o posterior", pt: "Pausar requer iOS 18 ou posterior", th: "การหยุดพักการบันทึกต้องใช้ iOS 18 หรือใหม่กว่า")

    // MARK: - Dual Photo Capture

    static let photo = t(zh: "拍照", zhHant: "拍照", en: "Photo", de: "Foto", fr: "Photo", ja: "写真", ko: "사진", ar: "صورة", es: "Foto", pt: "Foto", th: "ถ่ายภาพ")

    static let photoSaved = t(zh: "照片已保存到系统相册", zhHant: "照片已儲存到系統相簿", en: "Photo saved to Photo Library", de: "Foto in Fotomediathek gespeichert", fr: "Photo enregistrée dans la photothèque", ja: "写真を写真ライブラリに保存しました", ko: "사진이 사진 보관함에 저장되었습니다", ar: "تم حفظ الصورة في مكتبة الصور", es: "Foto guardada en la fototeca", pt: "Foto salva nos Fotos", th: "บันทึกรูปภาพลงในคลังรูปภาพของระบบแล้ว")

    static let photoNotReady = t(zh: "相机画面尚未就绪，请稍后再试", zhHant: "相機畫面尚未就緒，請稍後再試", en: "Camera preview isn't ready yet. Please try again.", de: "Kameravorschau ist noch nicht bereit. Bitte versuche es erneut.", fr: "L'aperçu de la caméra n'est pas encore prêt. Veuillez réessayer.", ja: "カメラのプレビューがまだ準備できていません。もう一度お試しください。", ko: "카메라 미리보기가 아직 준비되지 않았습니다. 다시 시도해 주세요.", ar: "معاينة الكاميرا غير جاهزة بعد. يُرجى المحاولة مرة أخرى.", es: "La vista previa de la cámara aún no está lista. Inténtalo de nuevo.", pt: "A visualização da câmera ainda não está pronta. Tente novamente.", th: "ภาพตัวอย่างจากกล้องยังไม่พร้อม โปรดลองอีกครั้งภายหลัง")

    static let photoFailed = t(zh: "拍照失败，请稍后重试", zhHant: "拍照失敗，請稍後再試", en: "Couldn't take photo. Please try again.", de: "Foto konnte nicht aufgenommen werden. Bitte versuche es erneut.", fr: "Impossible de prendre la photo. Veuillez réessayer.", ja: "写真を撮影できませんでした。もう一度お試しください。", ko: "사진을 촬영하지 못했습니다. 다시 시도해 주세요.", ar: "تعذّر التقاط الصورة. يُرجى المحاولة مرة أخرى.", es: "No se pudo tomar la foto. Inténtalo de nuevo.", pt: "Não foi possível tirar a foto. Tente novamente.", th: "ถ่ายภาพไม่สำเร็จ โปรดลองอีกครั้งภายหลัง")

    // MARK: - Onboarding

    static let onboardingSkip = t(zh: "跳过", zhHant: "略過", en: "Skip", de: "Überspringen", fr: "Passer", ja: "スキップ", ko: "건너뛰기", ar: "تخطي", es: "Omitir", pt: "Pular", th: "ข้าม")

    static let onboardingNext = t(zh: "下一步", zhHant: "下一步", en: "Next", de: "Weiter", fr: "Suivant", ja: "次へ", ko: "다음", ar: "التالي", es: "Siguiente", pt: "Próximo", th: "ถัดไป")

    static let onboardingStart = t(zh: "开始使用", zhHant: "開始使用", en: "Get Started", de: "Loslegen", fr: "Commencer", ja: "はじめる", ko: "시작하기", ar: "ابدأ الآن", es: "Empezar", pt: "Começar", th: "เริ่มใช้งาน")

    static let onboardingPage1Title = t(zh: "前后双摄，同录同拍", zhHant: "前後雙攝，同錄同拍", en: "Front & back cameras together", de: "Front- und Rückkamera zugleich", fr: "Avant et arrière ensemble", ja: "前後カメラで同時に", ko: "전면·후면 카메라 동시에", ar: "الكاميرتان الأمامية والخلفية معًا", es: "Cámara frontal y trasera a la vez", pt: "Câmera frontal e traseira juntas", th: "กล้องหน้าและกล้องหลังพร้อมกัน")

    static let onboardingPage1Body = t(zh: "视频同时生成前置、后置与合成画面；拍照按当前布局合成一张双摄照片，直接保存到相册。", zhHant: "影片同時產生前置、後置與合成畫面；拍照會依目前布局合成一張雙攝照片，直接儲存到相簿。", en: "Record front and back at the same time: each video saves front, back and combined views, and a photo merges both cameras into one shot.", de: "Videos speichern Front-, Rück- und kombinierte Ansicht. Fotos fügen beide Kameras in einem Bild zusammen und landen direkt in der Fotomediathek.", fr: "Vos vidéos enregistrent l'avant, l'arrière et la vue combinée. Une photo réunit les deux caméras en une seule image, enregistrée dans Photos.", ja: "動画は前面・背面・合成の3つを同時に保存。写真は両方のカメラを1枚に合成し、写真ライブラリに保存します。", ko: "동영상은 전면, 후면, 합성 화면이 함께 저장됩니다. 사진은 두 카메라를 한 장으로 합쳐 사진 보관함에 저장합니다.", ar: "تحفظ الفيديوهات العرض الأمامي والخلفي والمدمج، وتدمج الصورة كلتا الكاميرتين في لقطة واحدة تُحفظ في الصور.", es: "Los vídeos guardan la vista frontal, trasera y combinada. Las fotos unen ambas cámaras en una sola imagen y se guardan en Fotos.", pt: "Os vídeos salvam as vistas frontal, traseira e combinada. As fotos unem as duas câmeras em uma só imagem e salvam em Fotos.", th: "วิดีโอบันทึกภาพหน้า ภาพหลัง และภาพรวมไว้พร้อมกัน ส่วนรูปภาพจะรวมกล้องทั้งสองเป็นภาพเดียวและบันทึกลงอัลบั้ม")

    static let onboardingPage2Title = t(zh: "开箱自带自然美颜", zhHant: "內建自然美顏", en: "Natural beauty, on by default", de: "Natürliche Beauty ab Werk", fr: "Beauté naturelle, activée d'office", ja: "自然な美肌を標準搭載", ko: "기본으로 켜져 있는 자연스러운 뷰티", ar: "جمال طبيعي مفعّل تلقائيًا", es: "Belleza natural activada de serie", pt: "Beleza natural ativada de fábrica", th: "ความงามธรรมชาติพร้อมใช้ทันที")

    static let onboardingPage2Body = t(zh: "基础人脸美颜默认开启，可随时在设置中关闭；滤镜、精修与虚拟背景为 Pro 功能。", zhHant: "基礎人臉美顏預設開啟，可隨時在設定中關閉；濾鏡、精修與虛擬背景為 Pro 功能。", en: "Basic face beauty is on out of the box and can be turned off anytime in Settings. Filter styles, local retouch and virtual backgrounds are Pro features.", de: "Die Basis-Beauty-Glättung ist ab Werk aktiv und lässt sich in den Einstellungen jederzeit ausschalten. Filterstile, lokale Retusche und virtuelle Hintergründe sind Pro-Funktionen.", fr: "Le lissage beauté de base est activé par défaut et se désactive à tout moment dans Réglages. Styles de filtre, retouche locale et arrière-plans virtuels sont des fonctions Pro.", ja: "ベーシックな美肌補正は最初からオンで、設定からいつでもオフにできます。フィルタースタイル、部分レタッチ、仮想背景は Pro 機能です。", ko: "기본 뷰티 보정은 처음부터 켜져 있으며 설정에서 언제든 끌 수 있습니다. 필터 스타일, 부분 보정, 가상 배경은 Pro 기능입니다.", ar: "تنعيم الجمال الأساسي مفعّل افتراضيًا ويمكن إيقافه في أي وقت من الإعدادات. أنماط الفلاتر والتحسين الموضعي والخلفيات الافتراضية من ميزات Pro.", es: "El suavizado de belleza básico viene activado y se puede desactivar cuando quieras en Ajustes. Los estilos de filtro, el retoque local y los fondos virtuales son funciones Pro.", pt: "A suavização de beleza básica já vem ativada e pode ser desligada a qualquer momento em Ajustes. Estilos de filtro, retoque local e fundos virtuais são recursos Pro.", th: "การปรับผิวเบื้องต้นเปิดใช้งานไว้แล้ว และปิดได้ทุกเมื่อในการตั้งค่า สไตล์ฟิลเตอร์ การรีทัชเฉพาะจุด และพื้นหลังเสมือนเป็นฟีเจอร์ Pro")

    static let onboardingPage3Title = t(zh: "本机处理，安心保存", zhHant: "本機處理，安心儲存", en: "Private by design, saved to Photos", de: "Auf dem Gerät verarbeitet, sicher gespeichert", fr: "Traité sur l'appareil, enregistré en sécurité", ja: "端末内で処理、安心して保存", ko: "기기에서 처리하고 안전하게 저장", ar: "معالجة على الجهاز وحفظ آمن", es: "Procesado en el dispositivo y guardado seguro", pt: "Processado no aparelho e salvo com segurança", th: "ประมวลผลในเครื่อง บันทึกอย่างปลอดภัย")

    static let onboardingPage3Body = t(zh: "拍摄与美颜都在设备端完成，不上传任何画面；成片保存到系统相册。免费版单次录像最长 60 秒，Pro 解锁不限时长与全部功能。", zhHant: "拍攝與美顏都在裝置端完成，不上傳任何畫面；成品儲存到系統相簿。免費版單次錄影最長 60 秒，Pro 解鎖不限時長與全部功能。", en: "Capture and beauty run entirely on your device — nothing is uploaded. Videos and photos save to your photo library. Free recordings last up to 60 seconds; Pro unlocks unlimited length and every feature.", de: "Aufnahme und Beauty laufen komplett auf deinem Gerät – nichts wird hochgeladen. Ergebnisse landen in der Fotomediathek. Kostenlose Aufnahmen dauern bis zu 60 Sekunden; Pro schaltet unbegrenzte Länge und alle Funktionen frei.", fr: "Prise de vue et beauté fonctionnent entièrement sur votre appareil, rien n'est envoyé. Les résultats sont enregistrés dans Photos. En version gratuite, les vidéos durent jusqu'à 60 s ; Pro débloque la durée illimitée et toutes les fonctionnalités.", ja: "撮影も美肌補正もすべて端末内で処理し、何もアップロードしません。写真と動画は写真ライブラリに保存されます。無料版の録画は最長60秒、Pro で時間制限なしと全機能が解放されます。", ko: "촬영과 뷰티 보정은 모두 기기 안에서 처리되며 아무것도 업로드되지 않습니다. 결과물은 사진 보관함에 저장됩니다. 무료 버전 녹화는 최대 60초이며, Pro는 무제한 시간과 모든 기능을 제공합니다.", ar: "التصوير والجمال يعملان بالكامل على جهازك ولا يُرفع أي شيء. تُحفظ النتائج في مكتبة الصور. تسجيل النسخة المجانية حتى 60 ثانية، وPro يفتح المدة غير المحدودة وجميع الميزات.", es: "La captura y la belleza se procesan totalmente en tu dispositivo: nada se sube. Los resultados se guardan en Fotos. En la versión gratuita la grabación dura hasta 60 s; Pro desbloquea duración ilimitada y todas las funciones.", pt: "Captura e beleza rodam totalmente no seu aparelho — nada é enviado. Os resultados vão para o Fotos. Na versão gratuita, a gravação dura até 60 s; o Pro libera duração ilimitada e todos os recursos.", th: "การถ่ายภาพและปรับผิวทำในเครื่องทั้งหมด ไม่มีการอัปโหลดใด ๆ ผลลัพธ์จะบันทึกลงอัลบั้ม เวอร์ชันฟรีบันทึกได้สูงสุด 60 วินาที ส่วน Pro ปลดล็อกเวลาไม่จำกัดและทุกฟีเจอร์")

    // MARK: - What's New (upgrade highlight)

    static let whatsNewTitle = t(zh: "这次更新了什么", zhHant: "這次更新了什麼", en: "What's new in this update", de: "Das ist neu in dieser Version", fr: "Nouveautés de cette version", ja: "このアップデートの新機能", ko: "이번 업데이트의 새로운 기능", ar: "الجديد في هذا التحديث", es: "Novedades de esta versión", pt: "O que há de novo nesta versão", th: "สิ่งใหม่ในการอัปเดตนี้")

    static let whatsNewBeautyTitle = t(zh: "自拍默认开启美颜", zhHant: "自拍預設開啟美顏", en: "Selfie beauty is on by default", de: "Beauty ist standardmäßig aktiv", fr: "La beauté est activée par défaut", ja: "美肌はデフォルトでオン", ko: "뷰티는 기본으로 켜져 있어요", ar: "الجمال مفعّل افتراضيًا", es: "La belleza viene activada por defecto", pt: "A beleza vem ativada por padrão", th: "ความงามเปิดใช้งานเป็นค่าเริ่มต้น")

    static let whatsNewBeautyBody = t(zh: "基础人脸美颜只作用于前置镜头，可随时在「设置 → 美颜」中关闭或调节强度。", zhHant: "基礎人臉美顏僅適用於前置鏡頭，可隨時在「設定 → 美顏」中關閉或調整強度。", en: "Basic face beauty applies to the front camera only. Turn it off or change its strength any time in Settings > Beauty.", de: "Die Basis-Glättung wirkt nur auf die Frontkamera. In Einstellungen > Beauty kannst du sie jederzeit ausschalten oder anpassen.", fr: "Le lissage de base s'applique uniquement à la caméra avant. Désactivez-le ou réglez son intensité dans Réglages > Beauté.", ja: "基本的な顔の美肌はフロントカメラにのみ適用されます。「設定 → 美肌」でいつでもオフにしたり強度を調整できます。", ko: "기본 얼굴 뷰티는 전면 카메라에만 적용돼요. 설정 → 뷰티 에서 언제든지 끄거나 강도를 조절할 수 있습니다.", ar: "ينطبق تنعيم الوجه الأساسي على الكاميرا الأمامية فقط. يمكنك إيقافه أو ضبط قوته من قسم الجمال داخل الإعدادات.", es: "La belleza facial básica solo se aplica a la cámara frontal. Desactívala o ajusta su intensidad en Ajustes > Belleza.", pt: "A beleza facial básica se aplica só à câmera frontal. Desative ou ajuste a intensidade em Ajustes > Beleza.", th: "ความงามใบหน้าพื้นฐานใช้กับกล้องหน้าเท่านั้น ปิดหรือปรับระดับได้จาก การตั้งค่า > ความงาม")

    static let whatsNewLanguageTitle = t(zh: "新增泰语", zhHant: "新增泰語", en: "Thai language added", de: "Thai hinzugefügt", fr: "Le thaï est ajouté", ja: "タイ語に対応", ko: "태국어 추가", ar: "إضافة اللغة التايلاندية", es: "Se añadió el tailandés", pt: "Idioma tailandês adicionado", th: "เพิ่มภาษาไทย")

    static let whatsNewLanguageBody = t(zh: "界面语言现覆盖 11 种，含简体中文、繁体中文、泰语与阿拉伯语。", zhHant: "介面語言現涵蓋 11 種，包含簡體中文、繁體中文、泰語與阿拉伯語。", en: "The app now speaks 11 languages, including Simplified and Traditional Chinese, Thai and Arabic.", de: "Die App spricht jetzt 11 Sprachen, darunter Vereinfachtes und Traditionelles Chinesisch, Thai und Arabisch.", fr: "L'app parle désormais 11 langues, dont le chinois simplifié, le chinois traditionnel, le thaï et l'arabe.", ja: "界面は11言語に対応しました。簡体字・繁体字中国語、タイ語、アラビア語を含みます。", ko: "이제 11개 언어를 지원합니다. 간체·번체 중국어, 태국어, 아랍어가 포함됩니다.", ar: "يتحدث التطبيق الآن بـ11 لغة، منها الصينية المبسطة والتقليدية والتايلاندية والعربية.", es: "La app ya admite 11 idiomas, entre ellos chino simplificado, chino tradicional, tailandés y árabe.", pt: "O app agora tem 11 idiomas, incluindo chinês simplificado, chinês tradicional, tailandês e árabe.", th: "แอปรองรับ 11 ภาษาแล้ว รวมถึงจีนตัวเต็ม จีนตัวย่อ ไทย และอาหรับ")

    static let whatsNewPermissionTitle = t(zh: "权限按需申请", zhHant: "權限按需申請", en: "Permissions only when needed", de: "Berechtigungen nur bei Bedarf", fr: "Des autorisations seulement au besoin", ja: "権限は使うときだけ申請", ko: "권한은 필요할 때만 요청", ar: "الأذونات عند الحاجة فقط", es: "Permisos solo cuando hacen falta", pt: "Permissões só quando necessário", th: "ขอสิทธิ์เฉพาะเมื่อจำเป็น")

    static let whatsNewPermissionBody = t(zh: "相机、麦克风、相册与语音识别只在用到该功能时才弹窗，启动不再请求联网。", zhHant: "相機、麥克風、相簿與語音辨識僅在使用該功能時才會彈出，啟動時不再要求聯網。", en: "Camera, microphone, photo library and speech recognition are only requested when you use them, and launching the app no longer asks for network access.", de: "Kamera, Mikrofon, Fotos und Spracherkennung werden erst abgefragt, wenn du sie nutzt; beim Start wird kein Netzwerkzugriff mehr verlangt.", fr: "Appareil photo, micro, photos et reconnaissance vocale ne sont demandés qu'à l'usage, et le lancement de l'app ne réclame plus l'accès réseau.", ja: "カメラ、マイク、フォトライブラリ、音声認識は使うときにのみ尋ねます。起動時にネットワークを要求することもありません。", ko: "카메라, 마이크, 사진 라이브러리, 음성 인식은 사용할 때만 요청하며, 실행 시 네트워크 권한을 요구하지 않습니다.", ar: "نطلب الكاميرا والميكروفون والصور والتعرف على الصوت عند الاستخدام فقط، ولم يعد التشغيل يطلب إذن الشبكة.", es: "Cámara, micrófono, fotos y reconocimiento de voz solo se piden al usarlos, y abrir la app ya no solicita red.", pt: "Câmera, microfone, fotos e reconhecimento de fala só são pedidos quando usados, e abrir o app não solicita mais rede.", th: "กล้อง ไมโครโฟน คลังรูป และการรู้จำเสียงจะขอเฉพาะตอนใช้งาน และเปิดแอปแล้วไม่ขอเน็ตอีก")

    static let whatsNewAction = t(zh: "知道了", zhHant: "知道了", en: "Got it", de: "Verstanden", fr: "Compris", ja: "了解", ko: "확인", ar: "فهمت", es: "Entendido", pt: "Entendi", th: "เข้าใจแล้ว")
}
