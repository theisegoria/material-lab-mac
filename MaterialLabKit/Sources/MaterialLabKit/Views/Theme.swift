// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import SwiftUI

/// Design tokens shared by every MaterialLabKit view and both apps: an 8 pt spacing grid, corner radii, the accent
/// palette and motion. Views use these instead of literal numbers.
public enum MLTheme {
    public enum Spacing {
        /// 4 pt: icon-to-label gaps and hairline insets.
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let s: CGFloat = 12
        public static let m: CGFloat = 16
        public static let l: CGFloat = 24
        public static let xl: CGFloat = 32
        public static let xxl: CGFloat = 48
    }

    public enum Radius {
        /// Map thumbnails and small swatches.
        public static let thumbnail: CGFloat = 10
        /// Cards, previews and sheets' content panels.
        public static let card: CGFloat = 14
        /// The canvas and large previews.
        public static let canvas: CGFloat = 18
    }

    public enum Size {
        public static let mapThumbnail: CGFloat = 88
        public static let sourceThumbnail: CGFloat = 44
        public static let deriveButtonMinWidth: CGFloat = 132
        public static let numericField: CGFloat = 56
        public static let layerPreview: CGFloat = 220
        public static let layerSwatch: CGFloat = 148
        public static let modifiedDot: CGFloat = 6
    }

    /// Warm stone and terracotta: the colour of fired clay and sandstone, the materials the app is built for.
    public enum Palette {
        /// The accent tint (terracotta), tuned to keep contrast in both appearances.
        public static let accent = Color(light: Color(red: 0.70, green: 0.33, blue: 0.20),
                                         dark: Color(red: 0.91, green: 0.52, blue: 0.36))
        /// Warm sandstone, for secondary highlights (selected-but-inactive, badges).
        public static let stone = Color(light: Color(red: 0.62, green: 0.53, blue: 0.43),
                                        dark: Color(red: 0.78, green: 0.70, blue: 0.60))
        /// A quiet warm wash behind empty canvases and previews (never behind glass).
        public static let canvasWash = Color(light: Color(red: 0.95, green: 0.93, blue: 0.90),
                                             dark: Color(red: 0.13, green: 0.12, blue: 0.11))
        public static let success = Color.green
        public static let warning = Color.orange
        public static let failure = Color.red
    }

    public enum Motion {
        public static let state: Animation = .snappy(duration: 0.25)
        public static let reveal: Animation = .smooth(duration: 0.3)
        public static let quick: Animation = .easeOut(duration: 0.15)
    }
}

public extension Color {
    /// A colour with separate light and dark appearance values.
    init(light: Color, dark: Color) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil
                ? NSColor(dark) : NSColor(light)
        })
        #else
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
        #endif
    }
}

public extension View {
    /// Applies the Material Lab accent to a host's root view.
    func materialLabTint() -> some View { tint(MLTheme.Palette.accent) }
}
