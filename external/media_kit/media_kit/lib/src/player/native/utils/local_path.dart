import 'package:path/path.dart' as path;

/// Preserve long local Windows paths and leave UNC and device roots intact.
String localPath(String input, {path.Context? context}) {
  final paths = context ?? path.context;
  final normalized = paths.normalize(input);
  if (paths.style == path.Style.windows &&
      paths.isAbsolute(normalized) &&
      !normalized.startsWith(r'\')) {
    return r'\\?\' + normalized;
  }
  return normalized;
}
