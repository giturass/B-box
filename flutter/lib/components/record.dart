import 'package:flutter/services.dart';
import '../widgets.dart';

String recordTime(dynamic value) {
  final milliseconds = (value as num?)?.toInt() ?? 0;
  if (milliseconds <= 0) return '—';
  final date = DateTime.fromMillisecondsSinceEpoch(milliseconds).toLocal();
  String two(int number) => number.toString().padLeft(2, '0');
  return '${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
}

class RecordTextStyles {
  final TextStyle title;
  final TextStyle primary;
  final TextStyle secondary;

  const RecordTextStyles._({
    required this.title,
    required this.primary,
    required this.secondary,
  });

  factory RecordTextStyles.of(BuildContext context) {
    final colorScheme = context.colorScheme;
    return RecordTextStyles._(
      title: AppTextStyle.subheadline
          .of(context, emphasized: true)
          .copyWith(color: colorScheme.onSurface),
      primary: AppTextStyle.subheadline
          .of(context)
          .copyWith(color: colorScheme.onSurface),
      secondary: AppTextStyle.footnote
          .of(context)
          .copyWith(color: colorScheme.onSurfaceVariant),
    );
  }
}

const recordListGap = 8.0;

/// The page owns removable filter chips in the v0.9.3 scaffold.
class RecordKeywords extends ValueNotifier<List<ScaffoldKeyword>> {
  RecordKeywords() : super(const []);

  String queryWith(String query) => [query, ...value.map((item) => item.label)]
      .where((part) => part.isNotEmpty).join(' ');

  void add(String keyword) {
    if (value.any((item) => item.key == keyword)) return;
    value = [...value, ScaffoldKeyword(key: keyword, label: keyword,
      onDeleted: () => value = value.where((item) => item.key != keyword).toList())];
  }
}

class RecordListItem extends StatelessWidget {
  final Widget header;
  final Widget body;
  final VoidCallback? onTap;

  const RecordListItem({
    super.key,
    required this.header,
    required this.body,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final position = ItemPositionProvider.of(context)?.position;
    if (position != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: DecorationListItem(
          groupRadius: AppCorner.xl,
          contentPadding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          minVerticalPadding: 0,
          minHeight: 0,
          horizontalTitleGap: 12,
          alignment: ListRowAlignment.top,
          onPressed: onTap,
          title: header,
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: body,
          ),
        ),
      );
    }
    const shape = AppShape.xl;
    final level = context.raisedSurfaceLevel;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: level.colorOf(context.colorScheme),
          shape: shape,
        ),
        child: Surface(
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: SurfaceScope(
            level: level,
            child: ListItem(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              minVerticalPadding: 0,
              minTileHeight: 0,
              horizontalTitleGap: 12,
              alignment: ListRowAlignment.top,
              onTap: onTap,
              title: header,
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: body,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RecordHeader extends StatelessWidget {
  final List<Widget> children;
  final Widget? trailing;

  const RecordHeader({super.key, required this.children, this.trailing});

  @override
  Widget build(BuildContext context) {
    final trailing = this.trailing;
    return DefaultTextStyle.merge(
      style: AppTextStyle.caption1
          .of(context)
          .toTabular
          .copyWith(color: context.colorScheme.onSurfaceVariant),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 4,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: children,
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

class RecordLabel extends StatelessWidget {
  final String label;
  final RecordTone tone;
  final VoidCallback? onPressed;

  const RecordLabel({
    super.key,
    required this.label,
    this.tone = RecordTone.neutral,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return TonalChip(
      label: label,
      color: tone.labelContainerColor(context),
      foregroundColor: tone.labelColor(context),
      onPressed: onPressed,
    );
  }
}

class RecordTimestamp extends StatelessWidget {
  final String dateTime;

  const RecordTimestamp(this.dateTime, {super.key});

  @override
  Widget build(BuildContext context) {
    return Text(dateTime, maxLines: 1);
  }
}

class RecordArrow extends StatelessWidget {
  const RecordArrow({super.key});

  @override
  Widget build(BuildContext context) {
    return Text(
      '→',
      style: RecordTextStyles.of(context).secondary.toJetBrainsMono,
    );
  }
}

class ParsedRecordUrl {
  const ParsedRecordUrl({
    required this.raw,
    required this.scheme,
    required this.authority,
    required this.host,
    required this.port,
    required this.path,
    required this.rawQuery,
    required this.rawFragment,
  });

  final String raw;
  final String scheme;
  final String authority;
  final String host;
  final String port;
  final String path;
  final String rawQuery;
  final String rawFragment;

  bool get hasScheme => scheme.isNotEmpty;
  bool get isSecure => scheme == 'https' || scheme == 'wss';
  String get displayPath => path.isEmpty ? '/' : path;
  String get query => rawQuery.startsWith('?') ? rawQuery.substring(1) : rawQuery;
  String get fragment => rawFragment.startsWith('#') ? rawFragment.substring(1) : rawFragment;
  String get pathWithQuery => '$displayPath$rawQuery$rawFragment';
}

ParsedRecordUrl parseRecordUrl(String url) {
  final schemeEnd = url.indexOf('://');
  if (schemeEnd <= 0) {
    return ParsedRecordUrl(
      raw: url,
      scheme: '',
      authority: '',
      host: '',
      port: '',
      path: '',
      rawQuery: '',
      rawFragment: '',
    );
  }
  final scheme = url.substring(0, schemeEnd).toLowerCase();
  final authorityStart = schemeEnd + 3;
  var pathStart = url.length;
  for (var i = authorityStart; i < url.length; i++) {
    final code = url.codeUnitAt(i);
    if (code == 0x2F || code == 0x3F || code == 0x23) {
      pathStart = i;
      break;
    }
  }
  var queryStart = url.length;
  for (var i = pathStart; i < url.length; i++) {
    final code = url.codeUnitAt(i);
    if (code == 0x3F || code == 0x23) {
      queryStart = i;
      break;
    }
  }
  var fragmentStart = url.length;
  for (var i = queryStart; i < url.length; i++) {
    if (url.codeUnitAt(i) == 0x23) {
      fragmentStart = i;
      break;
    }
  }
  final authority = url.substring(authorityStart, pathStart);
  final portIndex = _endpointPortIndex(authority);
  final host = portIndex > 0 ? authority.substring(0, portIndex) : authority;
  final port = portIndex > 0 ? authority.substring(portIndex + 1) : '';
  return ParsedRecordUrl(
    raw: url,
    scheme: scheme,
    authority: authority,
    host: host,
    port: port,
    path: url.substring(pathStart, queryStart),
    rawQuery: url.substring(queryStart, fragmentStart),
    rawFragment: url.substring(fragmentStart),
  );
}

class RecordUrlText extends StatelessWidget {
  const RecordUrlText(
    this.url, {
    super.key,
    this.style,
    this.pathStyle,
    this.maxLines,
    this.domainMaxLines,
    this.pathMaxLines,
    this.overflow,
    this.showHost = true,
  });

  final String url;
  final TextStyle? style;
  final TextStyle? pathStyle;
  final int? maxLines;
  final int? domainMaxLines;
  final int? pathMaxLines;
  final TextOverflow? overflow;
  final bool showHost;

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final base = style ?? AppTextStyle.subheadline.of(context).copyWith(color: colors.onSurface);
    final parsed = parseRecordUrl(url);
    if (!parsed.hasScheme || parsed.authority.isEmpty) {
      return RecordEndpointText(url, style: base, maxLines: maxLines, overflow: overflow);
    }
    final tail = '${parsed.rawQuery}${parsed.rawFragment}';
    final resolvedPathMaxLines = pathMaxLines ?? maxLines;
    if (!showHost) {
      final pathBase = pathStyle ?? AppTextStyle.subheadline.of(context, emphasized: true).toJetBrainsMono;
      final pathText = parsed.path.isEmpty ? '/' : parsed.path;
      final pathTextStyle = pathText.length > 1
          ? pathBase.copyWith(color: colors.primary, fontWeight: FontWeight.w500)
          : pathBase.copyWith(color: colors.onSurfaceVariant, fontWeight: FontWeight.w400);
      final queryTextStyle = pathBase.copyWith(color: colors.onSurfaceVariant, fontWeight: FontWeight.w400);
      return Text.rich(
        TextSpan(
          style: pathBase,
          children: [
            TextSpan(text: pathText, style: pathTextStyle),
            if (tail.isNotEmpty) TextSpan(text: tail, style: queryTextStyle),
          ],
        ),
        maxLines: resolvedPathMaxLines,
        overflow: resolvedPathMaxLines == null ? null : (overflow ?? TextOverflow.ellipsis),
      );
    }
    final baseSize = base.fontSize ?? 15;
    final schemePrefix = url.substring(0, url.indexOf('://') + 3);
    final schemeStyle = base.copyWith(
      color: colors.onSurfaceVariant,
      fontWeight: FontWeight.w400,
      fontSize: baseSize > 12 ? baseSize - 2 : baseSize,
    );
    final hostStyle = base.copyWith(color: colors.onSurface, fontWeight: FontWeight.w600);
    final portStyle = base.toTabular.copyWith(
      color: colors.onSurfaceVariant,
      fontWeight: FontWeight.w400,
      fontSize: baseSize > 12 ? baseSize - 1 : baseSize,
    );
    final resolvedDomainMaxLines = domainMaxLines ?? (maxLines == null ? null : 1);
    final domainWidget = Text.rich(
      TextSpan(
        style: base,
        children: [
          TextSpan(text: schemePrefix, style: schemeStyle),
          if (parsed.host.isNotEmpty) TextSpan(text: parsed.host, style: hostStyle),
          if (parsed.port.isNotEmpty) TextSpan(text: ':${parsed.port}', style: portStyle),
        ],
      ),
      maxLines: resolvedDomainMaxLines,
      overflow: resolvedDomainMaxLines == null ? null : (overflow ?? TextOverflow.ellipsis),
    );
    if (parsed.path.isEmpty && tail.isEmpty) {
      return domainWidget;
    }
    final pathBase = pathStyle ?? AppTextStyle.footnote.of(context).toJetBrainsMono;
    final pathTextStyle = parsed.path.length > 1
        ? pathBase.copyWith(color: colors.primary, fontWeight: FontWeight.w500)
        : pathBase.copyWith(color: colors.onSurfaceVariant, fontWeight: FontWeight.w400);
    final queryTextStyle = pathBase.copyWith(color: colors.onSurfaceVariant, fontWeight: FontWeight.w400);
    final pathWidget = Text.rich(
      TextSpan(
        style: pathBase,
        children: [
          if (parsed.path.isNotEmpty) TextSpan(text: parsed.path, style: pathTextStyle),
          if (tail.isNotEmpty) TextSpan(text: tail, style: queryTextStyle),
        ],
      ),
      maxLines: resolvedPathMaxLines,
      overflow: resolvedPathMaxLines == null ? null : (overflow ?? TextOverflow.ellipsis),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 2,
      children: [domainWidget, pathWidget],
    );
  }
}

class RecordEndpointText extends StatelessWidget {
  const RecordEndpointText(this.endpoint, {super.key, this.style, this.maxLines, this.overflow});
  final String endpoint;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final base = style ?? AppTextStyle.subheadline.of(context, emphasized: true).copyWith(color: colors.onSurface);
    final colon = _endpointPortIndex(endpoint);
    if (colon <= 0) {
      return Text(endpoint, style: base, maxLines: maxLines, overflow: overflow);
    }
    return Text.rich(
      TextSpan(
        style: base,
        children: [
          TextSpan(
            text: endpoint.substring(0, colon),
            style: base.copyWith(color: colors.onSurface, fontWeight: FontWeight.w600),
          ),
          TextSpan(
            text: endpoint.substring(colon),
            style: base.toTabular.copyWith(color: colors.onSurfaceVariant, fontWeight: FontWeight.w400),
          ),
        ],
      ),
      maxLines: maxLines,
      overflow: overflow,
    );
  }
}

int _endpointPortIndex(String endpoint) {
  final lastColon = endpoint.lastIndexOf(':');
  if (lastColon <= 0 || lastColon == endpoint.length - 1) return -1;
  final firstColon = endpoint.indexOf(':');
  if (firstColon != lastColon) {
    if (!endpoint.startsWith('[') || endpoint.codeUnitAt(lastColon - 1) != 0x5D) {
      return -1;
    }
  }
  for (var i = lastColon + 1; i < endpoint.length; i++) {
    final code = endpoint.codeUnitAt(i);
    if (code < 0x30 || code > 0x39) return -1;
  }
  return lastColon;
}

class DetailRow extends StatelessWidget {
  final String title;
  final Widget? value;
  final String? copyText;
  final bool stacked;
  final bool monospace;

  const DetailRow({
    super.key,
    required this.title,
    this.value,
    this.copyText,
    this.stacked = false,
    this.monospace = false,
  });

  DetailRow.text({
    super.key,
    required this.title,
    required String value,
    this.stacked = false,
    this.monospace = false,
  }) : value = Text(value),
       copyText = value;

  Future<void> _copy(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    context.box.messages.add(context.tr('Copied'));
  }

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    final copyText = this.copyText;
    final inlineBase = AppTextStyle.subheadline
        .of(context)
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    final inlineStyle = monospace ? inlineBase.toJetBrainsMono : inlineBase;
    final subtitle = !stacked || value == null
        ? null
        : monospace
            ? DefaultTextStyle.merge(
                style: AppTextStyle.footnote
                    .of(context)
                    .toJetBrainsMono
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
                child: value,
              )
            : value;
    return DecorationListItem(
      onPressed: copyText == null ? null : () => _copy(context, copyText),
      subtitle: subtitle,
      title: value == null || stacked
          ? Text(title)
          : LayoutBuilder(builder: (context, constraints) => Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              spacing: 20,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: (constraints.maxWidth - 20) * .45),
                  child: Text(title),
                ),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: DefaultTextStyle.merge(
                      textAlign: TextAlign.end,
                      style: inlineStyle,
                      child: value,
                    ),
                  ),
                ),
              ],
            )),
    );
  }
}

enum RecordTone { neutral, accent, success, warning, error }

RecordTone httpStatusTone(int? status) {
  if (status == null || status <= 0) return RecordTone.neutral;
  if (status < 200) return RecordTone.accent;
  if (status < 300) return RecordTone.success;
  if (status < 400) return RecordTone.warning;
  return RecordTone.error;
}

String httpStatusReason(int status) => switch (status) {
  100 => 'Continue',
  101 => 'Switching Protocols',
  200 => 'OK',
  201 => 'Created',
  202 => 'Accepted',
  204 => 'No Content',
  206 => 'Partial Content',
  301 => 'Moved Permanently',
  302 => 'Found',
  304 => 'Not Modified',
  307 => 'Temporary Redirect',
  308 => 'Permanent Redirect',
  400 => 'Bad Request',
  401 => 'Unauthorized',
  403 => 'Forbidden',
  404 => 'Not Found',
  405 => 'Method Not Allowed',
  408 => 'Request Timeout',
  409 => 'Conflict',
  410 => 'Gone',
  413 => 'Content Too Large',
  422 => 'Unprocessable Content',
  429 => 'Too Many Requests',
  500 => 'Internal Server Error',
  502 => 'Bad Gateway',
  503 => 'Service Unavailable',
  504 => 'Gateway Timeout',
  _ => '',
};

RecordTone httpMethodTone(String method) => switch (method.toUpperCase()) {
  'POST' || 'PUT' || 'PATCH' || 'WS' || 'TCP' || 'TLS/TCP' || 'CONNECT' => RecordTone.accent,
  'DELETE' => RecordTone.error,
  _ => RecordTone.neutral,
};

extension RecordToneExt on RecordTone {
  Color labelColor(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return switch (this) {
      RecordTone.neutral => colorScheme.onSurfaceVariant,
      RecordTone.accent => colorScheme.primary,
      RecordTone.success => colorScheme.onSuccessContainer,
      RecordTone.warning => colorScheme.onWarningContainer,
      RecordTone.error => colorScheme.onErrorContainer,
    };
  }

  Color labelContainerColor(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return switch (this) {
      RecordTone.neutral => context.raisedSurfaceLevel.colorOf(colorScheme),
      RecordTone.accent => colorScheme.primary.opacity15,
      RecordTone.success => colorScheme.successContainer,
      RecordTone.warning => colorScheme.warningContainer,
      RecordTone.error => colorScheme.errorContainer,
    };
  }
}

