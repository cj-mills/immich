import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:logging/logging.dart';

const _retryAfter = [Duration(seconds: 5), Duration(seconds: 15), Duration(seconds: 30), Duration(seconds: 60)];
const _connectWithin = Duration(seconds: 15);
const _stalledAfter = Duration(seconds: 60);
final _partOfAnotherFile = RegExp(r'^[0-9a-f]{64}\.part$');

enum ModelFileStep { checking, fetching, waiting, ready }

/// How far the model file is from being in place: for [ModelFileStep.fetching], [percent] is how
/// much of the file has arrived, or null while its size is not known.
class ModelFileStatus {
  final ModelFileStep step;
  final int? percent;

  const ModelFileStatus(this.step, {this.percent});

  @override
  bool operator ==(Object other) => other is ModelFileStatus && other.step == step && other.percent == percent;

  @override
  int get hashCode => Object.hash(step, percent);

  @override
  String toString() => 'ModelFileStatus($step, percent: $percent)';
}

/// Thrown where the model is asked for while its file is not in place.
class ModelFileNotInPlaceException implements Exception {
  const ModelFileNotInPlaceException();

  @override
  String toString() => 'ModelFileNotInPlaceException: the model file this build expects is not on the phone';
}

/// Where a build's model file is served from by the workstation behind [serverEndpoint], or null
/// when no server is known.
Uri? modelFileSource(String? serverEndpoint, {String checksum = kModelFileChecksum}) {
  final host = serverEndpoint == null ? '' : (Uri.tryParse(serverEndpoint)?.host ?? '');
  return host.isEmpty ? null : Uri(scheme: 'http', host: host, port: kModelFilePort, path: '/$checksum');
}

/// Keeps the model file this build expects in the app's folder. The file counts as in place only
/// once its SHA-256 has been found to be the build's, which a mark beside the file remembers for
/// as long as the file's size and time stay the same.
class ModelFileService {
  final _log = Logger('ModelFileService');
  final Future<Directory?> Function() _folder;
  final Uri? Function() _source;
  final String _name;
  final String _checksum;
  final List<Duration> _retries;

  Future<bool>? _check;
  Future<void>? _bringing;

  ModelFileService({
    required this._folder,
    required this._source,
    this._name = kModelFileName,
    this._checksum = kModelFileChecksum,
    List<Duration> retryAfter = _retryAfter,
  }) : _retries = retryAfter;

  /// Whether the file in place is the one this build expects. It waits for a check of the file
  /// that [bring] has begun, and reads nothing but the mark otherwise.
  Future<bool> isInPlace() async {
    try {
      await _check;
      final folder = await _folder();
      return folder != null && await _markHolds(folder);
    } on FileSystemException {
      return false;
    }
  }

  /// Throws a [ModelFileNotInPlaceException] unless [isInPlace], for use before the model is asked
  /// for anything.
  Future<void> requireInPlace() async {
    if (!await isInPlace()) {
      throw const ModelFileNotInPlaceException();
    }
  }

  /// Puts the file this build expects in place and returns once it is there. A file already there
  /// is kept if its checksum is the build's and deleted if not. A missing file is fetched from the
  /// source to a partial file, which takes the file's name only after its checksum has been found
  /// right. A fetch that fails is tried again, from the byte it stopped at, for as long as it
  /// takes.
  Future<void> bring({void Function(ModelFileStatus status)? onStatus}) =>
      _bringing ??= _bring(onStatus ?? (_) {}).whenComplete(() => _bringing = null);

  Future<void> _bring(void Function(ModelFileStatus status) report) async {
    report(const ModelFileStatus(ModelFileStep.checking));
    final check = _check = _checkFileInPlace();
    var isInPlace = await check;

    var failures = 0;
    while (!isInPlace) {
      try {
        isInPlace = await _fetch(report);
        failures = 0;
      } catch (error, stack) {
        failures++;
        _log.warning('The model file was not fetched', error, stack);
      }
      if (!isInPlace) {
        report(const ModelFileStatus(ModelFileStep.waiting));
        await Future.delayed(_retries[(failures - 1).clamp(0, _retries.length - 1)]);
      }
    }
    report(const ModelFileStatus(ModelFileStep.ready));
  }

  Future<bool> _checkFileInPlace() async {
    try {
      final folder = await _folder();
      if (folder == null) {
        return false;
      }
      final file = _file(folder);
      if (!file.existsSync()) {
        return false;
      }
      if (await _markHolds(folder)) {
        return true;
      }
      final checked = _markFor(file);
      if (await _checksumOf(file) == _checksum) {
        await _mark(folder).writeAsString(checked);
        return true;
      }
      _log.warning('The model file in place is not the one this build expects, so it is deleted');
      await file.delete();
      await _clearMark(folder);
      return false;
    } on FileSystemException catch (error, stack) {
      _log.warning('The model file in place was not checked', error, stack);
      return false;
    }
  }

  Future<bool> _fetch(void Function(ModelFileStatus status) report) async {
    final source = _source();
    final folder = await _folder();
    if (source == null || folder == null) {
      return false;
    }

    await for (final entry in folder.list()) {
      final name = entry.uri.pathSegments.last;
      if (entry is File && _partOfAnotherFile.hasMatch(name) && name != '$_checksum.part') {
        await entry.delete();
      }
    }

    final part = File('${folder.path}/$_checksum.part');
    var held = part.existsSync() ? part.lengthSync() : 0;
    report(const ModelFileStatus(ModelFileStep.fetching));

    final client = HttpClient()..connectionTimeout = _connectWithin;
    try {
      final request = await client.getUrl(source);
      if (held > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$held-');
      }
      final response = await request.close().timeout(_stalledAfter);
      switch (response.statusCode) {
        case HttpStatus.ok:
          held = 0;
        case HttpStatus.partialContent:
          break;
        case HttpStatus.requestedRangeNotSatisfiable:
          await response.drain<void>();
        default:
          await response.drain<void>();
          throw HttpException('The model file service answered ${response.statusCode}', uri: source);
      }

      if (response.statusCode != HttpStatus.requestedRangeNotSatisfiable) {
        final total = response.contentLength < 0 ? null : held + response.contentLength;
        final sink = part.openWrite(mode: held == 0 ? FileMode.write : FileMode.append);
        try {
          int? shown;
          await for (final bytes in response.timeout(_stalledAfter)) {
            sink.add(bytes);
            held += bytes.length;
            final percent = total == null || total == 0 ? null : held * 100 ~/ total;
            if (percent != shown) {
              shown = percent;
              report(ModelFileStatus(ModelFileStep.fetching, percent: percent));
            }
          }
        } finally {
          await sink.close();
        }
      }
    } finally {
      client.close(force: true);
    }

    if (await _checksumOf(part) != _checksum) {
      await part.delete();
      throw const FormatException('The fetched model file is not the one this build expects, so it is deleted');
    }
    await _clearMark(folder);
    final file = await part.rename(_file(folder).path);
    await _mark(folder).writeAsString(_markFor(file));
    return true;
  }

  File _file(Directory folder) => File('${folder.path}/$_name');

  File _mark(Directory folder) => File('${folder.path}/$_name.sha256');

  String _markFor(File file) {
    final stat = file.statSync();
    return '$_checksum ${stat.size} ${stat.modified.millisecondsSinceEpoch}';
  }

  Future<bool> _markHolds(Directory folder) async {
    final file = _file(folder);
    final mark = _mark(folder);
    return file.existsSync() && mark.existsSync() && await mark.readAsString() == _markFor(file);
  }

  Future<void> _clearMark(Directory folder) async {
    final mark = _mark(folder);
    if (mark.existsSync()) {
      await mark.delete();
    }
  }
}

Future<String> _checksumOf(File file) {
  final path = file.path;
  return Isolate.run(() async => (await sha256.bind(File(path).openRead()).first).toString());
}
