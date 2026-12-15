import 'dart:async';
import 'dart:io';

import 'package:http/http.dart';
import 'package:openapi/api.dart';

/// Whether [error] is a request through Immich's API that got no answer because the workstation
/// is unreachable. An error the workstation answered with is not.
bool isUnreachable(Object error) {
  if (error is! ApiException) {
    return false;
  }
  final inner = error.innerException;
  return inner is IOException || inner is ClientException || inner is TimeoutException;
}
