# Mail app: standing instructions

- The build spec is `Design/SPEC.md`. Read Part 0 before any work, and the matching section before each task.
- Visual references: `Design/screens/*.png` (day and night for every screen). Match them. If the spec and a screenshot disagree, the spec wins.
- Exact values not in the spec: `Design/design-reference/*.html` (read-only source of the mockups; Inbox.html also contains the filter tray, account switcher and avatar menu).
- All colors, fonts, radii and spacing come from the `DS` design-system enums. No hex values, font names or magic numbers in view code.
- Flat design: no shadows. Everything rounded with `.continuous` corners or `Capsule()`.
- Respect safe areas; never draw a fake status bar.
- Build in the milestone order in SPEC.md Part D. Stop at the end of each milestone and summarize what to check on device.
- Never put the Anthropic API key or provider OAuth secrets in the app. AI calls go through the backend (SPEC.md A3).
- If something isn't specified, follow Apple's HIG and leave `// TODO(spec): …` rather than inventing visuals.
