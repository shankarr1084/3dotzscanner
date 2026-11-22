import 'package:material_ui/material_ui.dart';

/// Global rect of the widget behind [context], used to anchor the iOS share
/// sheet. iPad shows the sheet as a popover and needs an anchor or the share
/// call fails; iPhone and Android ignore it. Falls back to a small rect at
/// the screen centre.
Rect shareOriginOf(BuildContext context) {
  final box = context.findRenderObject();
  if (box is RenderBox && box.hasSize && box.attached) {
    return box.localToGlobal(Offset.zero) & box.size;
  }
  final size = MediaQuery.sizeOf(context);
  return Rect.fromCenter(center: size.center(Offset.zero), width: 1, height: 1);
}
