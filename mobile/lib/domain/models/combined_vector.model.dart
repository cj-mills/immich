import 'dart:typed_data';

/// What the phone knows of a backed-up item's caption: whether it is one a person changed or
/// cleared, and whether a new caption was requested on this phone since the workstation last
/// published the item's vector.
typedef CaptionMark = ({bool edited, bool newCaptionRequested});

/// The vector a backed-up item is searched by, as the workstation published it, with whether the
/// caption it was made from is one a person changed or cleared.
class CombinedVector {
  final Float32List vector;
  final bool edited;

  const CombinedVector({required this.vector, required this.edited});

  /// The vector held in an asset-metadata value of the shape `{"v": [...], "edited": ...}`, or
  /// null when the value has another shape.
  static CombinedVector? fromMetadata(Map<String, Object?> value) {
    final numbers = value['v'];
    final edited = value['edited'];
    if (numbers is! List || numbers.isEmpty || edited is! bool) {
      return null;
    }

    final vector = Float32List(numbers.length);
    for (var i = 0; i < numbers.length; i++) {
      final number = numbers[i];
      if (number is! num) {
        return null;
      }
      vector[i] = number.toDouble();
    }

    return CombinedVector(vector: vector, edited: edited);
  }

  /// The vector held in bytes that [bytes] made.
  factory CombinedVector.fromBytes(List<int> stored, {required bool edited}) =>
      CombinedVector(vector: Uint8List.fromList(stored).buffer.asFloat32List(), edited: edited);

  /// The vector's numbers as the bytes of 32-bit floats, in the phone's own byte order.
  Uint8List get bytes => Uint8List.sublistView(vector);
}
