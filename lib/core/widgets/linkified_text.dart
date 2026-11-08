import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../theme/app_colors.dart';

/// Renders [text] while automatically turning URLs into tappable links
/// and highlighting @mentions (e.g. `@ihatakımı`, `@yk`, `@eh`).
class LinkifiedText extends StatefulWidget {
  final String text;
  final TextStyle? style;
  final Color? linkColor;
  final Color? mentionColor;
  final int? maxLines;
  final TextOverflow overflow;

  const LinkifiedText({
    super.key,
    required this.text,
    this.style,
    this.linkColor,
    this.mentionColor,
    this.maxLines,
    this.overflow = TextOverflow.clip,
  });

  @override
  State<LinkifiedText> createState() => _LinkifiedTextState();
}

class _LinkifiedTextState extends State<LinkifiedText> {
  static final RegExp _tokenRegex = RegExp(
    r'((?:https?:\/\/|www\.)[^\s]+)|(@[a-zA-Z0-9_ğüşıöçĞÜŞİÖÇ]+)',
    caseSensitive: false,
  );

  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Best-effort; never let a failed launch break the UI.
    }
  }

  String _normalizeUrl(String raw) {
    var value = raw.startsWith('www.') ? 'https://$raw' : raw;
    // Strip trailing punctuation that is unlikely to be part of the URL.
    value = value.replaceFirst(RegExp(r'[).,;:!?]+$'), '');
    return value;
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();

    final baseStyle = widget.style ?? DefaultTextStyle.of(context).style;
    final linkColor = widget.linkColor ?? Theme.of(context).colorScheme.primary;
    final mentionColor = widget.mentionColor ?? AppColors.sargeGold;

    final spans = <InlineSpan>[];
    final matches = _tokenRegex.allMatches(widget.text);
    int last = 0;

    for (final m in matches) {
      if (m.start > last) {
        spans.add(TextSpan(text: widget.text.substring(last, m.start)));
      }
      final urlMatch = m.group(1);
      final mentionMatch = m.group(2);

      if (urlMatch != null) {
        final target = _normalizeUrl(urlMatch);
        final recognizer = TapGestureRecognizer()..onTap = () => _open(target);
        _recognizers.add(recognizer);
        spans.add(TextSpan(
          text: urlMatch,
          style: baseStyle.copyWith(
            color: linkColor,
            decoration: TextDecoration.underline,
          ),
          recognizer: recognizer,
        ));
      } else if (mentionMatch != null) {
        spans.add(TextSpan(
          text: mentionMatch,
          style: baseStyle.copyWith(
            color: mentionColor,
            fontWeight: FontWeight.w700,
          ),
        ));
      }
      last = m.end;
    }

    if (last < widget.text.length) {
      spans.add(TextSpan(text: widget.text.substring(last)));
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      maxLines: widget.maxLines,
      overflow: widget.overflow,
    );
  }
}
