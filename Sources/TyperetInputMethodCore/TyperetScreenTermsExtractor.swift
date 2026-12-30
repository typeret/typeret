import Foundation

public enum TyperetScreenTextConfidenceTier: String, Equatable, Hashable, Sendable {
    case high
    case med
}

/// Layer 1 -> Layer 2 boundary block.
/// Digital sources (AX active pane) always use `.high`;
/// future OCR/VLM providers can supply `.high` or `.med`.
public struct TyperetScreenTextBlock: Equatable, Hashable, Sendable {
    public var text: String
    public var confidenceTier: TyperetScreenTextConfidenceTier

    public init(
        text: String,
        confidenceTier: TyperetScreenTextConfidenceTier = .high
    ) {
        self.text = text
        self.confidenceTier = confidenceTier
    }
}

public struct TyperetScreenTermsLimits: Equatable, Sendable {
    /// Matches v12 (prompt v9) gateway contract (`V9_TERMS_MAX_COUNT = 12`, `V9_TERMS_TOKEN_CAP = 48`).
    public static let defaultMaxTerms = 12
    public static let defaultMaxTokens = 48
    public static let defaultMinScore = 4

    public var maxTerms: Int
    public var maxTokens: Int
    public var minScore: Int

    public init(
        maxTerms: Int = Self.defaultMaxTerms,
        maxTokens: Int = Self.defaultMaxTokens,
        minScore: Int = Self.defaultMinScore
    ) {
        self.maxTerms = max(1, maxTerms)
        self.maxTokens = max(1, maxTokens)
        self.minScore = minScore
    }
}

/// Shared corpus-derived Japanese frequency/proper-noun lexicon plus strictly
/// lowercase English dictionary (`/usr/share/dict/words`, preserving proper
/// nouns like `Tokyo` / `Python` by excluding capitalized entries).
public struct TyperetScreenTermsLexicon: Sendable {
    public static let resourceName = "typeret-terms-lexicon"
    public static let resourceExtension = "json"

    public let jaCommonC: Set<String>
    public let jaCommonA: Set<String>
    public let jaProper: Set<String>
    public let enLowerDict: Set<String>

    public init(
        jaCommonC: Set<String> = [],
        jaCommonA: Set<String> = [],
        jaProper: Set<String> = [],
        enLowerDict: Set<String> = []
    ) {
        self.jaCommonC = jaCommonC
        self.jaCommonA = jaCommonA
        self.jaProper = jaProper
        self.enLowerDict = enLowerDict
    }

    public static func defaultResourceURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) -> URL? {
        if let override = environment["TYPERET_TERMS_LEXICON_PATH"],
           !override.isEmpty,
           fileManager.fileExists(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        if let url = bundle.url(
            forResource: resourceName,
            withExtension: resourceExtension
        ), fileManager.fileExists(atPath: url.path) {
            return url
        }
        if let resourceURL = bundle.resourceURL {
            let candidate = resourceURL.appendingPathComponent(
                "\(resourceName).\(resourceExtension)"
            )
            if fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let workingDirectory = fileManager.currentDirectoryPath
        if !workingDirectory.isEmpty {
            let devCandidate = URL(fileURLWithPath: workingDirectory)
                .appendingPathComponent("Resources/\(resourceName).\(resourceExtension)")
            if fileManager.fileExists(atPath: devCandidate.path) {
                return devCandidate
            }
        }
        return nil
    }

    public static func load(
        lexiconURL: URL? = defaultResourceURL(),
        englishDictPath: String = "/usr/share/dict/words"
    ) -> TyperetScreenTermsLexicon {
        var jaCommonC = Set<String>()
        var jaCommonA = Set<String>()
        var jaProper = Set<String>()

        if let lexiconURL,
           let data = try? Data(contentsOf: lexiconURL),
           let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let arr = raw["ja_common_c"] as? [String] {
                jaCommonC = Set(arr)
            }
            if let arr = raw["ja_common_a"] as? [String] {
                jaCommonA = Set(arr)
            }
            if let arr = raw["ja_proper"] as? [String] {
                jaProper = Set(arr)
            }
        }

        var enWords = Set<String>()
        if let data = try? Data(contentsOf: URL(fileURLWithPath: englishDictPath), options: [.mappedIfSafe]) {
            enWords.reserveCapacity(215_000)
            data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                let count = raw.count
                var start = 0
                for idx in 0...count {
                    let isBreak = (idx == count) || base[idx] == 10 || base[idx] == 13
                    if !isBreak { continue }
                    let len = idx - start
                    if len >= 2 {
                        var allLowerASCII = true
                        for j in start..<idx {
                            let b = base[j]
                            if b < 97 || b > 122 {
                                allLowerASCII = false
                                break
                            }
                        }
                        if allLowerASCII {
                            let ptr = UnsafeBufferPointer(start: base.advanced(by: start), count: len)
                            enWords.insert(String(decoding: ptr, as: UTF8.self))
                        }
                    }
                    start = idx + 1
                }
            }
        }

        return TyperetScreenTermsLexicon(
            jaCommonC: jaCommonC,
            jaCommonA: jaCommonA,
            jaProper: jaProper,
            enLowerDict: enWords
        )
    }
}

/// Process-wide lazy cache for `TyperetScreenTermsLexicon`.
public final class TyperetScreenTermsLexiconStore: @unchecked Sendable {
    public static let shared = TyperetScreenTermsLexiconStore()

    private let lock = NSLock()
    private var cached: TyperetScreenTermsLexicon?

    public init() {}

    public func current() -> TyperetScreenTermsLexicon {
        lock.lock()
        defer { lock.unlock() }
        if let cached {
            return cached
        }
        let loaded = TyperetScreenTermsLexicon.load()
        cached = loaded
        return loaded
    }
}

private struct CompiledRegex: @unchecked Sendable {
    let regex: NSRegularExpression

    init(_ pattern: String, options: NSRegularExpression.Options = []) {
        do {
            self.regex = try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            fatalError("Invalid regex pattern: \(pattern) (\(error))")
        }
    }

    func firstMatch(in text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length))
    }

    func matches(in text: String) -> [NSTextCheckingResult] {
        let ns = text as NSString
        return regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
    }

    func hasMatch(in text: String) -> Bool {
        firstMatch(in: text) != nil
    }

    func replacingMatches(in text: String, with template: String) -> String {
        let ns = text as NSString
        return regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: ns.length),
            withTemplate: template
        )
    }
}

/// Deterministic, order-invariant, security-first core Terms extractor (v4).
///
/// Pipeline order (ALL paths, including windowTitle):
/// 1. Normalize fullwidth ASCII/punctuation & replace control/bidi/line-sep/combining chars with `\u{FFFC}`.
/// 2. Fail-closed secret block drop & interval-union masking with opaque sentinel `\u{FFFC}`.
/// 3. Multi-script candidate extraction (entities, code identifiers, phrases, JP compounds/katakana/kanji).
/// 4. Strict final character allowlist & corrupted-casing validator.
/// 5. Evidence-based integer scoring + quality floor (abstinence allowed).
/// 6. Late subsumption against actually selected terms within maxTerms / maxTokens budget.
public enum TyperetScreenTermsExtractor {
    public static let sentinel = "\u{FFFC}"
    private static let sentinelScalar = Unicode.Scalar(0xFFFC)!

    private static let kindPriority: [String: Int] = [
        "code_decl": 0,
        "cal_event": 1,
        "bracket_entity": 2,
        "corp_entity": 3,
        "ja_proper_dict": 4,
        "cmd_tool": 5,
        "jp_org_compound": 6,
        "jp_mixed_entity": 7,
        "proper_phrase": 8,
        "upper_snake": 9,
        "camel": 10,
        "code_or_brand": 11,
        "kebab_tool": 12,
        "acronym": 13,
        "proper_en": 14,
        "paren_alias": 15,
        "quoted_phrase": 16,
        "katakana": 17,
        "kanji": 18,
        "lower_tool": 19,
    ]

    private static let universalSyntaxEn: Set<String> = [
        "const", "let", "var", "typeof", "null", "true", "false", "async", "await",
        "def", "fn", "struct", "enum", "impl", "pub", "void", "int", "str", "bool",
        "inf", "wrn", "err", "dbg", "trc", "warn", "ctrl", "cmd", "alt", "esc", "tab",
        "ui", "ux", "url", "uri", "http", "https", "ip", "ips", "utf", "eof", "nan",
        "git", "sudo", "uv", "npm", "pnpm", "yarn", "brew", "zsh", "bash", "sh",
        "src", "lib", "bin", "pkg", "dist", "docs", "dev", "app", "apps", "api",
        "inc", "ltd", "llc", "corp", "com", "org", "net", "jp", "en", "ja", "us",
        "am", "pm", "ok", "id", "ids", "todo", "todos", "repo", "repos", "config",
        "traceback", "stdout", "stderr", "stdin", "localhost", "example",
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
        "mon", "tue", "wed", "thu", "fri", "sat", "sun",
        "inbox", "snoozed", "unread", "untracked", "unlabeled", "uninstalled",
        "uninstalling", "rebooting", "provisioning", "hostname", "timestamp",
        "changelog", "assignees", "workflows", "workspace", "workspaces", "dropdown",
        "sidebar", "toolbar", "menubar", "checkbox", "tooltip", "dropdowns",
        "customize", "customise", "copyright",
        "google", "chrome", "safari", "firefox", "macbook", "macos", "windows", "linux",
    ]

    private static let universalJaUI: Set<String> = [
        "受信トレイ", "スター付き", "スヌーズ中", "送信済み", "迷惑メール", "ゴミ箱",
        "下書き", "新規メッセージ", "すべてのメール", "マイカレンダー", "他のカレンダー",
        "予約ページ", "公開設定", "利用規約", "プライバシー", "日本の祝日",
        "月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日", "日曜日",
        "重要", "重要なお知らせ", "お知らせ", "更新", "ご案内", "お願い", "至急", "必読",
        "株式会社", "合同会社", "有限会社", "一般社団法人", "特定非営利活動法人",
        "飲み会", "ゴルフ", "予定", "誕生日", "祝日", "件名", "宛先", "送信", "返信",
        "転送", "保存", "削除", "編集", "検索", "設定", "追加", "作成", "閉じる", "戻る",
    ]

    private static let corpPrefixes: [String] = [
        "株式会社", "合同会社", "有限会社", "一般社団法人", "公益社団法人",
        "一般財団法人", "国立大学法人", "学校法人", "医療法人", "NPO法人",
    ]

    private static let orgSuffixes: [String] = [
        "銀行", "カード", "証券", "保険", "大学", "大学院", "病院", "クリニック",
        "協会", "株式会社", "合同会社", "有限会社", "市役所", "区役所",
        "経済産業省", "厚生労働省", "国土交通省", "総務省", "財務省", "文部科学省",
    ]
    private static let orgSuffixSet: Set<String> = Set(orgSuffixes)

    private static let domainSuffixes: [String] = [
        "エンジン", "辞書", "変換", "試験", "詐欺", "手数料",
    ]

    private static let validCodeExts: Set<String> = [
        "py", "js", "ts", "tsx", "jsx", "rs", "swift", "go", "c", "cc", "cpp", "h",
        "hpp", "java", "kt", "rb", "php", "sh", "zsh", "bash", "sql", "json", "yml",
        "yaml", "toml", "md", "lock", "html", "css", "scss", "vue", "svelte", "proto",
        "graphql",
    ]

    private static let brandTLDs: Set<String> = ["ai", "io", "dev", "app", "rs", "gg"]

    private static let navSuffixWords: Set<String> = [
        "docs", "dev", "developer", "developers", "overview", "guide", "support",
        "pricing", "blog", "news", "search", "mode", "app", "apps", "inc", "corp",
        "ltd", "llc", "cron", "meet", "drive", "calendar", "maps", "mail", "play",
        "your", "my", "our", "their", "the", "a", "an", "is", "are", "was",
    ]

    private static let navPrefixWords: Set<String> = [
        "your", "my", "our", "install", "open", "add", "run", "running", "use",
        "no", "new", "local", "ask", "click", "learn", "press", "inf", "failed",
        "google", "sign", "log", "get", "set", "view", "show", "hide",
    ]

    // MARK: - Security & Hazard Regexes

    private static let reSecretBlockCues = CompiledRegex(
        #"(?:api[_ -]?key|access[_ -]?token|refresh[_ -]?token|secret[_ -]?access[_ -]?key|secret[_ -]?key|client[_ -]?secret|auth[_ -]?token|private[_ -]?key|passphrase|password|passwd|pwd|secret|token)\s*["']?\s*[:=]|\bbearer\s+[A-Za-z0-9._~+/-]{4,}|(?:^|\s)(?:-u|--user)\s+\S+:\S+|--(?:password|passwd|secret|token|api[-_]?key)(?:\s+|=)\S+|^(?:from|to|cc|bcc|reply-to|return-path|sender|authorization|cookie|set-cookie)\s*:|(?:APIキー|パスワード|認証コード|確認コード|セキュリティコード|ワンタイム|暗証番号|秘密鍵|シークレット|アクセストークン|トークン)(?:\s*[:：=＝]|\s*[はが])|(?:氏名|本名|住所|生年月日|口座番号|クレジットカード番号|マイナンバー)\s*[:：=＝]|^\s*[^<\n]{1,40}<\s*[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\s*>"#,
        options: [.caseInsensitive]
    )
    private static let reSpecialToken = CompiledRegex(
        #"<\|[^|>\s]{1,32}\|>|<\|[^>\s]{1,32}>|<[^|>\s]{1,32}\|>|</?(?:eos|bos|pad|unk|think|s|mask|cls|sep)>"#,
        options: [.caseInsensitive]
    )
    private static let reAngleTag = CompiledRegex(#"<[^<>\n]{1,40}>"#)
    private static let reCredentialPrefix = CompiledRegex(
        #"(?<![A-Za-z0-9_-])(?:sk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{6,}|xox[baprs]-[A-Za-z0-9-]{6,}|gh[pousr]_[A-Za-z0-9]{10,}|AKIA[0-9A-Z]{10,}|AIza[0-9A-Za-z_-]{16,}|evt_[A-Za-z0-9]{12,}|eyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}(?:\.[A-Za-z0-9_-]{2,})?)"#
    )
    private static let reURL = CompiledRegex(#"[a-z][a-z0-9+.-]{1,15}://\S+|www\.\S+"#, options: [.caseInsensitive])
    private static let rePhoneOrCard = CompiledRegex(#"(?<!\d)(?:\+?\d{1,4}[\s-]?)?(?:\d{2,4}[\s-]){2,4}\d{2,4}(?!\d)"#)
    private static let reEmail = CompiledRegex(#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: [.caseInsensitive])
    private static let reBrokenEmail = CompiledRegex(
        #"\b[A-Za-z0-9._%+-]{5,}(?:gmail|yahoo|outlook|hotmail|icloud|proton)\.(?:com|co\.jp|jp|net)\b"#,
        options: [.caseInsensitive]
    )
    private static let reHomeUser = CompiledRegex(#"/(?:Users|home)/[A-Za-z0-9._-]+/"#)
    private static let reGitBlame = CompiledRegex(
        #"^['•*]?\s*[A-Z][A-Za-z]+(?:\s+[A-Z][A-Za-z]+)?,\s+\d+\s+(?:second|minute|hour|day|week|month|year)s?\s+ago\b"#
    )
    private static let reEllipsisTok = CompiledRegex(#"[^\s/「」【】『』()（）\[\]]+(?:\.{3}|…)"#)
    private static let reAuthorHandle = CompiledRegex(
        #"(?:(?:edited|commented|authored|opened|closed|created)\s+by\s+[A-Za-z0-9_-]{3,28})|(?:^[•●・]?\s*[A-Za-z0-9_-]{3,28}\s+(?:\d+[smhdwy]\s+ago|(?:今日|昨日|today|yesterday)\s+\d{1,2}:\d{2}))"#,
        options: [.caseInsensitive]
    )
    private static let reISOTS = CompiledRegex(
        #"\b\d{4}[-/]\d{2}[-/]\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2})?(?:Z|[+-]\d{2}:?\d{2})?)?\b"#
    )
    private static let reHexOrUUID = CompiledRegex(
        #"\b[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\b|\b[0-9a-fA-F]{10,}\b"#
    )
    private static let reAutoAttachment = CompiledRegex(
        #"\b[A-Z]{2,4}[_-]?\d{4,}\.[A-Za-z0-9]{2,4}\b|\b\d{6,8}_[A-Za-z0-9_-]+\.[A-Za-z0-9]{2,4}\b"#,
        options: [.caseInsensitive]
    )
    private static let reIPPort = CompiledRegex(#"\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b"#)
    private static let reDiffStat = CompiledRegex(#"[+-]\d[\d,]*\s*[-+]\s*\d[\d,]*"#)
    private static let reReceiptNum = CompiledRegex(#"#\d{3,}(?:-\d+)?"#)
    private static let reDuration = CompiledRegex(#"\b(?:\d+h)?(?:\d+m)?\d+s\b|\b\d+[smhdwy]\b"#, options: [.caseInsensitive])
    private static let reVersionOnly = CompiledRegex(#"\bv\d+\.\d+(?:\.\d+)*\b"#, options: [.caseInsensitive])
    private static let reNonASCIILatinMix = CompiledRegex(#"[A-Za-z0-9_-]*[øØесрхаоукЕАОВСРКХ][A-Za-z0-9_-]*"#)
    private static let reBatchExpID = CompiledRegex(#"\b[A-Za-z0-9]+(?:-[A-Za-z0-9_]+){3,}\b"#)
    private static let reBatchExpCue = CompiledRegex(#"(?:^|-)v\d+|-\d+[km]\b|--"#, options: [.caseInsensitive])
    private static let rePromptHazard = CompiledRegex(
        #"(?:<|>|@|=|:|\uFFFC|\n|\r|\t|,|\{|\}|\[|\]|;|\\|\||\^|\$|`|^(?:R|K|D|H|O|Terms|App|Window|Before|After):)"#
    )
    private static let reTitleSiteSuffix = CompiledRegex(
        #"\s+[-–—|·]\s*(?:Google\s+(?:Search|Chrome|カレンダー|ドライブ|ドキュメント)|Gmail|GitHub)\b.*$"#,
        options: [.caseInsensitive]
    )
    private static let reSpaces = CompiledRegex(#"[ \t]+"#)

    private static let baseMaskRegexes: [CompiledRegex] = [
        reSpecialToken, reCredentialPrefix, reAuthorHandle, reURL,
        rePhoneOrCard, reEmail, reBrokenEmail, reHomeUser,
        reAngleTag, reISOTS, reHexOrUUID, reAutoAttachment,
        reIPPort, reDiffStat, reReceiptNum, reEllipsisTok,
        reNonASCIILatinMix, reVersionOnly,
    ]

    // MARK: - Extraction Regexes

    private static let reCalEvent = CompiledRegex(#"^[•●・▪▫\*]\s*\d{1,2}:\d{2}\s*([^\uFFFC]+)$"#)
    private static let reOnlyTimeNums = CompiledRegex(#"^\d+(?:[/:-]\d+)*$"#)
    private static let reBracketEntity = CompiledRegex(#"【([^】\uFFFC]{2,16})】"#)
    private static let reBracketClause = CompiledRegex(#"[をにがでもはへ]|ない|する|した|ます|です|まで|から|について"#)
    private static let reCorpPrefix = CompiledRegex(
        "(?:" + corpPrefixes.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            + ")[一-龥々ァ-ヴーA-Za-z0-9]{2,10}"
    )
    private static let reOrgSuffix = CompiledRegex(
        "(?<![一-龥々ァ-ヴーA-Za-z0-9])[一-龥々ァ-ヴーA-Za-z0-9]{1,8}(?:"
            + orgSuffixes.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            + ")(?![一-龥々ァ-ヴーA-Za-z0-9])"
    )
    private static let reDomainSuffix = CompiledRegex(
        "(?<![一-龥々ァ-ヴーA-Za-z0-9])[一-龥々ァ-ヴー]{2,6}(?:"
            + domainSuffixes.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            + ")(?![一-龥々A-Za-z0-9])"
    )
    private static let reDomainCompoundHead = CompiledRegex(#"(?<![一-龥々ァ-ヴー])[一-龥々]{2,5}(?:試験|詐欺|手数料)"#)
    private static let reJPMixed = CompiledRegex(
        #"(?<![一-龥々ァ-ヴーA-Za-z0-9])(?:[一-龥々]{2,4}[ァ-ヴー]{4,10}|[ァ-ヴー]{3,8}[A-Za-z][A-Za-z0-9]{2,10}|[ァ-ヴー]{3,8}[一-龥々]{2,4}[A-Za-z][A-Za-z0-9]{2,10}|[一-龥々]{1,4}[A-Z]{2,5}[一-龥々]{1,4}|[A-Z]{2,6}[ァ-ヴー]{3,8})(?![一-龥々ァ-ヴーA-Za-z0-9])"#
    )
    private static let reHiraKataBrand = CompiledRegex(
        #"(?<![ぁ-んァ-ヴー一-龥々\uFFFC])[ぁ-ん]{3,6}[ァ-ヴー]{4,8}(?![ぁ-んァ-ヴー一-龥々])"#
    )
    private static let reHiraKataSplit = CompiledRegex(#"^([ぁ-ん]{3,6})([ァ-ヴー]{4,8})$"#)
    private static let reHiraGrammarPrefix = CompiledRegex(
        #"^(?:また|ただ|まだ|すぐ|ほぼ|よく|ため|など|まで|から|より|ので|のに|には|では|とは|への|での|との|かも|でも|なら|つつ|ながら|および|または|という|による|として|について)"#
    )
    private static let reKataRun = CompiledRegex(#"(?<![ァ-ヴー\uFFFC])[ァ-ヴー]{3,14}(?![ァ-ヴー])"#)
    private static let reKataPiece = CompiledRegex(#"[ァ-ヴー]{2,}"#)
    private static let reKanjiPiece = CompiledRegex(#"[一-龥々]{2,}"#)
    private static let reKanjiRun = CompiledRegex(#"(?<![一-龥々\uFFFC])[一-龥々]{2,12}(?![一-龥々])"#)
    private static let reParenAlias = CompiledRegex(#"([一-龥々ァ-ヴー]{3,12})\s*\(\s*([A-Za-z][A-Za-z0-9_-]{2,20})\s*\)"#)
    private static let reParenTool = CompiledRegex(#"\(\s*([a-z][a-z0-9_-]{4,24})\s*\)"#)
    private static let reQuotedPhrase = CompiledRegex(#""([a-zA-Z][a-zA-Z0-9_-]{2,20}(?:\s+[a-zA-Z][a-zA-Z0-9_-]{2,20}){1,2})""#)
    private static let reJPQuotedBrand = CompiledRegex(#"「([^」/\uFFFC]{3,18})」"#)
    private static let reHasHiragana = CompiledRegex(#"[ぁ-ん]"#)
    private static let reLeadingHiragana = CompiledRegex(#"^[ぁ-ん]"#)
    private static let reLeadingOrgNoise = CompiledRegex(#"^[0-9・•●\s]+"#)
    private static let reHasASCIILetter = CompiledRegex(#"[A-Za-z]"#)
    private static let reTitlePhrase = CompiledRegex(#"\b([A-Z][A-Za-z0-9]+(?:\s+[A-Z][A-Za-z0-9]+){1,2})\b"#)
    private static let reFullASCIITok = CompiledRegex(
        #"(?<![A-Za-z0-9_.'’\-\uFFFC])[A-Za-z0-9][A-Za-z0-9_./'-]{1,48}(?![A-Za-z0-9_.-])"#
    )
    private static let reCodeDecl = CompiledRegex(
        #"\b(?:export\s+)?(?:async\s+)?(?:function|const|let|var|class|struct|enum|def|fn|type|interface)\s+([A-Za-z_][A-Za-z0-9_]{2,32})\b"#
    )
    private static let reShellCmd = CompiledRegex(#"^[›>$]\s+(.+)$"#)
    private static let reShellTok = CompiledRegex(
        #"(?<![A-Za-z0-9_.\-\uFFFC])[A-Za-z][A-Za-z0-9_./-]{3,40}(?![A-Za-z0-9_.-])"#
    )
    private static let reBulletStart = CompiledRegex(#"^[•●・\-*]\s+([A-Za-z][A-Za-z0-9_.-]{2,24})(?:\s|\(|$)"#)

    private static let reBadKataEdge = CompiledRegex(#"^[ッァィゥェォャュョー]|ッ$"#)
    private static let reTrailSingleCap = CompiledRegex(#"^[A-Z][a-z]{2,}[A-Z]$"#)
    private static let reCursorPrefix = CompiledRegex(#"^l[A-Z][a-z]{2,}$"#)
    private static let reDoubleCapOCR = CompiledRegex(#"^[A-Z]{2}[a-z]+[A-Z][a-z]+$"#)
    private static let reTwoLeadingCaps = CompiledRegex(#"^[A-Z]{2}[a-z]{3,}$"#)
    private static let reInternalLIFlip = CompiledRegex(#"^([a-z]{2,})([LI])([a-z]{2,})$"#)
    private static let reRandomBase64 = CompiledRegex(#"^[A-Za-z0-9_-]{18,}$"#)
    private static let reHasJapanese = CompiledRegex(#"[ぁ-んァ-ヴー一-龥々]"#)
    private static let reCamelShape = CompiledRegex(#"^[A-Za-z][A-Za-z0-9]{2,34}$"#)
    private static let reCamelEndDigit = CompiledRegex(#"[a-z]\d+$"#)
    private static let reCamelHump = CompiledRegex(#"[A-Z][a-z0-9]+"#)
    private static let reUpperSnake = CompiledRegex(#"^[A-Z][A-Z0-9]{1,}(?:_[A-Z0-9]{2,})+$"#)
    private static let reCodeStem = CompiledRegex(#"^[A-Za-z][A-Za-z0-9_-]{1,28}$"#)
    private static let reBrandStem = CompiledRegex(#"^[A-Za-z][A-Za-z0-9-]{2,18}$"#)
    private static let reVersionOrShardSeg = CompiledRegex(#"^(?:v\d+|\d+[km])$"#, options: [.caseInsensitive])
    private static let reAcronymShape = CompiledRegex(#"^[A-Z][A-Z0-9]{2,5}$"#)
    private static let reDenseKebab = CompiledRegex(#"[a-z0-9]+-[a-z0-9]+-[a-z0-9]+"#, options: [.caseInsensitive])
    private static let reDenseVersionShard = CompiledRegex(#"-[vV]\d+|-\d+[km]\b"#)

    private static let jpCleanTrimSet = CharacterSet(charactersIn: " ・•●▪▫-:：()（）【】「」『』[]\"'.,、。!?！？")
    private static let okuriganaStems: Set<Character> = ["済", "向", "落", "付", "込", "抜", "切", "出", "入", "立"]
    private static let hiraPrefixKanji: Set<Character> = ["地", "的", "性", "化", "者"]

    // MARK: - Normalization & Security Masking

    /// Detects a standalone label line whose value appears on the following line
    /// (e.g. `パスワード：\nBlueRiverMoon!`, `氏名：\n田中太郎`, `API Key:\n...`).
    public static func isStandaloneSecretLabelLine(_ text: String) -> Bool {
        let norm = normalizeAndClean(text)
        guard !norm.isEmpty, norm.count <= 40,
              let last = norm.last,
              last == ":" || last == "=" || last == "は" || last == "が"
        else {
            return false
        }
        return reSecretBlockCues.hasMatch(in: norm)
    }

    public static func normalizeAndClean(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            // Normalize horizontal tab to space before sentinel replacement so
            // `password\t= secret` is caught by `reSecretBlockCues`.
            if scalar.value == 0x09 {
                scalars.append(Unicode.Scalar(0x20)!)
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .lineSeparator, .paragraphSeparator, .nonspacingMark:
                scalars.append(sentinelScalar)
            default:
                let v = scalar.value
                if v >= 0xFF01 && v <= 0xFF5E {
                    scalars.append(Unicode.Scalar(v - 0xFEE0)!)
                } else if v == 0x3000 {
                    scalars.append(Unicode.Scalar(0x20)!)
                } else {
                    scalars.append(scalar)
                }
            }
        }
        let collapsed = reSpaces.replacingMatches(in: String(scalars), with: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func maskIntervals(_ text: String, _ intervals: [(Int, Int)]) -> String {
        guard !intervals.isEmpty else { return text }
        let sorted = intervals.sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.1 < rhs.1
        }
        var merged: [(Int, Int)] = [sorted[0]]
        for (st, ed) in sorted.dropFirst() {
            let lastIdx = merged.count - 1
            if st <= merged[lastIdx].1 {
                merged[lastIdx].1 = max(merged[lastIdx].1, ed)
            } else {
                merged.append((st, ed))
            }
        }
        let ns = text as NSString
        var out = ""
        out.reserveCapacity(text.count)
        var cur = 0
        for (st, ed) in merged {
            if st > cur {
                out += ns.substring(with: NSRange(location: cur, length: st - cur))
            }
            out += sentinel
            cur = ed
        }
        if cur < ns.length {
            out += ns.substring(with: NSRange(location: cur, length: ns.length - cur))
        }
        return out
    }

    public static func maskSecurityAndHazards(
        _ text: String,
        ownerTokens: Set<String> = [],
        maskTimes: Bool = false
    ) -> String {
        guard !text.isEmpty else { return "" }
        if reSecretBlockCues.hasMatch(in: text) || reGitBlame.hasMatch(in: text) {
            return sentinel
        }

        let ns = text as NSString
        var intervals: [(Int, Int)] = []
        for rx in baseMaskRegexes {
            for m in rx.matches(in: text) {
                intervals.append((m.range.location, m.range.location + m.range.length))
            }
        }
        if maskTimes {
            for m in reDuration.matches(in: text) {
                intervals.append((m.range.location, m.range.location + m.range.length))
            }
        }
        for m in reBatchExpID.matches(in: text) {
            let tok = ns.substring(with: m.range)
            if reBatchExpCue.hasMatch(in: tok) {
                intervals.append((m.range.location, m.range.location + m.range.length))
            }
        }
        if !ownerTokens.isEmpty {
            for ot in ownerTokens.sorted() where ot.count >= 3 {
                let escaped = NSRegularExpression.escapedPattern(for: ot)
                if let rx = try? NSRegularExpression(pattern: escaped, options: [.caseInsensitive]) {
                    for m in rx.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
                        intervals.append((m.range.location, m.range.location + m.range.length))
                    }
                }
            }
        }
        return maskIntervals(text, intervals)
    }

    // MARK: - Lexicon & Validators

    public static func isCommonEnglish(_ word: String, lexicon: TyperetScreenTermsLexicon) -> Bool {
        let low = word.lowercased()
        if universalSyntaxEn.contains(low) || lexicon.enLowerDict.contains(low) {
            return true
        }
        if low.count >= 6 {
            for pfx in ["un", "re", "pre", "non"] {
                if low.hasPrefix(pfx) && (low.count - pfx.count) >= 4 {
                    if lexicon.enLowerDict.contains(String(low.dropFirst(pfx.count))) {
                        return true
                    }
                }
            }
        }
        if low.count >= 4 {
            if low.hasSuffix("ies"), lexicon.enLowerDict.contains(String(low.dropLast(3)) + "y") {
                return true
            }
            if low.hasSuffix("es"),
               lexicon.enLowerDict.contains(String(low.dropLast(2)))
                || lexicon.enLowerDict.contains(String(low.dropLast(1))) {
                return true
            }
            if low.hasSuffix("s"), !low.hasSuffix("ss"),
               lexicon.enLowerDict.contains(String(low.dropLast(1))) {
                return true
            }
            if low.hasSuffix("ed") {
                let stem2 = String(low.dropLast(2))
                let stem1 = String(low.dropLast(1))
                if lexicon.enLowerDict.contains(stem2) || lexicon.enLowerDict.contains(stem1) {
                    return true
                }
                if low.count >= 5, stem2.count >= 2,
                   stem2.last == stem2.dropLast().last,
                   lexicon.enLowerDict.contains(String(stem2.dropLast())) {
                    return true
                }
            }
            if low.hasSuffix("ing") {
                let stem3 = String(low.dropLast(3))
                if lexicon.enLowerDict.contains(stem3) || lexicon.enLowerDict.contains(stem3 + "e") {
                    return true
                }
                if low.count >= 6, stem3.count >= 2,
                   stem3.last == stem3.dropLast().last,
                   lexicon.enLowerDict.contains(String(stem3.dropLast())) {
                    return true
                }
            }
            if low.hasSuffix("er"),
               lexicon.enLowerDict.contains(String(low.dropLast(2)))
                || lexicon.enLowerDict.contains(String(low.dropLast(1))) {
                return true
            }
            if low.hasSuffix("ly"), lexicon.enLowerDict.contains(String(low.dropLast(2))) {
                return true
            }
        }
        return false
    }

    public static func isOCRCorruptedWord(_ word: String, lexicon: TyperetScreenTermsLexicon) -> Bool {
        if reTrailSingleCap.hasMatch(in: word) { return true }
        if reCursorPrefix.hasMatch(in: word) { return true }
        if reDoubleCapOCR.hasMatch(in: word) { return true }
        if reTwoLeadingCaps.hasMatch(in: word) { return true }
        if let m = reInternalLIFlip.firstMatch(in: word) {
            let ns = word as NSString
            let right = (ns.substring(with: m.range(at: 2)) + ns.substring(with: m.range(at: 3))).lowercased()
            if isCommonEnglish(word, lexicon: lexicon) && !isCommonEnglish(right, lexicon: lexicon) {
                return true
            }
        }
        return false
    }

    private static func looksLikeHighEntropyBlob(_ tok: String) -> Bool {
        guard tok.count >= 16 else { return false }
        if reRandomBase64.hasMatch(in: tok) && !tok.contains("-") && !tok.contains(".") {
            var hasDigit = false
            var uppers = 0
            var lowers = 0
            for ch in tok {
                if ch.isNumber { hasDigit = true }
                if ch.isUppercase { uppers += 1 }
                if ch.isLowercase { lowers += 1 }
            }
            if hasDigit && uppers >= 3 && lowers >= 3 {
                return true
            }
            if uppers >= 6 && lowers >= 4 && !tok.contains("_") {
                let chars = Array(tok)
                var transitions = 0
                for i in 0..<(chars.count - 1) {
                    if chars[i].isUppercase != chars[i + 1].isUppercase {
                        transitions += 1
                    }
                }
                if transitions >= 6 {
                    return true
                }
            }
        }
        return false
    }

    private static func isValidCamel(_ tok: String, lexicon: TyperetScreenTermsLexicon) -> Bool {
        guard reCamelShape.hasMatch(in: tok) else { return false }
        guard !universalSyntaxEn.contains(tok.lowercased()) else { return false }
        guard !isOCRCorruptedWord(tok, lexicon: lexicon), !looksLikeHighEntropyBlob(tok) else { return false }
        let hasLower = tok.contains { $0.isLowercase }
        let hasInternalUpper = tok.dropFirst().contains { $0.isUppercase }
        guard hasLower && hasInternalUpper else { return false }
        if reCamelEndDigit.hasMatch(in: tok) { return false }
        return true
    }

    private static func isValidUpperSnake(_ tok: String) -> Bool {
        tok.count >= 5 && tok.count <= 32 && reUpperSnake.hasMatch(in: tok)
    }

    private static func isValidCodeFileOrBrandDomain(_ tok: String, lexicon: TyperetScreenTermsLexicon) -> Bool {
        guard tok.contains("."), !tok.hasPrefix("."), !tok.hasSuffix("."), !tok.contains(".."), !tok.contains("/") else {
            return false
        }
        let parts = tok.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return false }
        let ext = parts.last!.lowercased()
        let stem = parts[0]
        guard stem.count >= 2, stem.lowercased() != "example", stem.lowercased() != "localhost" else {
            return false
        }
        guard !isOCRCorruptedWord(stem, lexicon: lexicon) else { return false }
        if validCodeExts.contains(ext) {
            guard reCodeStem.hasMatch(in: stem) else { return false }
            let lowStem = stem.lowercased()
            if lowStem == "index" || lowStem == "main" || lowStem == "tmp" || lowStem == "temp" {
                return false
            }
            return true
        }
        if parts.count == 2, brandTLDs.contains(ext), reBrandStem.hasMatch(in: stem) {
            if stem.first?.isUppercase == true || !isCommonEnglish(stem, lexicon: lexicon) {
                return true
            }
        }
        return false
    }

    private static func isValidKebabOrSnakeTool(_ tok: String, lexicon: TyperetScreenTermsLexicon, inPath: Bool) -> Bool {
        guard tok.contains("-") || tok.contains("_") else { return false }
        guard !tok.contains("/"), !tok.contains("."),
              !tok.hasPrefix("-"), !tok.hasPrefix("_"),
              !tok.hasSuffix("-"), !tok.hasSuffix("_"),
              !tok.contains("--"), !tok.contains("__"),
              tok.count >= 5 && tok.count <= 28
        else { return false }
        guard !looksLikeHighEntropyBlob(tok) else { return false }
        let segs = tok.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard segs.count >= 2 && segs.count <= 4 else { return false }
        for seg in segs {
            if seg.isEmpty || isOCRCorruptedWord(seg, lexicon: lexicon) {
                return false
            }
            if reVersionOrShardSeg.hasMatch(in: seg) {
                return false
            }
        }
        if !inPath && segs.count == 2 && segs.allSatisfy({ isCommonEnglish($0, lexicon: lexicon) }) {
            return false
        }
        return true
    }

    private static func isValidAcronym(_ tok: String, lexicon: TyperetScreenTermsLexicon) -> Bool {
        guard reAcronymShape.hasMatch(in: tok) else { return false }
        guard !universalSyntaxEn.contains(tok.lowercased()) else { return false }
        let isAllAlpha = tok.utf8.allSatisfy { ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }
        if isAllAlpha && tok.count >= 4 && isCommonEnglish(tok, lexicon: lexicon) {
            return false
        }
        return true
    }

    private static func cleanJPEntity(_ raw: String) -> String {
        // Never strip U+30FC prolonged sound mark (`ー`).
        raw.trimmingCharacters(in: jpCleanTrimSet)
    }

    private static func isDecomposableCommonJa(_ surf: String, lexicon: TyperetScreenTermsLexicon) -> Bool {
        if lexicon.jaCommonC.contains(surf) || universalJaUI.contains(surf) {
            return true
        }
        let chars = Array(surf)
        let n = chars.count
        guard n >= 4 else { return false }
        var dp = Array(repeating: false, count: n + 1)
        dp[0] = true
        for i in 0..<n {
            guard dp[i] else { continue }
            let upper = min(n, i + 6)
            if i + 2 <= upper {
                for j in (i + 2)...upper {
                    let piece = String(chars[i..<j])
                    if lexicon.jaCommonA.contains(piece) || lexicon.jaCommonC.contains(piece) {
                        dp[j] = true
                    }
                }
            }
        }
        return dp[n]
    }

    private static func isAllowedScalar(_ scalar: Unicode.Scalar) -> Bool {
        let cp = scalar.value
        if cp == 0x20 { return true }
        switch cp {
        case 0x2E, 0x5F, 0x2D, 0x2F, 0x2B, 0x26, 0x30FB: // . _ - / + & ・
            return true
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: // ASCII alnum
            return true
        case 0x3041...0x3096, // Hiragana
             0x30A1...0x30FA, // Katakana
             0x30FC,          // Prolonged sound mark
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0x3400...0x4DBF, // CJK Ext A
             0x3005:          // 々
            return true
        default:
            return false
        }
    }

    public static func isValidFinalTerm(_ surface: String, lexicon: TyperetScreenTermsLexicon) -> Bool {
        guard surface.count >= 2 && surface.count <= 32 else { return false }
        guard !rePromptHazard.hasMatch(in: surface) else { return false }
        for scalar in surface.unicodeScalars {
            if !isAllowedScalar(scalar) {
                return false
            }
        }
        var nonSpace = 0
        var digits = 0
        for ch in surface where ch != " " {
            nonSpace += 1
            if ch.isASCII && ch.isNumber {
                digits += 1
            }
        }
        guard nonSpace > 0 else { return false }
        if digits > 0 && Double(digits) / Double(nonSpace) >= 0.5 {
            return false
        }
        if universalJaUI.contains(surface) { return false }
        if surface.hasSuffix("様") || surface.hasSuffix("殿") { return false }
        if reBadKataEdge.hasMatch(in: surface) { return false }
        for w in surface.split(separator: " ") {
            let ws = String(w)
            if ws.utf8.allSatisfy({ $0 < 128 }) && isOCRCorruptedWord(ws, lexicon: lexicon) {
                return false
            }
        }
        return true
    }

    private static func isDenseListingLine(_ text: String) -> Bool {
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.count >= 2 else { return false }
        let kebabCount = parts.filter { reDenseKebab.hasMatch(in: $0) }.count
        if kebabCount >= 2 { return true }
        if parts.contains(where: { reDenseVersionShard.hasMatch(in: $0) }) { return true }
        return false
    }

    private static func isPureLowerASCIIAlpha(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { $0 >= 97 && $0 <= 122 }
    }

    private static func isPureASCII(_ s: String) -> Bool {
        s.utf8.allSatisfy { $0 < 128 }
    }

    private static func isTitleCaseASCIIWord(_ s: String) -> Bool {
        guard s.count >= 3, isPureASCII(s) else { return false }
        let bytes = Array(s.utf8)
        guard bytes[0] >= 65 && bytes[0] <= 90 else { return false }
        return bytes.dropFirst().allSatisfy { $0 >= 97 && $0 <= 122 }
    }

    /// Calibrated Gemma 4 SentencePiece token estimator for `Terms: ...` lines.
    /// Exact tokenization and the `<= 48` token cap are also enforced authoritatively
    /// on the Rust gateway (`normalize_v9_screen_terms`).
    public static func defaultTokenCount(_ line: String) -> Int {
        guard !line.isEmpty else { return 0 }
        var total = 0
        var asciiRun = 0
        var nonASCIIRun = 0

        func flushASCII() {
            if asciiRun > 0 {
                total += max(1, (asciiRun + 3) / 4)
                asciiRun = 0
            }
        }
        func flushNonASCII() {
            if nonASCIIRun > 0 {
                // Gemma 4 averages ~0.85 tokens per CJK/Kana char
                total += max(1, Int((Double(nonASCIIRun) * 0.85).rounded(.up)))
                nonASCIIRun = 0
            }
        }

        for scalar in line.unicodeScalars {
            let v = scalar.value
            if v < 128 {
                flushNonASCII()
                let isAlnum = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                if isAlnum {
                    asciiRun += 1
                } else if v == 0x20 {
                    flushASCII()
                } else {
                    flushASCII()
                    total += 1
                }
            } else {
                flushASCII()
                nonASCIIRun += 1
            }
        }
        flushASCII()
        flushNonASCII()
        return max(1, total)
    }

    // MARK: - Main Extraction Entry Point

    private struct CandidateEntry {
        var variantBlocks: [String: Set<String>] = [:]
        var kinds: Set<String> = []
        var baseScore: Int = 0
        var bodyBlocks: Set<String> = []
        var highConfBlocks: Set<String> = []
        var declared: Bool = false
        var boundaryClear: Bool = false
        var fromTitle: Bool = false
    }

    private struct ScoredCandidate {
        let score: Int
        let nBody: Int
        let surface: String
        let kind: String
    }

    public static func extract(
        blocks: [TyperetScreenTextBlock],
        windowTitle: String? = nil,
        limits: TyperetScreenTermsLimits = TyperetScreenTermsLimits(),
        ownerTokens: [String] = [],
        lexicon: TyperetScreenTermsLexicon? = nil,
        tokenCounter: ((String) -> Int)? = nil
    ) -> [String] {
        let lex = lexicon ?? TyperetScreenTermsLexiconStore.shared.current()
        let countTokens = tokenCounter ?? Self.defaultTokenCount
        let ownerSet = Set(
            ownerTokens
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )

        var cands: [String: CandidateEntry] = [:]

        func record(
            _ rawSurface: String,
            kind: String,
            baseScore: Int,
            blockKey: String,
            confTier: TyperetScreenTextConfidenceTier,
            isDeclared: Bool = false,
            isBoundaryClear: Bool = false,
            fromTitle: Bool = false
        ) {
            let surface = rawSurface.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidFinalTerm(surface, lexicon: lex) else { return }
            let key = surface.lowercased()
            guard !ownerSet.contains(key) else { return }

            var entry = cands[key] ?? CandidateEntry(baseScore: baseScore)
            entry.variantBlocks[surface, default: []].insert(blockKey)
            entry.kinds.insert(kind)
            entry.baseScore = max(entry.baseScore, baseScore)
            if !fromTitle {
                entry.bodyBlocks.insert(blockKey)
                if confTier == .high {
                    entry.highConfBlocks.insert(blockKey)
                }
            }
            if isDeclared { entry.declared = true }
            if isBoundaryClear { entry.boundaryClear = true }
            if fromTitle { entry.fromTitle = true }
            cands[key] = entry
        }

        // Normalize & deduplicate body blocks by normalized text
        var dedupBlocks: [String: TyperetScreenTextConfidenceTier] = [:]
        for blk in blocks {
            let norm = normalizeAndClean(blk.text)
            guard !norm.isEmpty else { continue }
            if let prev = dedupBlocks[norm] {
                if prev != .high && blk.confidenceTier == .high {
                    dedupBlocks[norm] = .high
                }
            } else {
                dedupBlocks[norm] = blk.confidenceTier
            }
        }

        let normTitleRaw = windowTitle.map(normalizeAndClean) ?? ""
        let cleanTitle = normTitleRaw.isEmpty
            ? ""
            : reTitleSiteSuffix.replacingMatches(in: normTitleRaw, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let windowPrefix80 = String(normTitleRaw.prefix(80))

        var workItems: [(key: String, text: String, tier: TyperetScreenTextConfidenceTier, isTitle: Bool)] = dedupBlocks
            .keys
            .sorted()
            .map { txt in ("b:\(txt)", txt, dedupBlocks[txt]!, false) }
        if !cleanTitle.isEmpty {
            workItems.append(("title", cleanTitle, .high, true))
        }

        let asciiTrimSet = CharacterSet(charactersIn: ".,;:-_")
        let shellTokTrimSet = CharacterSet(charactersIn: ".-_/")
        let shellSegTrimSet = CharacterSet(charactersIn: ".-_")

        for item in workItems {
            let bKey = item.key
            let norm = item.text
            let confTier = item.tier
            let isTitle = item.isTitle

            // Step 1: Security-first masking BEFORE any candidate extraction
            let safePre = maskSecurityAndHazards(norm, ownerTokens: ownerSet, maskTimes: false)
            guard !safePre.isEmpty, safePre != sentinel else { continue }
            if !isTitle && isDenseListingLine(safePre) { continue }

            // 1a) Calendar bullet events
            if !isTitle, let mCal = reCalEvent.firstMatch(in: safePre) {
                let rawEv = (safePre as NSString).substring(with: mCal.range(at: 1))
                let ev = cleanJPEntity(rawEv)
                if ev.count >= 2 && ev.count <= 14
                    && !ev.contains(sentinel)
                    && !reOnlyTimeNums.hasMatch(in: ev)
                    && !isDecomposableCommonJa(ev, lexicon: lex) {
                    record(ev, kind: "cal_event", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true)
                }
            }

            let masked = maskSecurityAndHazards(norm, ownerTokens: ownerSet, maskTimes: true)
            guard !masked.isEmpty, masked != sentinel else { continue }
            let maskedNS = masked as NSString
            let hasJPCtx = reHasJapanese.hasMatch(in: masked)

            // 1b) Bracketed entity tags `【...】`
            for m in reBracketEntity.matches(in: masked) {
                let inner = cleanJPEntity(maskedNS.substring(with: m.range(at: 1)))
                if inner.count >= 2 && inner.count <= 12
                    && !isDecomposableCommonJa(inner, lexicon: lex)
                    && !reBracketClause.hasMatch(in: inner) {
                    record(inner, kind: "bracket_entity", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                }
            }

            // 1c) Code declarations
            for m in reCodeDecl.matches(in: masked) {
                let ident = maskedNS.substring(with: m.range(at: 1))
                if isValidCamel(ident, lexicon: lex) || isValidUpperSnake(ident) {
                    record(ident, kind: "code_decl", baseScore: 5, blockKey: bKey, confTier: confTier, isDeclared: true, isBoundaryClear: true)
                }
            }

            // 1d) Shell command line prompt
            if !isTitle, let mSh = reShellCmd.firstMatch(in: masked) {
                let cmd = maskedNS.substring(with: mSh.range(at: 1))
                let cmdNS = cmd as NSString
                for mTok in reShellTok.matches(in: cmd) {
                    let rawT = cmdNS.substring(with: mTok.range).trimmingCharacters(in: shellTokTrimSet)
                    let parts = rawT.contains("/") ? rawT.split(separator: "/").map(String.init) : [rawT]
                    for part in parts {
                        let tok = part.trimmingCharacters(in: shellSegTrimSet)
                        guard tok.count >= 4, !isCommonEnglish(tok, lexicon: lex) else { continue }
                        if isValidCodeFileOrBrandDomain(tok, lexicon: lex)
                            || isValidKebabOrSnakeTool(tok, lexicon: lex, inPath: false)
                            || (isPureLowerASCIIAlpha(tok) && tok.count >= 5) {
                            record(tok, kind: "cmd_tool", baseScore: 5, blockKey: bKey, confTier: confTier, isDeclared: true, isBoundaryClear: true)
                        }
                    }
                }
            }

            // 2) Parenthetical alias pairs: `ラピダス(Rapidus)`
            for m in reParenAlias.matches(in: masked) {
                let jpT = cleanJPEntity(maskedNS.substring(with: m.range(at: 1)))
                let enT = maskedNS.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if jpT.count >= 3 && !isDecomposableCommonJa(jpT, lexicon: lex) {
                    record(jpT, kind: "paren_alias", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                }
                if enT.count >= 3 && !isCommonEnglish(enT, lexicon: lex) {
                    record(enT, kind: "paren_alias", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                }
            }

            // 3) Parenthetical lowercase tool names
            for m in reParenTool.matches(in: masked) {
                let tok = maskedNS.substring(with: m.range(at: 1))
                if !isCommonEnglish(tok, lexicon: lex) {
                    record(tok, kind: "paren_alias", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                }
            }

            // 4) Quoted ASCII phrases
            for m in reQuotedPhrase.matches(in: masked) {
                let phrase = maskedNS.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let words = phrase.split(separator: " ").map(String.init)
                if words.contains(where: { !isCommonEnglish($0, lexicon: lex) }) {
                    record(phrase, kind: "quoted_phrase", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                }
            }

            // 5) Quoted Japanese brand/product spans `「...」`
            for m in reJPQuotedBrand.matches(in: masked) {
                let inner = cleanJPEntity(maskedNS.substring(with: m.range(at: 1)))
                if inner.count >= 3 && inner.count <= 14
                    && !isDecomposableCommonJa(inner, lexicon: lex)
                    && !reHasHiragana.hasMatch(in: inner) {
                    record(inner, kind: "jp_mixed_entity", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                }
            }

            // 6) Bullet-item leading tool/app name
            if !isTitle, let mBul = reBulletStart.firstMatch(in: masked) {
                let btok = maskedNS.substring(with: mBul.range(at: 1)).trimmingCharacters(in: shellSegTrimSet)
                if btok.count >= 3 {
                    if isValidCodeFileOrBrandDomain(btok, lexicon: lex) || isValidCamel(btok, lexicon: lex) {
                        record(btok, kind: "paren_alias", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true)
                    } else if isTitleCaseASCIIWord(btok) {
                        var allowShortParen = false
                        if btok.count <= 4 {
                            let pat = #"^[•●・\-*]\s+"# + NSRegularExpression.escapedPattern(for: btok) + #"\s*\("#
                            if let rx = try? NSRegularExpression(pattern: pat),
                               rx.firstMatch(in: masked, options: [], range: NSRange(location: 0, length: maskedNS.length)) != nil {
                                allowShortParen = true
                            }
                        }
                        if !isCommonEnglish(btok, lexicon: lex) || allowShortParen {
                            record(btok, kind: "proper_en", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true)
                        }
                    } else if isPureLowerASCIIAlpha(btok), btok.count >= 5, !isCommonEnglish(btok, lexicon: lex) {
                        record(btok, kind: "paren_alias", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true)
                    }
                }
            }

            // 7) Corporate prefix entities
            for m in reCorpPrefix.matches(in: masked) {
                let surf = cleanJPEntity(maskedNS.substring(with: m.range))
                if surf.count >= 6 {
                    record(surf, kind: "corp_entity", baseScore: 6, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                }
            }

            // 8) Organization suffix entities
            for m in reOrgSuffix.matches(in: masked) {
                var surf = cleanJPEntity(maskedNS.substring(with: m.range))
                surf = reLeadingOrgNoise.replacingMatches(in: surf, with: "")
                if surf.count >= 3 && !orgSuffixSet.contains(surf) && !reLeadingHiragana.hasMatch(in: surf) {
                    record(surf, kind: "jp_org_compound", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                }
            }

            // 9) Domain suffix compounds
            for rxDom in [reDomainSuffix, reDomainCompoundHead] {
                for m in rxDom.matches(in: masked) {
                    let surf = cleanJPEntity(maskedNS.substring(with: m.range))
                    if surf.count >= 4 {
                        record(surf, kind: "jp_org_compound", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                    }
                }
            }

            // 10) Mixed-script Japanese proper entities
            for m in reJPMixed.matches(in: masked) {
                let surf = cleanJPEntity(maskedNS.substring(with: m.range))
                if surf.count >= 4 && !isDecomposableCommonJa(surf, lexicon: lex) {
                    let surfNS = surf as NSString
                    let partsKt = reKataPiece.matches(in: surf).map { surfNS.substring(with: $0.range) }
                    let partsKj = reKanjiPiece.matches(in: surf).map { surfNS.substring(with: $0.range) }
                    if !partsKt.isEmpty && !partsKj.isEmpty && !reHasASCIILetter.hasMatch(in: surf) {
                        if partsKt.allSatisfy({ lex.jaCommonC.contains($0) }) {
                            continue
                        }
                    }
                    record(surf, kind: "jp_mixed_entity", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                }
            }

            // 11) Hiragana+Katakana brand names
            for m in reHiraKataBrand.matches(in: masked) {
                let surf = maskedNS.substring(with: m.range)
                if let mSplit = reHiraKataSplit.firstMatch(in: surf) {
                    let surfNS = surf as NSString
                    let hPfx = surfNS.substring(with: mSplit.range(at: 1))
                    let kPart = surfNS.substring(with: mSplit.range(at: 2))
                    if !lex.jaCommonC.contains(kPart) && !reHiraGrammarPrefix.hasMatch(in: hPfx) {
                        record(surf, kind: "jp_mixed_entity", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                    }
                }
            }

            // 12) Standalone Katakana
            for m in reKataRun.matches(in: masked) {
                let surf = maskedNS.substring(with: m.range)
                if reBadKataEdge.hasMatch(in: surf) || lex.jaCommonC.contains(surf) {
                    continue
                }
                var baseK = surf.count >= 4 ? 4 : 3
                if lex.jaProper.contains(surf) {
                    baseK = 5
                }
                record(surf, kind: "katakana", baseScore: baseK, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
            }

            // 13) Clean maximal Kanji runs (ONLY 2..6 chars; never slice >6)
            for m in reKanjiRun.matches(in: masked) {
                var surf = maskedNS.substring(with: m.range)
                guard surf.count <= 6 else { continue }
                let st = m.range.location
                let ed = m.range.location + m.range.length
                let prevChar: Character? = st > 0 ? maskedNS.substring(with: NSRange(location: st - 1, length: 1)).first : nil
                let nextChar: Character? = ed < maskedNS.length ? maskedNS.substring(with: NSRange(location: ed, length: 1)).first : nil

                if let p = prevChar, let n = nextChar, p.isNumber && n.isNumber {
                    continue
                }
                if let lastCh = surf.last, let nextCh = nextChar,
                   okuriganaStems.contains(lastCh),
                   reHasHiragana.hasMatch(in: String(nextCh)) {
                    continue
                }
                if st >= 2, let firstCh = surf.first, hiraPrefixKanji.contains(firstCh) {
                    let prev2 = maskedNS.substring(with: NSRange(location: st - 2, length: 2))
                    if prev2.count == 2 && prev2.allSatisfy({ reHasHiragana.hasMatch(in: String($0)) }) {
                        continue
                    }
                }
                if surf.hasSuffix("様") || surf.hasSuffix("殿") {
                    continue
                }
                if surf.hasSuffix("社長") || surf.hasSuffix("部長") || surf.hasSuffix("課長") {
                    if surf.count >= 5 {
                        surf = String(surf.dropLast(2))
                    } else {
                        continue
                    }
                }
                if surf.count == 2, let p = prevChar, p == "お" || p == "ご" {
                    continue
                }
                if lex.jaProper.contains(surf) && surf.count >= 3 {
                    record(surf, kind: "ja_proper_dict", baseScore: 5, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                    continue
                }
                if isDecomposableCommonJa(surf, lexicon: lex) {
                    continue
                }
                let baseJ = surf.count >= 3 ? 4 : 3
                record(surf, kind: "kanji", baseScore: baseJ, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
            }

            // 14) Proper multi-word English phrases (strictly within ONE segment, never bridging SENTINEL)
            for segSub in masked.split(separator: Character(sentinel), omittingEmptySubsequences: true) {
                let seg = String(segSub)
                let segNS = seg as NSString
                for mPh in reTitlePhrase.matches(in: seg) {
                    var words = segNS.substring(with: mPh.range(at: 1))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .split(separator: " ")
                        .map(String.init)
                    guard !words.isEmpty, words[0] != "Al" else { continue }
                    if words.contains(where: { isOCRCorruptedWord($0, lexicon: lex) }) { continue }
                    while words.count >= 2 && navSuffixWords.contains(words.last!.lowercased()) {
                        words.removeLast()
                    }
                    guard words.count >= 2 else { continue }
                    guard !navPrefixWords.contains(words[0].lowercased()) else { continue }
                    guard !words.contains(where: { $0.count <= 1 }) else { continue }
                    let hasNonCommon = words.contains { !isCommonEnglish($0, lexicon: lex) }
                    let isThePub = words.count == 2
                        && words[0] == "The"
                        && !["world", "new", "first", "last", "next", "same", "other"].contains(words[1].lowercased())
                    guard hasNonCommon || isThePub else { continue }
                    let phrase = words.joined(separator: " ")
                    if phrase.count <= 26 {
                        record(phrase, kind: "proper_phrase", baseScore: 5, blockKey: bKey, confTier: confTier, isBoundaryClear: true, fromTitle: isTitle)
                    }
                }
            }

            // 15) Full-token ASCII identifiers & proper single words
            for mTok in reFullASCIITok.matches(in: masked) {
                var rawTok = maskedNS.substring(with: mTok.range)
                if rawTok.contains("'") || rawTok.contains("’") {
                    let partsAp = rawTok.split(whereSeparator: { $0 == "'" || $0 == "’" }).map(String.init)
                    if partsAp.count == 2 && partsAp[1].lowercased() == "s" && !partsAp[0].isEmpty {
                        rawTok = partsAp[0]
                    } else {
                        continue
                    }
                }

                let isPath = rawTok.contains("/")
                var segments: [String] = []
                let pathParts = isPath ? rawTok.split(separator: "/").map(String.init) : [rawTok]
                for psegRaw in pathParts {
                    let pseg = psegRaw.trimmingCharacters(in: asciiTrimSet)
                    guard !pseg.isEmpty else { continue }
                    if pseg.contains(".") && !isValidCodeFileOrBrandDomain(pseg, lexicon: lex) {
                        segments.append(contentsOf: pseg.split(separator: ".").map(String.init).filter { !$0.isEmpty })
                    } else {
                        segments.append(pseg)
                    }
                }

                for seg in segments {
                    let tok = seg.trimmingCharacters(in: asciiTrimSet)
                    guard tok.count >= 2, let firstCh = tok.first, !firstCh.isNumber else { continue }
                    guard !isOCRCorruptedWord(tok, lexicon: lex) else { continue }

                    if isValidUpperSnake(tok) {
                        record(tok, kind: "upper_snake", baseScore: 5, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                    } else if isValidCamel(tok, lexicon: lex) {
                        let humps = reCamelHump.matches(in: tok).count
                        let baseC = humps >= 3 ? 6 : 5
                        record(tok, kind: "camel", baseScore: baseC, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                    } else if isValidCodeFileOrBrandDomain(tok, lexicon: lex) {
                        record(tok, kind: "code_or_brand", baseScore: 5, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                    } else if isValidKebabOrSnakeTool(tok, lexicon: lex, inPath: isPath) {
                        record(tok, kind: "kebab_tool", baseScore: 4, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                    } else if isValidAcronym(tok, lexicon: lex) {
                        record(tok, kind: "acronym", baseScore: 4, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                    } else if isTitleCaseASCIIWord(tok) {
                        let lowTok = tok.lowercased()
                        let isNavOrSyntax = universalSyntaxEn.contains(lowTok)
                            || navSuffixWords.contains(lowTok)
                            || navPrefixWords.contains(lowTok)
                        if !isCommonEnglish(tok, lexicon: lex) {
                            record(tok, kind: "proper_en", baseScore: 4, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                        } else if hasJPCtx && !isNavOrSyntax {
                            record(tok, kind: "proper_en", baseScore: 4, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                        } else if !isNavOrSyntax {
                            let pat = #"\b(?:in|on|via)\s+"# + NSRegularExpression.escapedPattern(for: tok) + #"\b"#
                            if let rx = try? NSRegularExpression(pattern: pat),
                               rx.firstMatch(in: masked, options: [], range: NSRange(location: 0, length: maskedNS.length)) != nil {
                                record(tok, kind: "proper_en", baseScore: 3, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                            }
                        }
                    } else if isPureLowerASCIIAlpha(tok), tok.count >= 5, !isCommonEnglish(tok, lexicon: lex) {
                        record(tok, kind: "lower_tool", baseScore: 3, blockKey: bKey, confTier: confTier, fromTitle: isTitle)
                    }
                }
            }
        }

        // Step 5: Unified Evidence-Based Scoring
        var scored: [ScoredCandidate] = []
        scored.reserveCapacity(cands.count)
        for (_, entry) in cands {
            guard let canonical = entry.variantBlocks.sorted(by: { lhs, rhs in
                if lhs.value.count != rhs.value.count {
                    return lhs.value.count > rhs.value.count
                }
                let lhsHasUpper = lhs.key.contains { $0.isUppercase }
                let rhsHasUpper = rhs.key.contains { $0.isUppercase }
                if lhsHasUpper != rhsHasUpper {
                    return lhsHasUpper
                }
                return lhs.key < rhs.key
            }).first?.key else { continue }

            let kind = entry.kinds.min { (kindPriority[$0] ?? 99) < (kindPriority[$1] ?? 99) } ?? "lower_tool"
            let nBody = entry.bodyBlocks.count
            let nHigh = entry.highConfBlocks.count

            var score = entry.baseScore
            if nBody >= 3 {
                score += 3
            } else if nBody >= 2 {
                score += 2
            }
            if entry.declared {
                score += 2
            }
            if entry.boundaryClear {
                score += 1
            }
            if entry.fromTitle && nBody >= 1 {
                score += 1
            } else if entry.fromTitle && nBody == 0 {
                if ["proper_en", "camel", "code_or_brand", "proper_phrase", "corp_entity"].contains(kind) {
                    score += 1
                } else {
                    score -= 2
                }
            }
            if nHigh == 0 && nBody <= 1 && !entry.fromTitle {
                score -= 2
            }
            if kind == "lower_tool" && nBody < 2 && !entry.declared && !entry.fromTitle {
                score -= 2
            }
            if kind == "kanji" && canonical.count == 2 && nBody < 2 && !entry.boundaryClear {
                score -= 2
            }
            if !windowPrefix80.isEmpty && windowPrefix80.contains(canonical) && nBody >= 1 {
                score -= 2
            }

            if score >= limits.minScore {
                scored.append(ScoredCandidate(score: score, nBody: nBody, surface: canonical, kind: kind))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.nBody != rhs.nBody { return lhs.nBody > rhs.nBody }
            let lp = kindPriority[lhs.kind] ?? 99
            let rp = kindPriority[rhs.kind] ?? 99
            if lp != rp { return lp < rp }
            if lhs.surface.count != rhs.surface.count { return lhs.surface.count > rhs.surface.count }
            return lhs.surface < rhs.surface
        }

        func termsLineTokenCount(_ list: [String]) -> Int {
            countTokens("Terms: " + list.joined(separator: ", ") + "\n")
        }

        func subsumes(_ longer: String, _ shorter: String) -> Bool {
            let ll = longer.lowercased()
            let sl = shorter.lowercased()
            guard ll != sl, ll.count > sl.count, ll.contains(sl) else { return false }
            if !isPureASCII(sl) {
                return true
            }
            let pat = #"(?<![a-z0-9])"# + NSRegularExpression.escapedPattern(for: sl) + #"(?![a-z0-9])"#
            guard let rx = try? NSRegularExpression(pattern: pat) else { return false }
            let ns = ll as NSString
            return rx.firstMatch(in: ll, options: [], range: NSRange(location: 0, length: ns.length)) != nil
        }

        // Step 6: Late Subsumption & Token Budget
        var selected: [String] = []
        for cand in scored {
            let low = cand.surface.lowercased()
            if selected.contains(where: { $0.lowercased() == low }) {
                continue
            }
            if selected.contains(where: { subsumes($0, cand.surface) }) {
                continue
            }
            let replaced = selected.filter { !subsumes(cand.surface, $0) }
            if replaced.count >= limits.maxTerms {
                continue
            }
            let trial = replaced + [cand.surface]
            if termsLineTokenCount(trial) > limits.maxTokens {
                continue
            }
            selected = trial
        }

        return selected
    }
}
