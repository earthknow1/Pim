import AppKit
import SwiftUI

struct PimWordmark: View {
  @Environment(\.colorScheme) private var scheme

  // The rounded stems of i and m end half a stroke below y=44 in the 58-unit viewBox.
  private nonisolated static let baselineRatio: CGFloat = (44 + 10.5 / 2) / 58

  private static let image: NSImage = {
    let svg = """
      <svg xmlns="http://www.w3.org/2000/svg" width="112" height="58" viewBox="0 0 112 58">
        <g id="type-wink" transform="translate(1.5 0)">
          <path transform="translate(2 6) scale(.565) rotate(-9 35 41)" fill-rule="evenodd"
            d="M1 70V31C1 10 15 0 36 0C57 0 71 12 71 32C71 52 54 67 24 61V70A11.5 11.5 0 0 1 1 70ZM20 25V34A4.7 4.7 0 0 0 29.4 34V25A4.7 4.7 0 0 0 20 25ZM40 26L50 21Q55 19 56 24Q56 26 53 27L46 30L53 33Q57 35 55 38Q54 41 50 39L40 34Q35 30 40 26Z"/>
          <circle cx="49" cy="11" r="6"/>
          <path fill="none" stroke="black" stroke-linecap="round" stroke-width="10.5"
            d="M50 25L52 44M66 25L68 44M67 33C66 19 83 19 84 31L85 44M84 33C83 19 100 19 101 31L103 44"/>
        </g>
      </svg>
      """
    return NSImage(data: Data(svg.utf8))!
  }()

  var body: some View {
    Image(nsImage: Self.image).renderingMode(.template).resizable().scaledToFit()
      .foregroundStyle(scheme == .dark ? SettingsStyle.blush : SettingsStyle.cherry)
      .alignmentGuide(.lastTextBaseline) { $0.height * Self.baselineRatio }
      .accessibilityHidden(true)
  }
}
