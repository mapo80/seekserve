import 'dart:convert';
import 'dart:io';

class Plan {
  late final String url;
  late final bool direct, diagnostics, ui, captions;
  late final int lead, delay, interval, start, cycles;
  late final List<int> seeks;
  final options = <String, String>{};

  // Cold/edge-prefetch trials use a private loopback endpoint. The test driver
  // selects the file on contact and returns ss_get_stream_url unchanged.
  Future<String> selectedUrl(Future<void> Function(String) log) async {
    final endpoint = Uri.parse(url);
    if (endpoint.path != '/select') return url;
    if (endpoint.host != '127.0.0.1' ||
        !endpoint.hasPort ||
        cycles != 1 ||
        ui) {
      throw const FormatException('invalid chart endpoint');
    }
    await log('TAP');
    const deadline = Duration(seconds: 12);
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      endpoint.port,
      timeout: deadline,
    );
    try {
      final bytes = <int>[];
      await for (final chunk in socket.timeout(deadline)) {
        if (bytes.length + chunk.length > 1024)
          throw const FormatException('oversized URL');
        bytes.addAll(chunk);
      }
      final selected = utf8.decode(bytes);
      final address = Uri.parse(selected);
      if (address.scheme != 'http' ||
          address.host != '127.0.0.1' ||
          address.userInfo.isNotEmpty ||
          !address.hasPort ||
          !RegExp(r'^/stream/[0-9a-f]{40}/0$').hasMatch(address.path)) {
        throw const FormatException('unexpected chart URL');
      }
      return selected;
    } finally {
      socket.destroy();
    }
  }

  static const supported = {
    'hwdec',
    'cache',
    'cache-pause-initial',
    'cache-pause',
    'cache-pause-wait',
    'demuxer-lavf-probesize',
    'demuxer-lavf-analyzeduration',
    'demuxer-lavf-probe-info',
    'demuxer-readahead-secs',
    'demuxer-max-bytes',
    'demuxer-max-back-bytes',
    'cache-on-disk',
    'hr-seek-framedrop',
    'hr-seek',
    'network-timeout',
    'demuxer-seekable-cache',
    'demuxer-hysteresis-secs',
    'cache-secs',
  };
  Plan(Map<Object?, Object?> args) {
    url = args['url'] as String? ?? '';
    final uri = Uri.parse(url);
    if (uri.scheme != 'http' ||
        !{'127.0.0.1', 'localhost', '::1'}.contains(uri.host) ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('loopback HTTP URL required');
    }
    final mode = args['mode'] ?? 'ss';
    if (!{'ss', 'direct', 'ui', 'captions'}.contains(mode))
      throw const FormatException('mode');
    direct = mode == 'direct';
    ui = mode == 'ui';
    captions = mode == 'captions';
    diagnostics = args['diagnostics'] == true;
    lead = args['lead'] as int? ?? 2500;
    delay = args['delay'] as int? ?? 3000;
    interval = args['interval'] as int? ?? 2000;
    start = args['start'] as int? ?? 0;
    final list = args['seeks'] as String? ?? '';
    seeks = list.isEmpty ? [] : list.split(',').map(int.parse).toList();
    if (lead < 1500 ||
        delay < 0 ||
        interval < 1 ||
        start < 0 ||
        seeks.any((v) => v < 0))
      throw const FormatException('timing');
    cycles = args['cycles'] as int? ?? 1;
    if ((ui || captions) &&
        (diagnostics || seeks.isNotEmpty || cycles != 1 || start != 0)) {
      throw const FormatException('UI gestures must run on their own');
    }
    if (cycles < 1 || (cycles > 1 && (direct || seeks.isEmpty))) {
      throw const FormatException('cycles require SS with a seek');
    }
    final properties = args['options'] as String? ?? '';
    if (properties.isEmpty) return;
    for (final item in properties.split(',')) {
      final pair = item.split('=');
      if (!direct ||
          pair.length != 2 ||
          !supported.contains(pair[0]) ||
          !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(pair[1]))
        throw const FormatException('option');
      options[pair[0]] = pair[1];
    }
  }
}

/// Repeated sessions only. Drain late native releases before sampling the
/// process. Commands and timing in single-run measurements are unchanged.
Future<void> leakCycles({
  required int count,
  required bool Function() active,
  required Future<void> Function() play,
  required Future<void> Function() detach,
  required Future<void> Function(int) wait,
  required Future<void> Function(String) log,
}) async {
  for (var cycle = 1; cycle <= count && active(); cycle++) {
    await log('CYCLE_OPEN cycle=$cycle');
    try {
      await play();
    } catch (error) {
      await log('ERROR cycle=$cycle type=${error.runtimeType}');
    } finally {
      if (active()) {
        await detach();
        await log('CYCLE_DISPOSE cycle=$cycle');
        await wait(7000);
        if (active()) await log('CYCLE_CLOSE cycle=$cycle');
      }
    }
  }
}
