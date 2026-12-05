import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../state/app_state.dart';
import '../theme.dart';

export 'smooth_scroll.dart';

class PanelCard extends StatelessWidget {
  final Widget child;
  final String? title;
  final Widget? trailing;
  final Widget? footer;
  final EdgeInsets padding;
  /// When true, fills parent height (use inside equal-height stretched rows).
  final bool expand;
  const PanelCard({
    super.key,
    required this.child,
    this.title,
    this.trailing,
    this.footer,
    this.padding = const EdgeInsets.all(18),
    this.expand = false,
  });

  @override
  Widget build(BuildContext context) {
    // No LayoutBuilder here. These cards sit inside IntrinsicHeight rows, and
    // LayoutBuilder cannot answer an intrinsic-height query: in debug it throws,
    // in a release build it silently reports 0, which collapsed every panel on
    // the Servers screen to nothing. Equal heights come from the parent
    // (IntrinsicHeight + CrossAxisAlignment.stretch); `expand` only tells the
    // inner column to fill the height it is given.
    return Container(
      decoration: BoxDecoration(
        color: BeacleColors.card,
        borderRadius: BorderRadius.circular(BeacleRadius.card),
        border: Border.all(color: BeacleColors.cardBorder),
      ),
      padding: padding,
      alignment: Alignment.topLeft,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          if (title != null) ...[
            Row(children: [
              Expanded(
                child: Text(title!,
                    style: TextStyle(
                        fontSize: 11, fontWeight: FontWeight.w600, color: BeacleColors.textDim, letterSpacing: 0.9)),
              ),
              if (trailing != null) trailing!,
            ]),
            const SizedBox(height: 14),
          ],
          child,
          if (footer != null) ...[
            if (expand) const Spacer(),
            footer!,
          ],
        ],
      ),
    );
  }
}

/// Glass-style elevated card (Linear / Vercel aesthetic).
class GlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  final double? width;
  final BorderRadius? borderRadius;
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.width,
    this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: BeacleColors.glass,
        borderRadius: borderRadius ?? BorderRadius.circular(BeacleRadius.dialog),
        border: Border.all(color: BeacleColors.border.withValues(alpha: 0.8)),
        boxShadow: [
          BoxShadow(color: BeacleColors.glow.withValues(alpha: 0.03), blurRadius: 24, offset: const Offset(0, 8)),
        ],
      ),
      padding: padding,
      child: child,
    );
  }
}

class StatusDot extends StatelessWidget {
  final String status;
  final double size;
  const StatusDot(this.status, {super.key, this.size = 9});

  @override
  Widget build(BuildContext context) {
    final color = BeacleColors.statusColor(status);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        boxShadow: [BoxShadow(color: color.withValues(alpha: 0.5), blurRadius: 6)],
      ),
    );
  }
}

class MetricBar extends StatelessWidget {
  final String label;
  final double percent; // 0..100
  final String? detail;
  /// A line under the bar, in the warning colour.
  final String? note;
  const MetricBar({super.key, required this.label, required this.percent, this.detail, this.note});

  Color get _color {
    if (percent >= 90) return BeacleColors.err;
    if (percent >= 75) return BeacleColors.warn;
    return BeacleColors.textDim;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(label, style: TextStyle(fontSize: 12, color: BeacleColors.textDim)),
            const Spacer(),
            Text(detail ?? '${percent.toStringAsFixed(0)}%', style: const TextStyle(fontSize: 12)),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: (percent / 100).clamp(0.0, 1.0),
            minHeight: 5,
            backgroundColor: BeacleColors.surfaceHi,
            valueColor: AlwaysStoppedAnimation(_color),
          ),
        ),
        if (note != null) ...[
          const SizedBox(height: 3),
          Text(note!, style: TextStyle(fontSize: 11, color: BeacleColors.warn)),
        ],
      ],
    );
  }
}

/// Row that gets the standard white-grey hover highlight.
class HoverRow extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final bool selected;
  const HoverRow({super.key, required this.child, this.onTap, this.selected = false});

  @override
  State<HoverRow> createState() => _HoverRowState();
}

class _HoverRowState extends State<HoverRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: Duration(milliseconds: context.watch<AppState>().animationsEnabled ? 100 : 0),
          decoration: BoxDecoration(
            color: widget.selected
                ? BeacleColors.surfaceHi
                : _hover
                    ? BeacleColors.hover
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

class SmallButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final Color? color;
  const SmallButton(this.label, {super.key, this.icon, this.onPressed, this.color});

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: icon != null ? Icon(icon, size: 14, color: color ?? BeacleColors.text) : const SizedBox.shrink(),
      label: Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: color ?? BeacleColors.text)),
      style: OutlinedButton.styleFrom(
        side: BorderSide(color: BeacleColors.borderGlow),
        backgroundColor: BeacleColors.surfaceHi,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BeacleRadius.control)),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

/// One tab in a row of tabs. Its width never changes: the label is laid out
/// as wide as it is in bold even when not selected, and the count sits in a
/// box made for three digits, so neither picking a tab nor a count ticking
/// over shoves the tabs beside it along.
class TabChip extends StatelessWidget {
  final String label;
  final int? count;
  final bool selected;
  final VoidCallback onTap;
  const TabChip({super.key, required this.label, this.count, required this.selected, required this.onTap});

  static TextStyle get _countStyle => TextStyle(
    fontSize: 11,
    color: BeacleColors.textDim,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 12,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
      color: selected ? BeacleColors.text : BeacleColors.textDim,
    );
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? BeacleColors.glassHi : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? BeacleColors.borderGlow : BeacleColors.border),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Stack(alignment: Alignment.center, children: [
              ExcludeSemantics(
                child: Opacity(opacity: 0, child: Text(label, style: style.copyWith(fontWeight: FontWeight.w600))),
              ),
              Text(label, style: style),
            ]),
            if (count != null) ...[
              const SizedBox(width: 6),
              Stack(alignment: Alignment.center, children: [
                ExcludeSemantics(child: Opacity(opacity: 0, child: Text('888', style: _countStyle))),
                Text('$count', style: _countStyle),
              ]),
            ],
          ]),
        ),
      ),
    );
  }
}

class CopyField extends StatelessWidget {
  final String value;
  const CopyField(this.value, {super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: BeacleColors.bg,
        borderRadius: BorderRadius.circular(BeacleRadius.control),
        border: Border.all(color: BeacleColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: SelectableText(value,
                style: TextStyle(fontFamily: 'Consolas', fontSize: 12, color: BeacleColors.ok)),
          ),
          IconButton(
            icon: Icon(Icons.copy, size: 14, color: BeacleColors.textDim),
            tooltip: context.l.t('copy'),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: value));
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text(context.l.t('cmCopiedClipboard')),
                duration: Duration(seconds: 1),
                width: 220,
                behavior: SnackBarBehavior.floating,
              ));
            },
          ),
        ],
      ),
    );
  }
}

/// Install command with the join token masked. The copy button still puts
/// the real command on the clipboard — the token is a secret key.
class SecretCopyField extends StatelessWidget {
  final String value;
  const SecretCopyField(this.value, {super.key});

  String get masked {
    final i = value.indexOf('bcwg1.');
    if (i < 0) return value;
    return '${value.substring(0, i)}bcwg1.${'•' * 12}';
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: BeacleColors.bg,
            borderRadius: BorderRadius.circular(BeacleRadius.control),
            border: Border.all(color: BeacleColors.border),
          ),
          child: Row(
            children: [
              Expanded(
                child: SelectableText(masked,
                    style: TextStyle(fontFamily: 'Consolas', fontSize: 12, color: BeacleColors.ok)),
              ),
              IconButton(
                icon: Icon(Icons.copy, size: 14, color: BeacleColors.textDim),
                tooltip: context.l.t('copyFullCommand'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: value));
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(context.l.t('copied')),
                    duration: const Duration(seconds: 1),
                    width: 220,
                    behavior: SnackBarBehavior.floating,
                  ));
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Text(context.l.t('wgContainsSecret'),
            style: TextStyle(fontSize: 11, color: BeacleColors.warn, height: 1.35)),
      ],
    );
  }
}

/// Monospace log viewer with copy-to-clipboard and reload.
Future<void> showLogsDialog(BuildContext context, String title, Future<String> Function() loader) async {
  await showDialog(
    context: context,
    builder: (ctx) => _LogsDialog(title: title, loader: loader),
  );
}

class _LogsDialog extends StatefulWidget {
  final String title;
  final Future<String> Function() loader;
  const _LogsDialog({required this.title, required this.loader});

  @override
  State<_LogsDialog> createState() => _LogsDialogState();
}

class _LogsDialogState extends State<_LogsDialog> {
  final _scroll = ScrollController();

  String _text = '';
  String? _error;
  bool _loading = true;
  bool _follow = true;
  Timer? _auto;

  /// Auto-refresh cadence. Fast enough that a script's output feels live,
  /// slow enough not to hammer the agent over a relayed link.
  static const _interval = Duration(seconds: 2);

  @override
  void initState() {
    super.initState();
    _load();
    _auto = Timer.periodic(_interval, (_) => _load(silent: true));
  }

  @override
  void dispose() {
    _auto?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = true);
    try {
      final text = await widget.loader();
      if (!mounted) return;
      final changed = text != _text;
      setState(() {
        _text = text;
        _error = null;
        _loading = false;
      });
      if (changed && _follow) _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// Jumps after the frame that lays the new text out — before it, the extent
  /// is still the old one and the view lands short of the end.
  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final lines = _text.isEmpty ? 0 : '\n'.allMatches(_text).length + 1;

    // Sized against the window rather than the content: the viewer used to
    // take whatever space the last refresh needed, so it moved under the
    // cursor every time the output changed. Dialog also subtracts its own
    // inset padding, so ask for a share of what is actually available.
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 120).clamp(480.0, 1100.0);
    final height = (screen.height - 120).clamp(360.0, 720.0);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints.tight(Size(width, height)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text(widget.title,
                      style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.only(right: 10),
                    child: SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
                Text(context.l.f('fsLines', {'n': lines}), style: TextStyle(fontSize: 11, color: BeacleColors.textDim)),
                const SizedBox(width: 10),
                // Following is the default; turning it off lets you read
                // scrollback while output keeps arriving.
                Tooltip(
                  message: context.l.t(_follow ? 'cmFollowingOutput' : 'cmScrollHeld'),
                  child: SmallButton(
                    context.l.t(_follow ? 'cmFollow' : 'hpPaused'),
                    icon: _follow ? Icons.vertical_align_bottom : Icons.pause,
                    color: _follow ? BeacleColors.ok : BeacleColors.textDim,
                    onPressed: () {
                      setState(() => _follow = !_follow);
                      if (_follow) _scrollToBottom();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                SmallButton(
                  context.l.t('copy'),
                  icon: Icons.copy,
                  // Copying a 300-line journal by dragging the mouse is exactly
                  // what people give up on, so this grabs the whole buffer.
                  onPressed: _text.isEmpty
                      ? null
                      : () {
                          Clipboard.setData(ClipboardData(text: _text));
                          showToast(context, context.l.f('cmCopiedLines', {'n': lines}));
                        },
                ),
                const SizedBox(width: 8),
                SmallButton(context.l.t('fsReload'), icon: Icons.refresh, onPressed: () => _load()),
                const SizedBox(width: 4),
                IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => Navigator.pop(context)),
              ]),
              const SizedBox(height: 8),
              Expanded(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: BeacleColors.bg, borderRadius: BorderRadius.circular(6)),
                  child: _error != null
                      ? Center(child: Text(context.l.f('cmError', {'e': _error}), style: TextStyle(color: BeacleColors.err)))
                      : NotificationListener<UserScrollNotification>(
                          // Scrolling up is how you say "stop jumping"; getting
                          // back to the bottom resumes following.
                          onNotification: (n) {
                            if (n.direction == ScrollDirection.forward && _follow) {
                              setState(() => _follow = false);
                            } else if (n.direction == ScrollDirection.reverse &&
                                !_follow &&
                                _scroll.hasClients &&
                                _scroll.position.pixels >= _scroll.position.maxScrollExtent - 24) {
                              setState(() => _follow = true);
                            }
                            return false;
                          },
                          child: SingleChildScrollView(
                            controller: _scroll,
                            child: SelectableText(
                              _text.isEmpty ? (_loading ? context.l.t('svcLoading') : context.l.t('emptyOutput')) : _text,
                              style: const TextStyle(fontFamily: 'Consolas', fontSize: 12, height: 1.4),
                            ),
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

void showToast(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(
      msg,
      style: TextStyle(
        fontSize: 13,
        color: error ? Colors.white : BeacleColors.text,
        fontWeight: FontWeight.w500,
      ),
    ),
    backgroundColor: error ? BeacleColors.err : BeacleColors.surfaceHi,
    behavior: SnackBarBehavior.floating,
    duration: const Duration(seconds: 3),
  ));
}
