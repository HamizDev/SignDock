# SignDock project conventions

## Native interface

The user expects Liquid Glass to be included in every new or updated interface without requesting it again.

- Build releases with Xcode 27.2 / the iOS 27.2 SDK or a deliberately verified newer SDK. Retain the iOS 17 deployment target and availability-guard newer APIs.
- Use native SwiftUI tab/navigation bars, toolbars, menus, pickers, toggles, search and sheet presentation. Let the system render their material and safe areas.
- Use the shared `dockActionStyle`, `DockGlassGroup` and `dockSheetPresentation` helpers for content actions and sheets. Keep data, text fields and list content clear and readable; do not cover every surface in glass or duplicate the material of native bars.
- Check light and dark appearance, accessibility text sizes, Reduce Transparency, Increased Contrast, bottom safe areas and iPad layouts when changing UI. State which checks were actually performed.
- Respect accessibility system settings; retain readable native fallbacks on older systems. Do not replace system glass with a fixed blur or custom tab-bar overlay.

## Version and build

- The initial release remains `0.0.1` until the user changes its scope/version. Increment the build for a new installable package.
- Preserve `com.hamizdev.signdock` and `com.hamizdev.signdock.progress` and the approved app icon.
- Regenerate the checked-in project with `python3 scripts/generate_project.py` after adding sources or targets.
- Keep signing credentials and personal data out of fixtures, logs and the repository. Report CI and device verification separately.
