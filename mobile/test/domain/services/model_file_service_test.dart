import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/model_file.service.dart';

const _name = 'the-model.litertlm';

class _FakeFileService {
  final HttpServer _server;
  final String path;
  Uint8List bytes;
  int? cutAfter;
  final asked = <({String path, String? range})>[];

  _FakeFileService._(this._server, this.path, this.bytes) {
    _server.listen(_answer);
  }

  static Future<_FakeFileService> start(String path, Uint8List bytes) async =>
      _FakeFileService._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), path, bytes);

  Uri get source => Uri.parse('http://127.0.0.1:${_server.port}$path');

  Future<void> stop() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    final range = request.headers.value(HttpHeaders.rangeHeader);
    asked.add((path: request.uri.path, range: range));
    final response = request.response;
    if (request.uri.path != path) {
      response.statusCode = HttpStatus.notFound;
      return response.close();
    }

    final from = range == null ? 0 : int.parse(RegExp(r'^bytes=(\d+)-$').firstMatch(range)!.group(1)!);
    if (from >= bytes.length) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      return response.close();
    }
    final rest = Uint8List.sublistView(bytes, from);
    response.statusCode = range == null ? HttpStatus.ok : HttpStatus.partialContent;
    response.contentLength = rest.length;

    final cut = cutAfter;
    if (cut == null) {
      response.add(rest);
      return response.close();
    }
    cutAfter = null;
    final socket = await response.detachSocket();
    socket.add(Uint8List.sublistView(rest, 0, cut));
    await socket.flush();
    socket.destroy();
  }
}

void main() {
  final random = Random(53);
  late Directory folder;
  late Uint8List expected;
  late String checksum;
  late _FakeFileService workstation;
  late List<ModelFileStatus> reported;

  Uint8List someBytes(int length) => Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));

  File inFolder(String name) => File('${folder.path}/$name');

  ModelFileService service({Uri? Function()? source}) => ModelFileService(
    folder: () async => folder,
    source: source ?? () => workstation.source,
    name: _name,
    checksum: checksum,
    retryAfter: const [Duration(milliseconds: 10)],
  );

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('model-file-test');
    expected = someBytes(300000);
    checksum = sha256.convert(expected).toString();
    workstation = await _FakeFileService.start('/$checksum', expected);
    reported = [];
  });

  tearDown(() async {
    await workstation.stop();
    await folder.delete(recursive: true);
  });

  test('fetches a missing model file and puts it in place', () async {
    final sut = service();
    expect(await sut.isInPlace(), isFalse);

    await sut.bring(onStatus: reported.add);

    expect(await inFolder(_name).readAsBytes(), expected);
    expect(await sut.isInPlace(), isTrue);
    expect(await service().isInPlace(), isTrue);
    expect(reported.first.step, ModelFileStep.checking);
    expect(reported.map((status) => status.step), contains(ModelFileStep.fetching));
    expect(reported.last, const ModelFileStatus(ModelFileStep.ready));
  });

  test('keeps a file that has the right checksum, and asks the workstation for nothing', () async {
    await inFolder(_name).writeAsBytes(expected);
    final sut = service();

    await sut.bring(onStatus: reported.add);

    expect(await sut.isInPlace(), isTrue);
    expect(workstation.asked, isEmpty);
    expect(reported, const [ModelFileStatus(ModelFileStep.checking), ModelFileStatus(ModelFileStep.ready)]);
  });

  test('replaces a file that has the wrong checksum', () async {
    await inFolder(_name).writeAsBytes(someBytes(1000));
    final sut = service();

    await sut.bring();

    expect(await inFolder(_name).readAsBytes(), expected);
    expect(await sut.isInPlace(), isTrue);
  });

  test('takes a file with the wrong checksum out of use while the workstation is unreachable', () async {
    await service().bring();
    await inFolder(_name).writeAsBytes(someBytes(1000));
    final waiting = Completer<void>();
    final sut = service(source: () => waiting.isCompleted ? workstation.source : null);

    final brought = sut.bring(
      onStatus: (status) {
        if (status.step == ModelFileStep.waiting && !waiting.isCompleted) {
          expect(folder.listSync(), isEmpty);
          waiting.complete();
        }
      },
    );
    expect(await sut.isInPlace(), isFalse);
    await brought;

    expect(waiting.isCompleted, isTrue);
    expect(await inFolder(_name).readAsBytes(), expected);
  });

  test('no longer takes a file as in place once it has been changed', () async {
    final sut = service();
    await sut.bring();

    await inFolder(_name).writeAsBytes(someBytes(1000));

    expect(await sut.isInPlace(), isFalse);
    await sut.bring();
    expect(await inFolder(_name).readAsBytes(), expected);
  });

  test('retries an interrupted fetch from the byte it stopped at, with no partial file in use', () async {
    workstation.cutAfter = 100000;
    final sut = service();
    var checkedWhileInterrupted = false;

    await sut.bring(
      onStatus: (status) {
        if (status.step == ModelFileStep.waiting) {
          expect(inFolder(_name).existsSync(), isFalse);
          expect(inFolder('$_name.sha256').existsSync(), isFalse);
          checkedWhileInterrupted = true;
        }
      },
    );

    expect(checkedWhileInterrupted, isTrue);
    expect(workstation.asked, [(path: '/$checksum', range: null), (path: '/$checksum', range: 'bytes=100000-')]);
    expect(await inFolder(_name).readAsBytes(), expected);
    expect(await sut.isInPlace(), isTrue);
    expect(folder.listSync().map((entry) => entry.uri.pathSegments.last), unorderedEquals([_name, '$_name.sha256']));
  });

  test('carries on from a partial file left by a run of the app that was closed', () async {
    await inFolder('$checksum.part').writeAsBytes(Uint8List.sublistView(expected, 0, 120000));

    await service().bring();

    expect(workstation.asked, [(path: '/$checksum', range: 'bytes=120000-')]);
    expect(await inFolder(_name).readAsBytes(), expected);
  });

  test('takes into use a whole partial file left by a run of the app that was closed', () async {
    await inFolder('$checksum.part').writeAsBytes(expected);

    await service().bring();

    expect(await inFolder(_name).readAsBytes(), expected);
  });

  test('deletes a fetched file whose checksum is wrong and fetches it again', () async {
    workstation.bytes = someBytes(300000);
    final sut = service();

    await sut.bring(
      onStatus: (status) {
        if (status.step == ModelFileStep.waiting) {
          expect(folder.listSync(), isEmpty);
          workstation.bytes = expected;
        }
      },
    );

    expect(workstation.asked, hasLength(2));
    expect(workstation.asked.last.range, isNull);
    expect(await inFolder(_name).readAsBytes(), expected);
  });

  test('deletes the partial file of another model file', () async {
    final other = sha256.convert(someBytes(10)).toString();
    await inFolder('$other.part').writeAsBytes(someBytes(1000));

    await service().bring();

    expect(inFolder('$other.part').existsSync(), isFalse);
  });

  test('waits while the workstation does not hold the file this build expects', () async {
    final held = workstation.bytes;
    workstation.bytes = Uint8List(0);
    final sut = service(source: () => workstation.source.replace(path: workstation.bytes.isEmpty ? '/another' : null));

    await sut.bring(
      onStatus: (status) {
        if (status.step == ModelFileStep.waiting) {
          expect(inFolder(_name).existsSync(), isFalse);
          workstation.bytes = held;
        }
      },
    );

    expect(workstation.asked.first.path, '/another');
    expect(await inFolder(_name).readAsBytes(), expected);
  });

  test('asks the workstation behind the signed-in server for the file under its checksum, on the port kept for it', () {
    expect(modelFileSource('http://100.64.0.7:2283/api', checksum: 'abc'), Uri.parse('http://100.64.0.7:2284/abc'));
    expect(
      modelFileSource('https://photos.example.com/api', checksum: 'abc'),
      Uri.parse('http://photos.example.com:2284/abc'),
    );
    expect(modelFileSource(null), isNull);
    expect(modelFileSource(''), isNull);
  });
}
