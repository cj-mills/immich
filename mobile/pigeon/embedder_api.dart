import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/embedder_api.g.dart',
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/embedder/Embedder.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.embedder'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
@HostApi()
abstract class EmbedderApi {
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  void load();

  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  Float64List embedText(String text);

  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  Float64List embedItem(String id, bool isVideo);

  bool isPluggedIn();

  void embedOlderItemsWhenPluggedIn();
}

@FlutterApi()
abstract class BackgroundItemsFlutterApi {
  void onItemsChanged();
}
