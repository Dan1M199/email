 Build for perceived + real speed**

Build this SwiftUI iOS app to feel disgustingly fast. Follow Apple HIG. Respect Reduce Motion. All animations are spring-based, 0.2-0.35s max, never linear, never blocking the main thread.

Core rule — Doherty Threshold: Every tap must give visible feedback in under 400ms, ideally under 100ms. If the server hasn't replied, update the UI anyway and sync in the background.

**1. Instant feedback on every interaction**
- Pulse to confirm success: On save / like / add / copy / submit, animate scale 1.0 -> 1.15 -> 1.0 with `.spring(response: 0.35, dampingFraction: 0.6)`, swap to checkmark/green, trigger `.sensoryFeedback(.success)`. ~0.3s only.
- Optimistic updates: Toggle likes, saves, follows, cart, etc. instantly in local `@State` first. Sync with `Task` in background. Roll back silently with a subtle error only if it fails. Never wait for the network to change the UI.
- Trigger on press-down, not tap-up: iOS equivalent of pointerdown. Don't wait for finger lift. Use a custom button / `DragGesture(minimumDistance: 0)` onChanged, or UIKit `UIControl.Event.touchDown`, or `ButtonStyle` `isPressed` to start the action + feedback on down. This saves ~100ms per tap. Keep tap-up for cancel/confirm where needed.

**2. Never show a blank screen or a spinner**
- Skeleton loaders, not spinners: For any content load, show a skeleton that matches the exact final layout (same image size, same text lines) with `.redacted(reason: .placeholder)` + shimmer. Replace instantly when data arrives. No layout jump.
- Cached data first: On launch / open screen, show the last cached snapshot immediately from SwiftData / Core Data / URLCache / disk. Then refresh in background with `.task`. Show a subtle "updated" state, never a full reload flash or empty state if cache exists.
- Blur placeholders for images: Never show empty image frames. Show a tiny low-res / blurred version first, then crossfade to full-res. Use `AsyncImage` with a blurred thumbnail placeholder, or a blurhash / solid color matched to the image. Something must always be on screen.

**3. Make lists, images, and fonts fast**
- Virtualize long lists: Use `LazyVStack` / `LazyVGrid` / `List`, never `ScrollView + ForEach` rendering everything. Render only what's visible. Keep rows light, reuse cells, avoid heavy work in row `body`.
- Serve right-sized modern images: Request thumbnails at display size x screen scale only, never desktop-sized originals. Prefer HEIC / WebP / AVIF. Downsample with ImageIO to display size, cache in `NSCache` / `URLCache`. Prefetch images for the next 2-3 cells on appear.
- Preload fonts, prevent text jump: Load/register custom fonts at launch. Use a system fallback with matched metrics / `UIFontMetrics` so text doesn't shift when the font loads. No FOUT / layout shift.
- Debounce search + cancel stale requests: Debounce search input 250-300ms with Combine / `.task(id: query)` so the previous task cancels. Cancel old network requests — stale results must never overwrite newer ones.

**4. Make navigation feel instant**
- Prefetch before the tap: iOS has no hover, so prefetch on cell `onAppear`, when scrolling toward a destination, and on touch-down. Preload the detail screen's data + images before navigation starts, so the next screen is already ready.
- Expand the same element: Tapping a card must morph that *same* card into detail, not cut to a new layout. Use `matchedGeometryEffect(id:, in: namespace)` or iOS 18+ `.matchedTransitionSource()` + Navigation Transition. Keep image/title position identical during transition.
- Crossfade icons with blur: Icon changes (play/pause, heart, bookmark, search/close) use `.contentTransition(.symbolEffect(.replace))` or `.transition(.blurReplace)`, 0.2-0.3s ease-out. No hard swaps.
- Reveal with masks: Reveal images/text with a mask/clip wipe (left-to-right / bottom-to-top) via `.mask` / `.clipShape`, not a whole-view fade. Stagger list reveals by 0.05s.

**5. Stage focus + physical feel**
- Stage the focus: When a modal/menu/tooltip opens, instantly dim background `Color.black.opacity(0.4)`, scale background to 0.96 + blur 2. Disable background taps. Dismiss on tap outside / swipe down.
- Rubber-band past the edge: Keep bounce on. `ScrollView` default bounce, `UIScrollView.bounces = true`. For custom drags, allow overscroll then spring back. Never hard-clamp to 0.

**6. Animation discipline + Fitts's Law**
- Frequency of use: The more an action is used, the less it should animate. First 1-2 times: full 0.3s animation. After that: 0.1s or instant. Example: search menu animates first time, then opens instantly.
- Fitts's Law: Big, close targets are faster. Minimum 44x44pt, primary CTAs 48-56pt height, full-width at bottom in thumb zone. Use `.contentShape(Rectangle())` + padding to enlarge hit area. Don't put primary actions in far top corners.
- Hick's Law: Reduce choices. Show 3-5 primary options, group the rest, use progressive disclosure.

**Performance budgets / acceptance checklist:**
- [ ] Tap feedback <100ms, full response <400ms
- [ ] No spinners for content — skeletons only, matching layout
- [ ] App opens with cached data instantly, refreshes silently
- [ ] Lists are lazy/virtualized, 60/120fps, no jank on scroll
- [ ] Images are right-sized, blurred placeholder first, no blank frames
- [ ] Search debounced + cancellable, no stale overwrites
- [ ] Next screen prefetched on appear / touch-down
- [ ] All success actions pulse + haptic, all icon changes blur-crossfade
- [ ] Card-to-detail is a shared-element morph
- [ ] Frequent actions animate less, modals dim background instantly
- [ ] All tappable targets >=44pt, primary CTA at bottom