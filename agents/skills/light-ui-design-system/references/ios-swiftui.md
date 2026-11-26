# SwiftUI mapping of the house design system

Native iOS companions use **system components first** (they already embody HIG), styled to match the web app's
light, calm language. Proven in RoadTrip Copilot `ios/` (SwiftUI, iOS 17, Observation, XcodeGen, a pure-Swift
`<App>Kit` package for models/API so it can be unit-tested and even built on Linux).

| Web primitive | SwiftUI |
|---|---|
| Page `bg-canvas` white | `Color(.systemBackground)`; force light: `.preferredColorScheme(.light)` on the root |
| `PageHeader` large title collapsing into nav bar | `NavigationStack` + `.navigationTitle(...)` (+ `.navigationBarTitleDisplayMode(.large)`) |
| `BottomTabBar` | `TabView` with SF Symbols (`Label("Plan", systemImage: "map")`); max 5 tabs |
| `Card` (white, 20 pt, soft shadow, no border) | `objectCard()` modifier (below) - only for real objects |
| `CollapsibleSection` (unboxed) | `Section` in a plain `List`/`LazyVStack` or `DisclosureGroup`; never wrap a whole section in a card |
| `Tile` (grey, no shadow) | `.background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))` |
| `ListSection` / `ListRow` | `List` + `.listStyle(.insetGrouped)`; `LabeledContent`; `NavigationLink` rows |
| `Sheet` | `.sheet` + `.presentationDetents([.medium, .large])` + `.presentationDragIndicator(.visible)`; actions in a bottom `safeAreaInset` or toolbar |
| `SegmentedControl` | `Picker(...).pickerStyle(.segmented)` |
| `Switch` | `Toggle` (green by default) |
| `Badge` / status pill | `Label(...).font(.caption.weight(.semibold))` + `.background(color.opacity(0.15), in: Capsule())` |
| `EmptyState` | `ContentUnavailableView(title, systemImage:, description:)` + one action |
| `Skeleton` | `.redacted(reason: .placeholder)` on a placeholder layout |
| `Toaster` | A single `BannerView` host (`AppModel.banner`) applied to the root *and* every sheet root; announced via VoiceOver |
| `RetryButton` with countdown | `LoadErrorRow` - server's sentence + Retry disabled until `retryAfter` passes; hidden when retry can't help |
| `.pressable` | Default `Button` styles; `.buttonStyle(.borderedProminent)` for the one primary action, `.bordered` / `.plain` for the rest, `.controlSize(.large)` in sheets |
| Haptics | `.sensoryFeedback(.success, trigger:)`, `.impact` on reorder |
| Motion presets | `.animation(.snappy)`, `.smooth`, `.spring(duration: 0.35, bounce: 0)`; `.contentTransition(.numericText())`; `.symbolEffect` sparingly |
| `lucide-react` icons | SF Symbols only |
| Accent `brand-600` | `AccentColor` asset = #0071E3 |
| Dynamic Type scale | `.font(.largeTitle/.title2/.headline/.subheadline/.footnote/.caption)` - never fixed point sizes |

```swift
extension View {
    /// The web `Card`: white, 20 pt continuous corners, the two-layer `shadow-card`, no border.
    func objectCard(padding: CGFloat = 16) -> some View {
        let ink = Color(red: 16 / 255, green: 24 / 255, blue: 40 / 255)
        return self
            .padding(padding)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: ink.opacity(0.04), radius: 1, y: 1)
            .shadow(color: ink.opacity(0.08), radius: 9, y: 4)
    }
}
```

## Native-app conventions

- `@Observable` stores per feature (`TripStore`, `ChatStore`...) owned by an `AppModel`; views stay thin.
- Async actions run through an `AsyncButton` (main-actor isolated, shows progress, ignores repeat taps).
- Decoding is lenient (`lossyArray`, defaults) so a new backend field or enum value never breaks the app.
- Same API, same error contract (`detail` / `code` / `retryAfter`) and same preview -> apply flow as the web app;
  realtime events invalidate stores exactly like web query invalidations.
- Deep links (`app://open/<tab>`) and App Intents/Share extension feed the same chat/command endpoints.
- Tokens in the Keychain; cookie sessions are web-only.
