import 'package:flutter/foundation.dart';

/// Whether the root shell's floating dock is currently hidden by
/// [DockAutoHide] (scrolled away). Pages embedded in the shell listen to this
/// to collapse their bottom clearance so pinned bars sink to the bottom edge.
///
/// The root shell keeps this in sync with its `DockAutoHide` controller; when
/// no shell is mounted (pushed routes, tests) it stays `false`.
final ValueNotifier<bool> shellDockHidden = ValueNotifier<bool>(false);
