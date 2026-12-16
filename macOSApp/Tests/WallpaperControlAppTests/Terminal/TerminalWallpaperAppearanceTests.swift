import Testing
@testable import WallpaperControlApp

@Test func terminalWallpaperLightBackingIsLocallyReduced() {
    let original = AdaptiveGlassAppearance.safeFallback
    let adjusted = terminalWallpaperPopupAppearance(from: original)

    #expect(adjusted.centerProtectionOverlayOpacity == 0.22)
    #expect(adjusted.centerTextTone == original.centerTextTone)
    #expect(adjusted.topProtectionOverlayOpacity == original.topProtectionOverlayOpacity)
    #expect(adjusted.bottomProtectionOverlayOpacity == original.bottomProtectionOverlayOpacity)
    #expect(original.centerProtectionOverlayOpacity == AdaptiveContrastPolicy.maximumProtection)
}

@Test func terminalWallpaperDarkBackingKeepsSharedAppearance() {
    let original = AdaptiveGlassAppearance.emptyState
    #expect(terminalWallpaperPopupAppearance(from: original) == original)
}

@Test func terminalWallpaperDoesNotBrightenAlreadySubtleBacking() {
    let original = AdaptiveContrastPolicy.appearance(for: .uniform(0.9))
    #expect(original.textTone == .dark)
    #expect(original.centerProtectionOverlayOpacity < 0.22)
    #expect(terminalWallpaperPopupAppearance(from: original) == original)
}
