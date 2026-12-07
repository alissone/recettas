/// Lets the note screen's toolbar act on the code editor's own selection.
class SourceEditorController {
  void Function(String left, String right)? onWrap;
  void Function(String block, int cursorAt)? onInsertBlock;
  void Function()? onFocus;

  bool get attached => onWrap != null;

  void wrap(String left, String right) => onWrap?.call(left, right);

  /// [cursorAt] -1 = after the block.
  void insertBlock(String block, {int? cursorAt}) =>
      onInsertBlock?.call(block, cursorAt ?? -1);

  void focus() => onFocus?.call();
}
