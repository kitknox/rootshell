import RootshellEffects

extension AppIconManager.AppIconVariant {
    /// This icon as the object that bounces during a restore and in Settings.
    var restoreIcon: SessionRestoreIcon {
        switch self {
        case .defaultIcon: .blue
        case .black: .black
        case .crt: .crt
        case .noBorder: .blueNoBorder
        case .underscore: .underscore
        case .sixColors: .sixColors
        case .sixColorsDark: .sixColorsDark
        case .original: .original
        case .radicalSolarizedDark: .radical(background: 0x002B36, zone: 0x14404C, bar: 0x586E75, prompt: 0xB58900)
        case .radicalSolarizedLight: .radical(background: 0xFDF6E3, zone: 0xFFFFEC, bar: 0x93A1A1, prompt: 0xCB4B16)
        case .radicalDracula: .radical(background: 0x282A36, zone: 0x3B3E50, bar: 0x6272A4, prompt: 0xBD93F9)
        case .radicalNord: .radical(background: 0x2E3440, zone: 0x424959, bar: 0x7793A8, prompt: 0x88C0D0)
        case .radicalGruvboxDark: .radical(background: 0x282828, zone: 0x3F3B39, bar: 0x7C6F64, prompt: 0xFABD2F)
        case .radicalTokyoNight: .radical(background: 0x1A1B26, zone: 0x292E42, bar: 0x414868, prompt: 0xBB9AF7)
        case .radicalCatppuccin: .radical(background: 0x1E1E2E, zone: 0x313244, bar: 0x7F849C, prompt: 0xFAB387)
        case .radicalBases: .radical(background: 0x141210, zone: 0x272521, bar: 0x5A544A, prompt: 0x48A068)
        case .radicalMonoLight: .radical(background: 0xF5F1EA, zone: 0xFFFFF2, bar: 0x85807A, prompt: 0x1A1A1A)
        case .radicalMonokai: .radical(background: 0x272822, zone: 0x3D3C31, bar: 0x75715E, prompt: 0xA6E22E)
        case .radicalMonoDark: .radical(background: 0x0E0E0E, zone: 0x202020, bar: 0x3A3A3A, prompt: 0xE8E6E0)
        case .radicalRosePine: .radical(background: 0x232136, zone: 0x37354C, bar: 0x6E6A86, prompt: 0xEA9A97)
        }
    }
}
