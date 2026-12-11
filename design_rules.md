 Build for perceived + real speed, premium feel, consistent spacing, and native iOS patterns

Build this SwiftUI iOS app to feel disgustingly fast and premium. Follow Apple HIG. Respect Reduce Motion. All animations are spring-based, 0.2-0.35s max, never linear, never blocking the main thread.

Core rule — Doherty Threshold: Every tap must give visible feedback in under 400ms, ideally under 100ms. If the server hasn't replied, update the UI anyway and sync in the background.

SPACING SYSTEM (applies to the whole app)
- Use ONE spacing scale only, for all gaps, padding, and margins: 4, 8, 12, 16, 24, 32. Define these as spacing tokens/constants and use them everywhere. No ad-hoc values like 18 or 27.
- Base grid is 4pt. Structural and section spacing must be multiples of 8 (8, 16, 24, 32). The 4 and 12 values are allowed ONLY for tight gaps inside a group (e.g. title + subtitle, icon + label).
- Group related things close: small gaps (4, 8, 12) inside a group; larger gaps (16, 24) between separate sections/groups.
- Max 3 spacing sizes per screen: audit each screen and consolidate to 3 or fewer.
- Pad big text more: scale padding with text size — headings/titles get more breathing room than body/small text (e.g. larger headings 16/24, body 8/12).

1. INSTANT FEEDBACK ON EVERY INTERACTION
- Pulse to confirm success: On save / like / add / copy / submit, animate scale 1.0 -> 1.15 -> 1.0 with .spring(response: 0.35, dampingFraction: 0.6), swap to checkmark/green, trigger .sensoryFeedback(.success). ~0.3s only. Don't pulse on failure.
- Optimistic updates: Toggle likes, saves, follows, cart, etc. instantly in local @State first. Sync with Task in background. Roll back silently with a subtle error only if it fails. Never wait for the network to change the UI.
- Trigger on press-down, not tap-up: start the action + feedback on down (custom button / DragGesture(minimumDistance: 0) onChanged, UIKit UIControl.Event.touchDown, or ButtonStyle isPressed). This saves ~100ms per tap. Keep tap-up for cancel/confirm where needed.

2. NEVER SHOW A BLANK SCREEN OR A SPINNER
- Skeleton loaders, not spinners: For any content load, show a skeleton matching the exact final layout (same image size, same text lines) with .redacted(reason: .placeholder) + shimmer. Replace instantly when data arrives. No layout jump.
- Cached data first: On launch / open screen, show the last cached snapshot immediately from SwiftData / Core Data / URLCache / disk. Then refresh in background with .task. Show a subtle 'updated' state, never a full reload flash or empty state if cache exists.
- Blur placeholders for images: Never show empty image frames. Show a tiny low-res / blurred version first, then crossfade to full-res. Use AsyncImage with a blurred thumbnail placeholder, or a blurhash / solid color matched to the image.

3. MAKE LISTS, IMAGES, AND FONTS FAST
- Virtualize long lists: Use LazyVStack / LazyVGrid / List, never ScrollView + ForEach rendering everything. Render only what's visible. Keep rows light, reuse cells, avoid heavy work in row body.
- Serve right-sized modern images: Request thumbnails at display size x screen scale only, never desktop-sized originals. Prefer HEIC / WebP / AVIF. Downsample with ImageIO to display size, cache in NSCache / URLCache. Prefetch images for the next 2-3 cells on appear.
- Preload fonts, prevent text jump: Load/register custom fonts at launch. Use a system fallback with matched metrics / UIFontMetrics so text doesn't shift when the font loads. No FOUT / layout shift.
- Debounce search + cancel stale requests: Debounce search input 250-300ms with Combine / .task(id: query) so the previous task cancels. Cancel old network requests — stale results must never overwrite newer ones.

4. MAKE NAVIGATION FEEL INSTANT
- Prefetch before the tap: Prefetch on cell onAppear, when scrolling toward a destination, and on touch-down. Preload the detail screen's data + images before navigation starts.
- Expand the same element: Tapping a card must morph that same card into detail, not cut to a new layout. Use matchedGeometryEffect(id:, in: namespace) or iOS 18+ .matchedTransitionSource() + Navigation Transition. Keep image/title position identical during transition.
- Crossfade icons with blur: Icon changes (play/pause, heart, bookmark, search/close) use .contentTransition(.symbolEffect(.replace)) or .transition(.blurReplace), 0.2-0.3s ease-out. No hard swaps.
- Reveal with masks: Reveal images/text with a mask/clip wipe (left-to-right / bottom-to-top) via .mask / .clipShape, not a whole-view fade. Stagger list reveals by 0.05s.

5. STAGE FOCUS + PHYSICAL FEEL
- Stage the focus: When a modal/menu/tooltip opens, instantly dim background Color.black.opacity(0.4), scale background to 0.96 + blur 2. Disable background taps. Dismiss on tap outside / swipe down. For sheets, use .presentationBackground(.ultraThinMaterial).
- Rubber-band past the edge: Keep bounce on. ScrollView default bounce, UIScrollView.bounces = true. For custom drags, allow overscroll then spring back. Never hard-clamp to 0.

6. ANIMATION DISCIPLINE + FITTS'S LAW + HICK'S LAW
- Frequency of use: The more an action is used, the less it should animate. First 1-2 times: full 0.3s animation. After that: 0.1s or instant. Also respect @Environment(\.accessibilityReduceMotion).
- Fitts's Law: Big, close targets are faster. Minimum 44x44pt, primary CTAs 48-56pt height, full-width at bottom in thumb zone. Use .contentShape(Rectangle()) + padding to enlarge hit area. Don't put primary actions in far top corners. Keep related actions next to their content.
- Hick's Law: Reduce choices. Show 3-5 primary options, group the rest, use progressive disclosure.

7. NATIVE iOS PATTERNS — DO NOT LOOK VIBE-CODED
Use native iOS components, not custom recreations. Custom versions are the tell.
- Tab bar: Use the native TabView tab bar. Do not design a custom navbar / bottom bar.
- Back button: Use native NavigationStack navigation. Keep the native back button and edge-swipe to go back. Do not disable the interactive pop gesture or replace it with a custom back control.
- Sheets, not popups: Do not use custom popup / centered alert-style overlays for content. Use a native .sheet that slides up from the bottom, with .presentationDetents as needed.
- Menus, not dropdowns: Do not build cheap custom dropdowns. Use SwiftUI Menu anchored to the button it pops from.
- Grouped lists, not card stacks: Merge loose cards into a grouped list. Use List with .listStyle(.insetGrouped) and Sections, so settings / lists are compact and grouped.
- SF Symbols, not emojis: Swap emojis and custom icons for SF Symbols. Use Image(systemName:) with consistent weight, size, and rendering mode throughout. No emoji as UI icons.

PERFORMANCE BUDGETS / ACCEPTANCE CHECKLIST:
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
- [ ] No spacing value outside 4, 8, 12, 16, 24, 32 anywhere; no screen uses more than 3 spacing sizes
- [ ] Related elements visibly grouped with small gaps, sections separated with larger gaps; structural spacing is a multiple of 8, with 4/12 only inside groups
- [ ] Larger text has visibly more padding than smaller text
- [ ] Native TabView, native NavigationStack back + edge swipe — no custom navbar or back control
- [ ] Content uses native sheets, not custom popups
- [ ] Menus use SwiftUI Menu, not custom dropdowns
- [ ] Lists use grouped List style with Sections, not loose card stacks
- [ ] All icons are SF Symbols, no emoji icons