import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:neurodesk/core/i18n.dart';
import 'package:neurodesk/features/remote_desktop/domain/remote_event.dart';
import 'package:neurodesk/features/remote_desktop/presentation/controllers/remote_desktop_controller.dart';

/// What an edit of the phone's text field means on the PC: so many Backspaces, then this text.
({int backspaces, String insert}) textEdit(String before, String after) {
  final a = before.characters.toList(), b = after.characters.toList();
  var same = 0;
  while (same < a.length && same < b.length && a[same] == b[same]) {
    same++;
  }
  return (backspaces: a.length - same, insert: b.sublist(same).join());
}

const maxTextPerEvent = 1000;

List<String> chunkText(String text) {
  final runes = text.runes.toList();
  return [
    for (var i = 0; i < runes.length; i += maxTextPerEvent)
      String.fromCharCodes(runes.sublist(i, i + maxTextPerEvent > runes.length ? runes.length : i + maxTextPerEvent)),
  ];
}

/// The phone's keyboard for the PC: what is typed is sent as it is typed (any language), above it the keys a phone lacks.
/// A modifier tap applies to the next key; a long press holds it down on the PC until it is tapped again.
class RemoteKeyboard extends ConsumerStatefulWidget {
  const RemoteKeyboard({super.key, required this.deviceId, required this.onClose});
  final int deviceId;
  final VoidCallback onClose;

  @override
  ConsumerState<RemoteKeyboard> createState() => _RemoteKeyboardState();
}

class _RemoteKeyboardState extends ConsumerState<RemoteKeyboard> {
  // a space that is always there: without a character before the caret the phone never reports a Backspace
  static const _anchor = ' ';
  final _field = TextEditingController.fromValue(const TextEditingValue(text: _anchor, selection: TextSelection.collapsed(offset: 1)));
  final _focus = FocusNode();
  String _sent = _anchor;
  final _armed = <String>{}, _held = <String>{};
  String _row = 'keys';

  late final RemoteDesktopController _controller = ref.read(remoteDesktopProvider(widget.deviceId).notifier);

  static const _modifiers = [('Ctrl', 'ctrl'), ('Alt', 'alt'), ('Shift', 'shift'), ('Win', 'win')];
  static const _keys = [
    ('Esc', 'escape'), ('Tab', 'tab'), ('Enter', 'enter'), ('⌫', 'backspace'), ('Del', 'delete'), ('←', 'left'), ('↑', 'up'), ('↓', 'down'), ('→', 'right'),
    ('Home', 'home'), ('End', 'end'), ('PgUp', 'pageup'), ('PgDn', 'pagedown'), ('Ins', 'insert'), ('Space', 'space'), ('PrtSc', 'printscreen'),
  ];
  static const shortcuts = [
    ('Copy', ['ctrl', 'c']), ('Paste', ['ctrl', 'v']), ('Cut', ['ctrl', 'x']), ('Undo', ['ctrl', 'z']), ('Redo', ['ctrl', 'y']),
    ('Select all', ['ctrl', 'a']), ('Save', ['ctrl', 's']), ('Find', ['ctrl', 'f']), ('Alt+Tab', ['alt', 'tab']),
    ('Task Manager', ['ctrl', 'shift', 'escape']), ('Show desktop', ['win', 'd']), ('Start', ['win']), ('Task view', ['win', 'tab']),
    ('Explorer', ['win', 'e']), ('Run', ['win', 'r']), ('Close app', ['alt', 'f4']),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void deactivate() {
    for (final k in _held) {
      _controller.input(RemoteEvent(RemoteEvent.keyUp, {'key': k}));
    }
    _held.clear();
    super.deactivate();
  }

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _reset() {
    _sent = _anchor;
    _field.value = const TextEditingValue(text: _anchor, selection: TextSelection.collapsed(offset: 1));
  }

  void _changed(String now) {
    final edit = textEdit(_sent, now);
    _sent = now;
    for (var i = 0; i < edit.backspaces; i++) {
      _press('backspace');
    }
    if (edit.insert.isNotEmpty) {
      if (_armed.isNotEmpty || _held.isNotEmpty) {
        final first = edit.insert.characters.first;
        if (edit.insert.characters.length == 1 && first.trim().isNotEmpty) {
          _press(first.toLowerCase());
          _reset();
          return;
        }
      }
      for (final part in chunkText(edit.insert)) {
        _controller.input(RemoteEvent.text(part));
      }
    }
    // emptied, or long enough: start again (never in the middle of a word the keyboard is still composing)
    if (now.isEmpty || (now.length > 300 && _field.value.composing.isCollapsed)) _reset();
  }

  void _press(String key) {
    if (_armed.isEmpty) {
      _controller.input(RemoteEvent.key(key)); // held keys are already down on the PC
      return;
    }
    _controller.input(RemoteEvent.shortcut([..._armed, key]));
    setState(_armed.clear);
  }

  void _submit() {
    _press('enter');
    _reset();
    _focus.requestFocus();
  }

  void _modifier(String key) {
    setState(() {
      if (_held.remove(key)) {
        _controller.input(RemoteEvent(RemoteEvent.keyUp, {'key': key}));
      } else if (!_armed.remove(key)) {
        _armed.add(key);
      }
    });
  }

  void _holdModifier(String key) {
    if (_held.contains(key)) return;
    setState(() {
      _armed.remove(key);
      _held.add(key);
    });
    _controller.input(RemoteEvent(RemoteEvent.keyDown, {'key': key}));
  }

  Widget _cap(String label, VoidCallback onTap, {Key? key, VoidCallback? onLong, bool on = false}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: Material(
          key: key,
          color: on ? const Color(0xFF2563EB) : const Color(0xFF374151),
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            onLongPress: onLong,
            child: Container(
              constraints: const BoxConstraints(minWidth: 40, minHeight: 38),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      );

  Widget _scroller(List<Widget> children, {Key? key}) => SizedBox(
        height: 44,
        child: SingleChildScrollView(key: key, scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(vertical: 3), child: Row(children: children)),
      );

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr, // a keyboard's keys keep their places in every language
      child: Container(
        key: const ValueKey('rd_keyboard'),
        color: const Color(0xFF111827),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _scroller([
            for (final m in _modifiers)
              _cap(m.$1, () => _modifier(m.$2), key: ValueKey('rd_mod_${m.$2}'), onLong: () => _holdModifier(m.$2), on: _armed.contains(m.$2) || _held.contains(m.$2)),
            const SizedBox(width: 10),
            for (final tab in const [('keys', 'Keys'), ('fn', 'F1–F12'), ('shortcuts', 'Shortcuts')])
              _cap(tr(tab.$2), () => setState(() => _row = tab.$1), key: ValueKey('rd_row_${tab.$1}'), on: _row == tab.$1),
          ]),
          _scroller(key: ValueKey('rd_keys_$_row'), [
            if (_row == 'keys')
              for (final k in _keys) _cap(k.$1, () => _press(k.$2), key: ValueKey('rd_key_${k.$2}')),
            if (_row == 'fn')
              for (var i = 1; i <= 12; i++) _cap('F$i', () => _press('f$i'), key: ValueKey('rd_key_f$i')),
            if (_row == 'shortcuts')
              for (final s in shortcuts) _cap(tr(s.$1), () => _controller.input(RemoteEvent.shortcut(s.$2)), key: ValueKey('rd_shortcut_${s.$2.join('+')}')),
          ]),
          Row(children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 2, 0, 6),
                child: TextField(
                  key: const ValueKey('rd_text'),
                  controller: _field,
                  focusNode: _focus,
                  onChanged: _changed,
                  onEditingComplete: _submit, // replaces the default, which would put the keyboard away
                  textInputAction: TextInputAction.send,
                  autocorrect: false,
                  enableSuggestions: false, // also keeps passwords typed here out of the keyboard's dictionary
                  enableInteractiveSelection: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  style: const TextStyle(color: Colors.white),
                  cursorColor: Colors.white,
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: const Color(0xFF1F2937),
                    labelText: tr('Typing goes straight to the PC'),
                    labelStyle: const TextStyle(color: Colors.white60, fontSize: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                  ),
                ),
              ),
            ),
            IconButton(key: const ValueKey('rd_keyboard_close'), tooltip: tr('Close'), onPressed: widget.onClose, icon: const Icon(Icons.keyboard_hide_rounded, color: Colors.white)),
          ]),
        ]),
      ),
    );
  }
}
