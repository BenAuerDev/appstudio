import 'dart:ui';

/// Common phone logical viewport (CSS px) — iPhone 14/15 class devices.
const previewPhonePortraitWidth = 390.0;
const previewPhonePortraitHeight = 844.0;

enum PreviewDisplayMode { desktop, phone }

enum PreviewOrientation { portrait, landscape }

enum PreviewViewMode { phonePortrait, phoneLandscape, desktop }

extension PreviewViewModeX on PreviewViewMode {
  PreviewDisplayMode get displayMode => switch (this) {
    PreviewViewMode.desktop => PreviewDisplayMode.desktop,
    PreviewViewMode.phonePortrait ||
    PreviewViewMode.phoneLandscape => PreviewDisplayMode.phone,
  };

  PreviewOrientation get orientation => switch (this) {
    PreviewViewMode.phoneLandscape => PreviewOrientation.landscape,
    PreviewViewMode.desktop ||
    PreviewViewMode.phonePortrait => PreviewOrientation.portrait,
  };
}

Size previewPhoneViewport(PreviewOrientation orientation) {
  return switch (orientation) {
    PreviewOrientation.portrait => const Size(
      previewPhonePortraitWidth,
      previewPhonePortraitHeight,
    ),
    PreviewOrientation.landscape => const Size(
      previewPhonePortraitHeight,
      previewPhonePortraitWidth,
    ),
  };
}

/// What a desktop preview is created at when the pane has not been laid out
/// yet. The real size follows as soon as it has.
const previewDesktopFallbackViewport = Size(1280, 800);

/// The size the preview's browser is created at, before its surface has been
/// laid out and can report one.
///
/// A phone preview is always its viewport. A desktop one fills the pane, so
/// it takes [available] — the room the pane has for it — when that is known
/// and not degenerate.
///
/// It has to be a real size: the browser otherwise starts at 1x1, and the
/// page loads and lays itself out in that single pixel until the surface is
/// mounted — which can be after the app has already started.
Size previewInitialSurfaceSize(PreviewViewMode mode, {Size? available}) {
  if (mode.displayMode == PreviewDisplayMode.phone) {
    return previewPhoneViewport(mode.orientation);
  }
  if (available != null && available.width >= 1 && available.height >= 1) {
    return available;
  }
  return previewDesktopFallbackViewport;
}

/// Outer frame size: the viewport plus the bezel and the hardware overhang on
/// every side. The overhang is symmetric so the frame's box is the same in
/// both orientations; only the buttons on it turn with the device.
Size previewPhoneFrameSize(PreviewOrientation orientation) {
  const edge = (previewPhoneBezel + previewPhoneHardwareOverhang) * 2;
  final viewport = previewPhoneViewport(orientation);
  return Size(viewport.width + edge, viewport.height + edge);
}

/// Black glass between the screen and the metal edge.
const previewPhoneBezel = 10.0;

/// How far the side buttons stand proud of the body. The frame box includes
/// it, so the buttons are drawn inside the window's own bounds.
const previewPhoneHardwareOverhang = 3.0;

/// Screen corner radius (inner clip).
const previewPhoneCornerRadius = 36.0;

/// Outer body radius — [previewPhoneCornerRadius] + [previewPhoneBezel], so
/// the bezel is an even width around the corners.
const previewPhoneOuterCornerRadius =
    previewPhoneCornerRadius + previewPhoneBezel;
const previewPhonePreviewPadding = 16.0;
