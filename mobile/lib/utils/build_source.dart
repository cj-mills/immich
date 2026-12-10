/// The source a build was made from, set at build time by `scripts/build_signed_apk.sh`.
class BuildSource {
  final String repo;
  final String tag;
  final String commit;

  const BuildSource({required this.repo, required this.tag, required this.commit});

  static const fromEnvironment = BuildSource(
    repo: String.fromEnvironment('BUILD_SOURCE_REPO'),
    tag: String.fromEnvironment('BUILD_SOURCE_TAG'),
    commit: String.fromEnvironment('BUILD_SOURCE_COMMIT'),
  );

  /// The page of the exact commit, or null for a build made without the script.
  Uri? get url => repo.isEmpty || commit.isEmpty ? null : Uri.parse('$repo/commit/$commit');

  /// The tag and short commit, as shown beside the link.
  String get label => '$tag (${commit.length > 7 ? commit.substring(0, 7) : commit})';
}
