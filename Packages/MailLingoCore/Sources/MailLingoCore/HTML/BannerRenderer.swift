import Foundation
import SwiftSoup

public enum BannerRenderer {
    // @Kubai087 `999 Design Tips · 027` 共享动效 Token
    private static let slotCurve = "cubic-bezier(0.22, 1, 0.36, 1)"
    private static let springFallback = "cubic-bezier(0.2, 1.32, 0.35, 1)"
    // 采样自 Preset 2i (stiffness: 600, damping: 30, mass: 1, 420ms, 峰值 +8.7% @ 157.5ms)
    private static let springLinear = "linear(0, 0.0766, 0.2519, 0.4609, 0.6605, 0.8263, 0.9489, 1.029, 1.072, 1.087, 1.084, 1.07, 1.052, 1.034, 1.019, 1.007, 0.999, 0.9945, 0.9925, 0.9924, 0.9935, 0.995, 0.9966, 0.998, 1)"

    /// 将译文内容与原文内容合并进同一个 HTML 文档，并在顶部注入纯 CSS 切换横幅（零 JavaScript）
    public static func renderTranslatedDocument(
        originalHTML: String,
        translatedBodyHTML: String,
        modelName _: String,
        displayMode: DisplayMode,
        fromCache: Bool
    ) -> String {
        let uid = String(UUID().uuidString.prefix(8)).lowercased()
        let toggleID = "ml-toggle-\(uid)"

        let cacheBadge = fromCache ? " · 缓存" : ""
        let modeText = displayMode == .bilingualParagraph ? "双语对照" : "已翻译"
        let originalBodyInner = extractBodyInnerHTML(originalHTML)

        let css = """
        <style id="ml-style-\(uid)">
        .ml-root-\(uid) {
            display: block !important;
        }
        #\(toggleID) {
            display: none !important;
        }
        .ml-banner-slot-\(uid) {
            display: grid !important;
            grid-template-rows: 1fr;
            margin-top: 0 !important;
            margin-left: 0 !important;
            margin-right: 0 !important;
            margin-bottom: 8px;
            animation: ml-banner-slot-open-\(uid) 280ms \(slotCurve) both;
        }
        .ml-banner-clip-\(uid) {
            min-height: 0 !important;
            overflow: hidden !important;
            padding: 1px 2px 5px 2px !important;
            margin: -1px -2px -5px -2px !important;
        }
        .ml-banner-\(uid) {
            display: flex !important;
            align-items: center !important;
            justify-content: space-between !important;
            gap: 12px !important;
            padding: 8px 12px !important;
            margin: 0 !important;
            border-radius: 10px !important;
            background-color: #f0f6ff !important;
            border: 1px solid #c7dfff !important;
            box-shadow: 0 1px 2px rgba(0, 0, 0, 0.04) !important;
            color: #1c2b3a !important;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif !important;
            font-size: 13px !important;
            line-height: 1.4 !important;
            box-sizing: border-box !important;
            transform-origin: top center !important;
            animation: ml-banner-move-\(uid) 360ms \(springFallback) both, ml-banner-fade-\(uid) 150ms ease-out both;
            animation: ml-banner-move-\(uid) 420ms \(springLinear) both, ml-banner-fade-\(uid) 150ms ease-out both;
        }
        .ml-banner-left-\(uid) {
            display: flex !important;
            align-items: center !important;
            gap: 8px !important;
            flex-wrap: wrap !important;
            animation: ml-content-l-\(uid) 240ms \(slotCurve) 25ms both;
        }
        .ml-badge-\(uid) {
            display: inline-block !important;
            padding: 2px 7px !important;
            border-radius: 4px !important;
            background-color: #0066cc !important;
            color: #ffffff !important;
            font-size: 11px !important;
            font-weight: 600 !important;
        }
        .ml-btn-\(uid) {
            display: inline-block !important;
            padding: 4px 10px !important;
            border-radius: 6px !important;
            background-color: #ffffff !important;
            border: 1px solid #b8d0eb !important;
            color: #0066cc !important;
            font-size: 12px !important;
            font-weight: 500 !important;
            cursor: pointer !important;
            user-select: none !important;
            white-space: nowrap !important;
            animation: ml-content-r-\(uid) 240ms \(slotCurve) 45ms both;
            transition: background-color 0.18s ease, border-color 0.18s ease, transform 0.12s ease !important;
        }
        .ml-btn-\(uid):hover {
            background-color: #e6f0ff !important;
        }
        .ml-btn-\(uid):active {
            transform: scale(0.97) !important;
        }
        /* 默认状态：显示译文容器 */
        .ml-translated-\(uid) {
            display: block !important;
            animation: ml-body-in-\(uid) 240ms \(slotCurve) both;
        }
        .ml-original-\(uid) { display: none !important; }
        .ml-status-tr-\(uid) { display: inline !important; }
        .ml-status-orig-\(uid) { display: none !important; }
        .ml-lbl-orig-\(uid) { display: inline !important; }
        .ml-lbl-tr-\(uid) { display: none !important; }

        /* 勾选状态：切换原文容器 */
        #\(toggleID):checked ~ .ml-translated-\(uid) { display: none !important; }
        #\(toggleID):checked ~ .ml-original-\(uid) {
            display: block !important;
            animation: ml-body-in-\(uid) 240ms \(slotCurve) both;
        }
        #\(toggleID):checked ~ .ml-banner-slot-\(uid) .ml-status-tr-\(uid) { display: none !important; }
        #\(toggleID):checked ~ .ml-banner-slot-\(uid) .ml-status-orig-\(uid) { display: inline !important; }
        #\(toggleID):checked ~ .ml-banner-slot-\(uid) .ml-lbl-orig-\(uid) { display: none !important; }
        #\(toggleID):checked ~ .ml-banner-slot-\(uid) .ml-lbl-tr-\(uid) { display: inline !important; }

        @keyframes ml-banner-slot-open-\(uid) {
            0% { grid-template-rows: 0fr; margin-bottom: 0; }
            100% { grid-template-rows: 1fr; margin-bottom: 8px; }
        }
        @keyframes ml-banner-move-\(uid) {
            0% { transform: translateY(-10px) scale(0.97, 0.90); }
            100% { transform: translateY(0) scale(1, 1); }
        }
        @keyframes ml-banner-fade-\(uid) {
            0% { opacity: 0; }
            100% { opacity: 1; }
        }
        @keyframes ml-content-l-\(uid) {
            0% { opacity: 0; transform: translateX(-6px); }
            100% { opacity: 1; transform: translateX(0); }
        }
        @keyframes ml-content-r-\(uid) {
            0% { opacity: 0; transform: translateX(6px); }
            100% { opacity: 1; transform: translateX(0); }
        }
        @keyframes ml-body-in-\(uid) {
            0% { opacity: 0.92; }
            100% { opacity: 1; }
        }

        @media (prefers-reduced-motion: reduce) {
            .ml-banner-slot-\(uid) {
                grid-template-rows: 1fr;
                animation: none !important;
            }
            .ml-banner-\(uid) {
                animation: ml-banner-fade-\(uid) 150ms ease-out both !important;
            }
            .ml-banner-left-\(uid),
            .ml-btn-\(uid),
            .ml-translated-\(uid),
            #\(toggleID):checked ~ .ml-original-\(uid) {
                animation: none !important;
            }
            .ml-btn-\(uid) {
                transition: none !important;
            }
        }

        @media (prefers-color-scheme: dark) {
            .ml-banner-\(uid) {
                background-color: #1c2735 !important;
                border-color: #2f435c !important;
                color: #e5eef8 !important;
                box-shadow: 0 1px 2px rgba(0, 0, 0, 0.22) !important;
            }
            .ml-badge-\(uid) {
                background-color: #2c82e8 !important;
            }
            .ml-btn-\(uid) {
                background-color: #253345 !important;
                border-color: #3d5673 !important;
                color: #7cb7ff !important;
            }
            .ml-btn-\(uid):hover {
                background-color: #2f4158 !important;
            }
            .ml-bilingual-tr {
                color: #8ab4f8 !important;
            }
        }
        </style>
        """

        let wrapper = """
        <div class="ml-root-\(uid)">
            <input type="checkbox" id="\(toggleID)" />
            <div class="ml-banner-slot-\(uid)">
                <div class="ml-banner-clip-\(uid)">
                    <div class="ml-banner-\(uid)">
                        <div class="ml-banner-left-\(uid)">
                            <span class="ml-badge-\(uid)">MailLingo</span>
                            <span class="ml-status-tr-\(uid)">\(modeText)\(cacheBadge)</span>
                            <span class="ml-status-orig-\(uid)">当前显示：原始邮件</span>
                        </div>
                        <label for="\(toggleID)" class="ml-btn-\(uid)">
                            <span class="ml-lbl-orig-\(uid)">查看原文</span>
                            <span class="ml-lbl-tr-\(uid)">查看译文</span>
                        </label>
                    </div>
                </div>
            </div>
            <div class="ml-translated-\(uid)">\(translatedBodyHTML)</div>
            <div class="ml-original-\(uid)">\(originalBodyInner)</div>
        </div>
        """

        return injectIntoOriginalHTML(originalHTML: originalHTML, css: css, bodyContent: wrapper)
    }

    /// 手动翻译进行中的邮件内嵌加载条（纯 CSS + SVG，无任何弹窗与 JS）：
    /// 横幅按 @Kubai087 规范弹簧弹出，左侧展示复刻 `libraries.dev/orbs` 的 `working` 3D 多轨道思考球。
    public static func renderTranslatingDocument(
        originalHTML: String,
        modelName _: String
    ) -> String {
        let uid = String(UUID().uuidString.prefix(8)).lowercased()
        let originalBodyInner = extractBodyInnerHTML(originalHTML)
        let workingOrbSVG = makeWorkingOrbSVG(uid: uid)

        let css = """
        <style id="ml-loading-style-\(uid)">
        .ml-load-slot-\(uid) {
            display: grid !important;
            grid-template-rows: 1fr;
            margin-top: 0 !important;
            margin-left: 0 !important;
            margin-right: 0 !important;
            margin-bottom: 8px;
            animation: ml-load-slot-open-\(uid) 280ms \(slotCurve) both;
        }
        .ml-load-clip-\(uid) {
            min-height: 0 !important;
            overflow: hidden !important;
            padding: 1px 2px 5px 2px !important;
            margin: -1px -2px -5px -2px !important;
        }
        .ml-load-banner-\(uid) {
            display: flex !important;
            align-items: center !important;
            gap: 10px !important;
            padding: 8px 12px !important;
            margin: 0 !important;
            border-radius: 10px !important;
            background-color: #f0f6ff !important;
            border: 1px solid #c7dfff !important;
            box-shadow: 0 1px 2px rgba(0, 0, 0, 0.04) !important;
            color: #1c2b3a !important;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif !important;
            font-size: 13px !important;
            line-height: 1.4 !important;
            box-sizing: border-box !important;
            transform-origin: top center !important;
            animation: ml-load-move-\(uid) 360ms \(springFallback) both, ml-load-fade-\(uid) 150ms ease-out both;
            animation: ml-load-move-\(uid) 420ms \(springLinear) both, ml-load-fade-\(uid) 150ms ease-out both;
        }
        .ml-orb-wrap-\(uid) {
            display: inline-flex !important;
            align-items: center !important;
            justify-content: center !important;
            width: 28px !important;
            height: 28px !important;
            flex-shrink: 0 !important;
            animation: ml-load-orb-in-\(uid) 240ms \(slotCurve) 20ms both;
        }
        .ml-orb-\(uid) {
            width: 28px !important;
            height: 28px !important;
            display: block !important;
            overflow: visible !important;
        }
        .ml-orb-yaw-\(uid) {
            transform-box: view-box;
            transform-origin: 32px 32px;
            animation: ml-orb-cw-\(uid) 28s linear infinite;
        }
        .ml-orb-arm-\(uid),
        .ml-orb-unspin-\(uid),
        .ml-op-\(uid) {
            transform-box: view-box;
            transform-origin: 0px 0px;
        }
        .ml-og-\(uid) {
            fill: #6c8098;
        }
        .ml-op-\(uid) {
            fill: #1f3349;
        }
        .ml-load-status-\(uid) {
            color: #4a607a !important;
            font-size: 12.5px !important;
            font-weight: 500 !important;
            animation: ml-load-txt-in-\(uid) 240ms \(slotCurve) 40ms both;
        }
        @keyframes ml-load-slot-open-\(uid) {
            0% { grid-template-rows: 0fr; margin-bottom: 0; }
            100% { grid-template-rows: 1fr; margin-bottom: 8px; }
        }
        @keyframes ml-load-move-\(uid) {
            0% { transform: translateY(-10px) scale(0.97, 0.90); }
            100% { transform: translateY(0) scale(1, 1); }
        }
        @keyframes ml-load-fade-\(uid) {
            0% { opacity: 0; }
            100% { opacity: 1; }
        }
        @keyframes ml-load-orb-in-\(uid) {
            0% { opacity: 0; transform: scale(0.86); }
            100% { opacity: 1; transform: scale(1); }
        }
        @keyframes ml-load-txt-in-\(uid) {
            0% { opacity: 0; transform: translateX(-6px); }
            100% { opacity: 1; transform: translateX(0); }
        }
        @keyframes ml-orb-cw-\(uid) {
            from { transform: rotate(0deg); }
            to { transform: rotate(360deg); }
        }
        @keyframes ml-orb-ccw-\(uid) {
            from { transform: rotate(360deg); }
            to { transform: rotate(0deg); }
        }
        @keyframes ml-orb-depth-cw-\(uid) {
            0%, 100% { transform: scale(0.84); opacity: 0.72; }
            25% { transform: scale(1.18); opacity: 1; }
            50% { transform: scale(0.84); opacity: 0.72; }
            75% { transform: scale(0.56); opacity: 0.38; }
        }
        @keyframes ml-orb-depth-ccw-\(uid) {
            0%, 100% { transform: scale(0.84); opacity: 0.72; }
            25% { transform: scale(0.56); opacity: 0.38; }
            50% { transform: scale(0.84); opacity: 0.72; }
            75% { transform: scale(1.18); opacity: 1; }
        }
        @media (prefers-reduced-motion: reduce) {
            .ml-load-slot-\(uid) {
                grid-template-rows: 1fr;
                animation: none !important;
            }
            .ml-load-banner-\(uid) {
                animation: ml-load-fade-\(uid) 150ms ease-out both !important;
            }
            .ml-orb-wrap-\(uid),
            .ml-load-status-\(uid),
            .ml-orb-yaw-\(uid),
            .ml-orb-arm-\(uid),
            .ml-orb-unspin-\(uid),
            .ml-op-\(uid) {
                animation: none !important;
            }
        }
        @media (prefers-color-scheme: dark) {
            .ml-load-banner-\(uid) {
                background-color: #1c2735 !important;
                border-color: #2f435c !important;
                color: #e5eef8 !important;
                box-shadow: 0 1px 2px rgba(0, 0, 0, 0.22) !important;
            }
            .ml-og-\(uid) {
                fill: #6d7f96;
            }
            .ml-op-\(uid) {
                fill: #e8eff8;
            }
            .ml-load-status-\(uid) {
                color: #a9bfd8 !important;
            }
        }
        </style>
        """

        let wrapper = """
        <div class="ml-load-root-\(uid)">
            <div class="ml-load-slot-\(uid)">
                <div class="ml-load-clip-\(uid)">
                    <div class="ml-load-banner-\(uid)">
                        <span class="ml-orb-wrap-\(uid)">
                            <svg class="ml-orb-\(uid)" viewBox="0 0 64 64" width="28" height="28" role="img" aria-label="正在翻译">
                                \(workingOrbSVG)
                            </svg>
                        </span>
                        <span class="ml-load-status-\(uid)">正在翻译...</span>
                    </div>
                </div>
            </div>
            \(originalBodyInner)
        </div>
        """

        return injectIntoOriginalHTML(originalHTML: originalHTML, css: css, bodyContent: wrapper)
    }

    /// 翻译失败或超时时的轻量降级提示横幅（原样保留原文，支持纯 CSS 点击隐藏提示）
    public static func renderErrorFallbackDocument(
        originalHTML: String,
        reason: String
    ) -> String {
        let uid = String(UUID().uuidString.prefix(8)).lowercased()
        let dismissID = "ml-dismiss-\(uid)"
        let safeReason = Entities.escape(reason)
        let originalBodyInner = extractBodyInnerHTML(originalHTML)

        let css = """
        <style id="ml-err-style-\(uid)">
        #\(dismissID) { display: none !important; }
        #\(dismissID):checked ~ .ml-err-slot-\(uid) { display: none !important; }
        .ml-err-slot-\(uid) {
            display: grid !important;
            grid-template-rows: 1fr;
            margin-top: 0 !important;
            margin-left: 0 !important;
            margin-right: 0 !important;
            margin-bottom: 10px;
            animation: ml-err-slot-open-\(uid) 280ms \(slotCurve) both;
        }
        .ml-err-clip-\(uid) {
            min-height: 0 !important;
            overflow: hidden !important;
            padding: 1px 2px 5px 2px !important;
            margin: -1px -2px -5px -2px !important;
        }
        .ml-err-banner-\(uid) {
            display: flex !important;
            align-items: center !important;
            justify-content: space-between !important;
            gap: 10px !important;
            padding: 8px 12px !important;
            margin: 0 !important;
            border-radius: 10px !important;
            background-color: #fff6e6 !important;
            border: 1px solid #f5d08a !important;
            box-shadow: 0 1px 2px rgba(0, 0, 0, 0.04) !important;
            color: #6b4500 !important;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif !important;
            font-size: 12px !important;
            line-height: 1.4 !important;
            box-sizing: border-box !important;
            transform-origin: top center !important;
            animation: ml-err-move-\(uid) 360ms \(springFallback) both, ml-err-fade-\(uid) 150ms ease-out both;
            animation: ml-err-move-\(uid) 420ms \(springLinear) both, ml-err-fade-\(uid) 150ms ease-out both;
        }
        .ml-err-msg-\(uid) {
            animation: ml-err-msg-in-\(uid) 240ms \(slotCurve) 25ms both;
        }
        .ml-err-close-\(uid) {
            cursor: pointer !important;
            padding: 3px 9px !important;
            border-radius: 6px !important;
            border: 1px solid #e0b86b !important;
            background: #ffffff !important;
            color: #6b4500 !important;
            white-space: nowrap !important;
            animation: ml-err-close-in-\(uid) 240ms \(slotCurve) 45ms both;
            transition: background-color 0.18s ease, border-color 0.18s ease, transform 0.12s ease !important;
        }
        .ml-err-close-\(uid):hover {
            background: #ffefd2 !important;
        }
        .ml-err-close-\(uid):active {
            transform: scale(0.97) !important;
        }
        @keyframes ml-err-slot-open-\(uid) {
            0% { grid-template-rows: 0fr; margin-bottom: 0; }
            100% { grid-template-rows: 1fr; margin-bottom: 10px; }
        }
        @keyframes ml-err-move-\(uid) {
            0% { transform: translateY(-10px) scale(0.97, 0.90); }
            100% { transform: translateY(0) scale(1, 1); }
        }
        @keyframes ml-err-fade-\(uid) {
            0% { opacity: 0; }
            100% { opacity: 1; }
        }
        @keyframes ml-err-msg-in-\(uid) {
            0% { opacity: 0; transform: translateX(-6px); }
            100% { opacity: 1; transform: translateX(0); }
        }
        @keyframes ml-err-close-in-\(uid) {
            0% { opacity: 0; transform: translateX(6px); }
            100% { opacity: 1; transform: translateX(0); }
        }
        @media (prefers-reduced-motion: reduce) {
            .ml-err-slot-\(uid) {
                grid-template-rows: 1fr;
                animation: none !important;
            }
            .ml-err-banner-\(uid) {
                animation: ml-err-fade-\(uid) 150ms ease-out both !important;
            }
            .ml-err-msg-\(uid),
            .ml-err-close-\(uid) {
                animation: none !important;
            }
            .ml-err-close-\(uid) {
                transition: none !important;
            }
        }
        @media (prefers-color-scheme: dark) {
            .ml-err-banner-\(uid) {
                background-color: #332814 !important;
                border-color: #6b5220 !important;
                color: #f7d99c !important;
                box-shadow: 0 1px 2px rgba(0, 0, 0, 0.22) !important;
            }
            .ml-err-close-\(uid) {
                background: #42341b !important;
                border-color: #7d6128 !important;
                color: #f7d99c !important;
            }
            .ml-err-close-\(uid):hover {
                background: #524122 !important;
            }
        }
        </style>
        """

        let wrapper = """
        <div class="ml-err-root-\(uid)">
            <input type="checkbox" id="\(dismissID)" />
            <div class="ml-err-slot-\(uid)">
                <div class="ml-err-clip-\(uid)">
                    <div class="ml-err-banner-\(uid)">
                        <span class="ml-err-msg-\(uid)"><strong>MailLingo 翻译未生效：</strong>\(safeReason)（已原样展示原文）</span>
                        <label for="\(dismissID)" class="ml-err-close-\(uid)">关闭提示</label>
                    </div>
                </div>
            </div>
            \(originalBodyInner)
        </div>
        """

        return injectIntoOriginalHTML(originalHTML: originalHTML, css: css, bodyContent: wrapper)
    }

    // MARK: - Helpers

    private static func orbHash(_ a: Double, _ b: Double) -> Double {
        let v = sin(a * 12.9898 + b * 78.233) * 43758.5453
        return v - floor(v)
    }

    /// 复刻 `libraries.dev/orbs` 的 `working`（`mode: "orbits"`）3D 轨道思考球：
    /// 8 条不同倾角、半径与双向角速度的椭圆轨道，每条轨道包含 24 个虚迹点与 3 颗互差 120°、带景深缩放/透明度的旋转粒子。
    private static func makeWorkingOrbSVG(uid: String) -> String {
        let outerRadius = 32.0 * 0.84 // 26.88
        var orbitsMarkup: [String] = []

        for idx in 0..<8 {
            let r = Double(idx)
            let u = outerRadius * (0.48 + 0.50 * orbHash(r, 1.7))
            let rotDeg = 360.0 * orbHash(r, 1.7)
            let inc = acos(2.0 * orbHash(r, 5.2) - 1.0)
            let ratio = max(0.24, min(0.86, abs(cos(inc))))
            let invRatio = 1.0 / ratio
            let speed = (0.25 + 0.55 * orbHash(r, 8.9)) * 1.885
            let dur = (2.0 * .pi) / speed
            let cw = orbHash(r, 8.9) > 0.5
            let dir = cw ? "cw" : "ccw"
            let invDir = cw ? "ccw" : "cw"
            let phaseFrac = (6.0 * orbHash(r, 5.2)) / (2.0 * .pi)

            let uStr = String(format: "%.2f", u)
            let rotStr = String(format: "%.1f", rotDeg)
            let ratioStr = String(format: "%.4f", ratio)
            let invRatioStr = String(format: "%.4f", invRatio)
            let durStr = String(format: "%.2f", dur)

            var ghostDots: [String] = []
            ghostDots.reserveCapacity(24)
            for k in 0..<24 {
                let phi = (2.0 * .pi * Double(k)) / 24.0
                let x = String(format: "%.2f", u * cos(phi))
                let y = String(format: "%.2f", ratio * u * sin(phi))
                let op = String(format: "%.2f", 0.18 + 0.32 * ((sin(phi) + 1.0) * 0.5))
                ghostDots.append("<circle class=\"ml-og-\(uid)\" cx=\"\(x)\" cy=\"\(y)\" r=\"0.72\" opacity=\"\(op)\"/>")
            }

            var particles: [String] = []
            particles.reserveCapacity(3)
            for p in 0..<3 {
                let offset = (phaseFrac + Double(p) / 3.0).truncatingRemainder(dividingBy: 1.0)
                let delayStr = String(format: "%.3f", -(offset * dur))
                particles.append("""
                <g class="ml-orb-arm-\(uid)" style="animation:ml-orb-\(dir)-\(uid) \(durStr)s linear \(delayStr)s infinite;">
                <g transform="translate(\(uStr) 0)">
                <g class="ml-orb-unspin-\(uid)" style="animation:ml-orb-\(invDir)-\(uid) \(durStr)s linear \(delayStr)s infinite;">
                <g transform="scale(1 \(invRatioStr))">
                <circle class="ml-op-\(uid)" cx="0" cy="0" r="1.65" style="animation:ml-orb-depth-\(dir)-\(uid) \(durStr)s linear \(delayStr)s infinite;"/>
                </g>
                </g>
                </g>
                </g>
                """)
            }

            orbitsMarkup.append("""
            <g transform="translate(32 32) rotate(\(rotStr))">
            \(ghostDots.joined())
            <g transform="scale(1 \(ratioStr))">
            \(particles.joined())
            </g>
            </g>
            """)
        }

        return "<g class=\"ml-orb-yaw-\(uid)\">\(orbitsMarkup.joined())</g>"
    }

    private static func extractBodyInnerHTML(_ html: String) -> String {
        let pattern = #"(?is)<body\b[^>]*>([\s\S]*?)</body>"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let innerRange = Range(match.range(at: 1), in: html) {
            return String(html[innerRange])
        }
        return html
    }

    private static func injectIntoOriginalHTML(originalHTML: String, css: String, bodyContent: String) -> String {
        let pattern = #"(?is)(<body\b[^>]*>)([\s\S]*?)(</body>)"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: originalHTML, range: NSRange(originalHTML.startIndex..., in: originalHTML)),
           let openRange = Range(match.range(at: 1), in: originalHTML),
           let closeRange = Range(match.range(at: 3), in: originalHTML) {
            var result = originalHTML
            result.replaceSubrange(
                openRange.lowerBound..<closeRange.upperBound,
                with: "\(originalHTML[openRange])\(bodyContent)\(originalHTML[closeRange])"
            )
            if let headClose = result.range(of: "</head>", options: .caseInsensitive) {
                result.insert(contentsOf: css, at: headClose.lowerBound)
            } else {
                result = css + result
            }
            return result
        }
        return css + bodyContent
    }
}
