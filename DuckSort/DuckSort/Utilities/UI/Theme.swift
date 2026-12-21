//
//  Theme.swift
//  DuckSort
//
//  Single source of truth for visual tokens. Replaces the ad-hoc
//  PhotomatorTheme + dsColor hex literals with one adaptive, light/dark,
//  audit-friendly design system.
//
//  Naming: project is DuckSort. All tokens live on `Theme`. Anything
//  outside this file should reference a token, not a raw color/spacing
//  literal.
//

import SwiftUI
import AppKit

@MainActor
enum Theme {

    // MARK: - Color (adaptive, light + dark)

    @MainActor
    enum Color {

        static var background: SwiftUI.Color {
            SwiftUI.Color(nsColor: .windowBackgroundColor)
        }

        static var sidebarBackground: SwiftUI.Color {
            SwiftUI.Color(nsColor: .underPageBackgroundColor)
        }

        static var toolbarBackground: SwiftUI.Color {
            SwiftUI.Color(nsColor: .windowBackgroundColor)
        }

        static var cellBackground: SwiftUI.Color {
            SwiftUI.Color(nsColor: .controlBackgroundColor)
        }

        static var footerBackground: SwiftUI.Color {
            SwiftUI.Color(nsColor: .windowBackgroundColor)
        }

        static var separator: SwiftUI.Color {
            SwiftUI.Color(nsColor: .separatorColor)
        }

        // Settings-window surfaces (adaptive for light + dark mode).
        static var surfaceBase: SwiftUI.Color        { SwiftUI.Color(nsColor: .windowBackgroundColor) }
        static var surfaceSidebar: SwiftUI.Color     { SwiftUI.Color(nsColor: .underPageBackgroundColor) }
        static var surfaceSidebarList: SwiftUI.Color { SwiftUI.Color(nsColor: .controlBackgroundColor) }
        static var surfaceRaised: SwiftUI.Color      { SwiftUI.Color(nsColor: .controlBackgroundColor) }
        static var surfaceDivider: SwiftUI.Color     { SwiftUI.Color(nsColor: .separatorColor) }
        static var surfaceStroke: SwiftUI.Color      { SwiftUI.Color(nsColor: .gridColor) }

        // Accent — respects user-selected custom accent color highlight
        static var accent: SwiftUI.Color {
            UserPreferences.shared.customAccent.color
        }
        static var accentPressed: SwiftUI.Color {
            UserPreferences.shared.customAccent.color.opacity(0.85)
        }

        // Semantic
        static let success            = SwiftUI.Color(red: 0.196, green: 0.776, blue: 0.408) // systemGreen
        static let warning            = SwiftUI.Color(red: 1.000, green: 0.733, blue: 0.247) // systemOrange
        static let warningForeground  = SwiftUI.Color.black
        static let danger             = SwiftUI.Color(red: 1.000, green: 0.271, blue: 0.227) // #FF453A
        static let rating             = SwiftUI.Color(red: 1.000, green: 0.804, blue: 0.196) // systemYellow
        static let ratingForeground   = SwiftUI.Color.black

        // Pre-cached dynamic NSColors so grid cell body evaluations never allocate
        // new NSColor provider closures on every scroll frame.
        private static let cachedTextPrimaryHC = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua) ? .white : .black
        })
        private static let cachedTextSecondaryHC = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua) ? NSColor(white: 0.90, alpha: 1) : NSColor(white: 0.15, alpha: 1)
        })
        private static let cachedTextTertiaryHC = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua) ? NSColor(white: 0.75, alpha: 1) : NSColor(white: 0.30, alpha: 1)
        })
        private static let cachedLabelColor = SwiftUI.Color(nsColor: .labelColor)
        private static let cachedSecondaryLabelColor = SwiftUI.Color(nsColor: .secondaryLabelColor)
        private static let cachedTertiaryLabelColor = SwiftUI.Color(nsColor: .tertiaryLabelColor)

        // Text (adaptive - boosted contrast when highContrastEnabled is active)
        static var textPrimary: SwiftUI.Color {
            UserPreferences.shared.highContrastEnabled ? cachedTextPrimaryHC : cachedLabelColor
        }
        static var textSecondary: SwiftUI.Color {
            UserPreferences.shared.highContrastEnabled ? cachedTextSecondaryHC : cachedSecondaryLabelColor
        }
        static var textTertiary: SwiftUI.Color {
            UserPreferences.shared.highContrastEnabled ? cachedTextTertiaryHC : cachedTertiaryLabelColor
        }
        static let textInverse = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua) ? .white : .black
        })

        // Selection / row hover tints (over any background).
        static var rowSelectedFill: SwiftUI.Color {
            UserPreferences.shared.customAccent.color.opacity(0.18)
        }
        static let rowHoverFill      = SwiftUI.Color.primary.opacity(0.06)

        // Image-pane scrim (the photo viewer sits on a white canvas in light mode and black scrim in dark mode).
        static let scrim = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua) ? .black : .white
        })

        // Overlays (capsules behind badges, captions).
        static let overlayDim = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
                ? NSColor(white: 0.0, alpha: 0.60)
                : NSColor(white: 1.0, alpha: 0.85)
        })
        static let overlayScrim = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
                ? NSColor(white: 0.0, alpha: 0.30)
                : NSColor(white: 0.9, alpha: 0.50)
        })
        static let overlaySoft = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
                ? NSColor(white: 1.0, alpha: 0.06)
                : NSColor(white: 0.0, alpha: 0.06)
        })
        static let overlaySofter = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
            (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
                ? NSColor(white: 1.0, alpha: 0.04)
                : NSColor(white: 0.0, alpha: 0.04)
        })

        enum FileColor {
            static let raw   = SwiftUI.Color(red: 0.85, green: 0.20, blue: 0.20) // red
            static let jpeg  = SwiftUI.Color(red: 0.122, green: 0.459, blue: 0.231) // #1F753B (≥5.6:1 with white)
            static let heif  = SwiftUI.Color(red: 0.20, green: 0.35, blue: 0.85) // indigo
            static let other = SwiftUI.Color(nsColor: NSColor(name: nil) { appearance in
                (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
                    ? NSColor(white: 0.0, alpha: 0.78)
                    : NSColor(white: 0.9, alpha: 0.85)
            })
        }
    }

    // MARK: - Spacing (4pt grid)

    enum Space {
        static let s2:  CGFloat = 2
        static let s4:  CGFloat = 4
        static let s6:  CGFloat = 6
        static let s8:  CGFloat = 8
        static let s10: CGFloat = 10
        static let s12: CGFloat = 12
        static let s14: CGFloat = 14
        static let s16: CGFloat = 16
        static let s20: CGFloat = 20
        static let s24: CGFloat = 24
        static let s28: CGFloat = 28
        static let s32: CGFloat = 32
        static let s44: CGFloat = 44 // macOS title bar height, roughly
        static let s56: CGFloat = 56
        static let s64: CGFloat = 64
        static let s72: CGFloat = 72 // traffic-light gap
    }

    // MARK: - Radius

    enum Radius {
        static let s:  CGFloat = 4
        static let m:  CGFloat = 6
        static let l:  CGFloat = 8
        static let xl: CGFloat = 12
    }

    // MARK: - Typography

    enum Font {
        static let display       = SwiftUI.Font.system(size: 28, weight: .bold)
        static let title         = SwiftUI.Font.system(size: 20, weight: .semibold)
        static let headline      = SwiftUI.Font.system(size: 15, weight: .semibold)
        static let body          = SwiftUI.Font.system(size: 13, weight: .regular)
        static let bodyBold      = SwiftUI.Font.system(size: 13, weight: .semibold)
        static let callout       = SwiftUI.Font.system(size: 13, weight: .medium)
        static let subheadline   = SwiftUI.Font.system(size: 12, weight: .regular)
        static let footnote      = SwiftUI.Font.system(size: 11, weight: .regular)
        static let caption       = SwiftUI.Font.system(size: 11, weight: .medium)
        static let caption2      = SwiftUI.Font.system(size: 10, weight: .medium)
        static let badge         = SwiftUI.Font.system(size: 10, weight: .semibold)
        static let badgeTiny     = SwiftUI.Font.system(size: 10, weight: .semibold)
        static let iconBadge     = SwiftUI.Font.system(size: 12, weight: .bold)
        static let monoCaption   = SwiftUI.Font.system(size: 10, weight: .semibold, design: .monospaced)
        static let monoBody      = SwiftUI.Font.system(size: 11, weight: .regular, design: .monospaced)
        static let iconHero      = SwiftUI.Font.system(size: 32, weight: .regular)
        static let iconLarge     = SwiftUI.Font.system(size: 26, weight: .light)
    }

    // MARK: - Motion / Animation Tokens (emilkowalski/skills)

    enum Motion {
        /// Default UI spring: critically damped, no bounce
        static let snappy = SwiftUI.Animation.spring(response: 0.25, dampingFraction: 1.0)
        /// Smooth interactive spring for larger UI transitions / drawers
        static let interactive = SwiftUI.Animation.spring(response: 0.35, dampingFraction: 1.0)
        /// Quick ease-out for hover / state entry
        static let easeOutQuick = SwiftUI.Animation.easeOut(duration: 0.16)
        /// Tactile press response curve
        static let press = SwiftUI.Animation.easeOut(duration: 0.12)
    }

    // MARK: - Stroke

    enum Stroke {
        static let hairline: CGFloat = 1
        static let border:   CGFloat = 2
        static let heavy:    CGFloat = 2.5
    }
}

// MARK: - Responsive Button Style (emil-design-eng: scale 0.97 on press)

struct ResponsiveButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .animation(Theme.Motion.press, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == ResponsiveButtonStyle {
    static var responsive: ResponsiveButtonStyle { ResponsiveButtonStyle() }
    static func responsive(scale: CGFloat) -> ResponsiveButtonStyle { ResponsiveButtonStyle(scale: scale) }
}

// historical callers used `PhotomatorTheme.selectedBlue`. All call sites now
// reference Theme tokens directly. If you re-introduce an old symbol, write
// the mapping here as a one-line alias and call it out in code review.

struct LiquidGlassHighlightModifier<S: Shape>: ViewModifier {
    let isSelected: Bool
    let isHovered: Bool
    let shape: S

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        let base = Group {
            if isSelected {
                if reduceTransparency {
                    content
                        .background(Theme.Color.rowSelectedFill, in: shape)
                        .overlay(shape.stroke(contrast == .increased ? Theme.Color.accent : Theme.Color.separator, lineWidth: 1))
                } else {
                    content.glassEffect(.regular.interactive(), in: shape)
                }
            } else if isHovered {
                if reduceTransparency {
                    content
                        .background(Theme.Color.rowHoverFill, in: shape)
                        .overlay(shape.stroke(Theme.Color.separator, lineWidth: contrast == .increased ? 1 : 0.5))
                } else {
                    content.glassEffect(.regular, in: shape)
                }
            } else {
                content
            }
        }
        base
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 1.0), value: isSelected)
            .animation(reduceMotion ? nil : .spring(response: 0.15, dampingFraction: 1.0), value: isHovered)
    }
}

struct FlatRowHighlightModifier: ViewModifier {
    let isHovered: Bool
    let isSelected: Bool
    let cornerRadius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        content
            .background(
                shape.fill(isSelected ? Theme.Color.rowSelectedFill : (isHovered ? Theme.Color.rowHoverFill : Color.clear))
            )
            .overlay(
                shape.stroke(
                    isSelected && contrast == .increased ? Theme.Color.accent : Color.clear,
                    lineWidth: 1
                )
            )
            .animation(reduceMotion ? nil : Theme.Motion.easeOutQuick, value: isSelected)
            .animation(reduceMotion ? nil : Theme.Motion.easeOutQuick, value: isHovered)
            .padding(.vertical, 1)
            .contentShape(shape)
    }
}

extension View {
    @ViewBuilder
    func ifTrue<Content: View>(_ condition: Bool, @ViewBuilder transform: (Self) -> Content) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }

    func liquidGlassHighlight(
        isSelected: Bool = false,
        isHovered: Bool = false,
        shape: some Shape = Circle()
    ) -> some View {
        modifier(LiquidGlassHighlightModifier(isSelected: isSelected, isHovered: isHovered, shape: shape))
    }

    func flatRowHighlight(
        isHovered: Bool = false,
        isSelected: Bool = false,
        cornerRadius: CGFloat = Theme.Radius.m
    ) -> some View {
        modifier(FlatRowHighlightModifier(isHovered: isHovered, isSelected: isSelected, cornerRadius: cornerRadius))
    }
}

