import Foundation

public enum TyperetConversionErrorKind: String, Equatable, Sendable {
    case offline
    case timeout
    case rateLimited = "rate_limited"
    case serverUnavailable = "server_unavailable"
    case inputTooLarge = "input_too_large"
    case badRequest = "bad_request"
    case configurationUnavailable = "configuration_unavailable"
    case invalidResponse = "invalid_response"
    case other
}

public struct TyperetConversionErrorNotice: Equatable, Sendable {
    public var kind: TyperetConversionErrorKind
    public var title: String
    public var hint: String
    public var statusCode: Int?

    public init(
        kind: TyperetConversionErrorKind,
        title: String,
        hint: String,
        statusCode: Int? = nil
    ) {
        self.kind = kind
        self.title = title
        self.hint = hint
        self.statusCode = statusCode
    }

    public static func configurationUnavailable() -> TyperetConversionErrorNotice {
        TyperetConversionErrorNotice(
            kind: .configurationUnavailable,
            title: "設定を読み込めないため変換できません",
            hint: "設定ファイルを確認してください"
        )
    }

    public static func from(_ error: Error) -> TyperetConversionErrorNotice {
        if let ftError = error as? TyperetFTError {
            return fromFTError(ftError)
        }
        if let urlError = error as? URLError {
            return fromURLErrorCode(urlError.code)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return fromURLErrorCode(URLError.Code(rawValue: nsError.code))
        }
        return TyperetConversionErrorNotice(
            kind: .other,
            title: "変換に失敗しました",
            hint: "Enter で再試行 · Tab でローカル変換"
        )
    }

    private static func fromFTError(_ error: TyperetFTError) -> TyperetConversionErrorNotice {
        switch error {
        case .invalidConfig:
            return configurationUnavailable()
        case .invalidResponse:
            return TyperetConversionErrorNotice(
                kind: .invalidResponse,
                title: "変換サーバーから不正な応答が返りました",
                hint: "Enter で再試行 · Tab でローカル変換"
            )
        case .httpStatus(let status, _, let retryAfterSeconds):
            switch status {
            case 429:
                let title: String
                if let retryAfterSeconds, (1...300).contains(retryAfterSeconds) {
                    title = "リクエストが集中しています（約\(retryAfterSeconds)秒後に再試行）"
                } else {
                    title = "リクエストが集中しています"
                }
                return TyperetConversionErrorNotice(
                    kind: .rateLimited,
                    title: title,
                    hint: "少し待って Enter · Tab でローカル変換",
                    statusCode: status
                )
            case 408, 504:
                return TyperetConversionErrorNotice(
                    kind: .timeout,
                    title: "変換がタイムアウトしました",
                    hint: "Enter で再試行 · Tab でローカル変換",
                    statusCode: status
                )
            case 502, 503:
                return TyperetConversionErrorNotice(
                    kind: .serverUnavailable,
                    title: "変換サーバーが一時的に利用できません",
                    hint: "少し待って Enter · Tab でローカル変換",
                    statusCode: status
                )
            case 413:
                return TyperetConversionErrorNotice(
                    kind: .inputTooLarge,
                    title: "入力が長すぎるため変換できません",
                    hint: "短く区切るか Tab でローカル変換",
                    statusCode: status
                )
            case 400:
                return TyperetConversionErrorNotice(
                    kind: .badRequest,
                    title: "この入力は変換できませんでした",
                    hint: "入力を見直すか Tab でローカル変換",
                    statusCode: status
                )
            default:
                return TyperetConversionErrorNotice(
                    kind: .other,
                    title: "変換に失敗しました（HTTP \(status)）",
                    hint: "Enter で再試行 · Tab でローカル変換",
                    statusCode: status
                )
            }
        }
    }

    private static func fromURLErrorCode(_ code: URLError.Code) -> TyperetConversionErrorNotice {
        switch code {
        case .timedOut:
            return TyperetConversionErrorNotice(
                kind: .timeout,
                title: "変換がタイムアウトしました",
                hint: "Enter で再試行 · Tab でローカル変換"
            )
        case .notConnectedToInternet,
             .cannotFindHost,
             .cannotConnectToHost,
             .networkConnectionLost,
             .dnsLookupFailed,
             .internationalRoamingOff,
             .dataNotAllowed,
             .callIsActive,
             .secureConnectionFailed,
             .cannotLoadFromNetwork:
            return TyperetConversionErrorNotice(
                kind: .offline,
                title: "変換サーバーに接続できません",
                hint: "Tab でローカル変換 · F6 でひらがな"
            )
        default:
            return TyperetConversionErrorNotice(
                kind: .other,
                title: "通信エラーで変換できませんでした",
                hint: "Enter で再試行 · Tab でローカル変換"
            )
        }
    }
}

public struct TyperetHUDRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }

    public var isFinite: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite
    }

    public var isZero: Bool {
        x == 0 && y == 0 && width == 0 && height == 0
    }

    public func contains(pointX: Double, pointY: Double, tolerance: Double = 0) -> Bool {
        pointX >= minX - tolerance
            && pointX <= maxX + tolerance
            && pointY >= minY - tolerance
            && pointY <= maxY + tolerance
    }
}

public struct TyperetHUDSize: Equatable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct TyperetHUDScreenBounds: Equatable, Sendable {
    public var frame: TyperetHUDRect
    public var visibleFrame: TyperetHUDRect

    public init(frame: TyperetHUDRect, visibleFrame: TyperetHUDRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

public enum TyperetHUDAnchorMode: Equatable, Sendable {
    case belowCaret
    case aboveCaret
    case topRightFallback
}

public struct TyperetHUDPlacementResult: Equatable, Sendable {
    public var frame: TyperetHUDRect
    public var anchorMode: TyperetHUDAnchorMode

    public init(frame: TyperetHUDRect, anchorMode: TyperetHUDAnchorMode) {
        self.frame = frame
        self.anchorMode = anchorMode
    }
}

public enum TyperetHUDPlacement {
    public static let caretGap: Double = 8
    public static let screenMargin: Double = 12
    public static let fallbackRightMargin: Double = 16
    public static let fallbackTopMargin: Double = 14

    /// Computes a macOS screen-coordinate frame (bottom-left origin, Y upward).
    /// Places the HUD directly below the caret when valid, flips above the caret
    /// near the bottom edge, and falls back to the top-right corner of the active
    /// screen when the client cannot report a usable caret rectangle.
    public static func resolve(
        panelSize: TyperetHUDSize,
        caretRect: TyperetHUDRect?,
        screens: [TyperetHUDScreenBounds],
        fallbackScreen: TyperetHUDScreenBounds,
        fallbackTopOffset: Double = 0
    ) -> TyperetHUDPlacementResult {
        if let caretRect,
           let matchedScreen = matchingScreen(for: caretRect, in: screens) {
            let visible = matchedScreen.visibleFrame
            let minX = visible.minX + screenMargin
            let maxX = max(minX, visible.maxX - panelSize.width - screenMargin)
            let clampedX = min(max(caretRect.minX, minX), maxX)

            let belowY = caretRect.minY - caretGap - panelSize.height
            let minY = visible.minY + screenMargin
            let maxY = max(minY, visible.maxY - panelSize.height - screenMargin)

            if belowY >= minY {
                let clampedY = min(belowY, maxY)
                return TyperetHUDPlacementResult(
                    frame: TyperetHUDRect(
                        x: clampedX,
                        y: clampedY,
                        width: panelSize.width,
                        height: panelSize.height
                    ),
                    anchorMode: .belowCaret
                )
            }

            let aboveY = caretRect.maxY + caretGap
            let clampedY = min(max(aboveY, minY), maxY)
            return TyperetHUDPlacementResult(
                frame: TyperetHUDRect(
                    x: clampedX,
                    y: clampedY,
                    width: panelSize.width,
                    height: panelSize.height
                ),
                anchorMode: .aboveCaret
            )
        }

        let visible = fallbackScreen.visibleFrame
        let minX = visible.minX + screenMargin
        let x = max(minX, visible.maxX - panelSize.width - fallbackRightMargin)
        let minY = visible.minY + screenMargin
        let rawY = visible.maxY - panelSize.height - fallbackTopMargin - max(0, fallbackTopOffset)
        let y = max(minY, rawY)
        return TyperetHUDPlacementResult(
            frame: TyperetHUDRect(
                x: x,
                y: y,
                width: panelSize.width,
                height: panelSize.height
            ),
            anchorMode: .topRightFallback
        )
    }

    public static func matchingScreen(
        for caretRect: TyperetHUDRect,
        in screens: [TyperetHUDScreenBounds]
    ) -> TyperetHUDScreenBounds? {
        guard caretRect.isFinite,
              !caretRect.isZero,
              caretRect.width >= 0,
              caretRect.height >= 0
        else {
            return nil
        }
        // Reject bogus (0, 0) origin placeholders returned by apps that do not
        // implement IMKTextInput.firstRect properly (e.g. (0, 0, 0, 14) or (0, 0, 1, 0)).
        if caretRect.x == 0 && caretRect.y == 0 && caretRect.width <= 2 && caretRect.height <= 40 {
            return nil
        }
        let anchorX = caretRect.midX
        let anchorY = caretRect.midY
        return screens.first { screen in
            screen.frame.contains(pointX: anchorX, pointY: anchorY, tolerance: 8)
        }
    }
}
