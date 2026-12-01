import 'package:flutter/foundation.dart';
import 'package:spotiflac/utils/desktop_platform.dart';

class AppInfo {
  static const String version = '5.2.7';
  static const String buildNumber = '166';

  static const String gitCommit = String.fromEnvironment('GIT_COMMIT');
  static String get shortGitCommit =>
      gitCommit.length > 8 ? gitCommit.substring(0, 8) : gitCommit;

  /// The version shown to people; desktop builds are still in beta.
  static String get displayVersion => versionLabel();

  @visibleForTesting
  static String versionLabel({bool debug = kDebugMode, bool? desktop}) {
    if (debug) return 'Internal';
    return desktop ?? isDesktopPlatform ? '$version (beta)' : version;
  }

  static const String appName = 'HiFi Player';
  static const String websiteHost = 'atharvar.in';
  static const String websiteUrl = 'https://$websiteHost';
  static const String license = 'LGPL-3.0-only';
  // LGPL: keep the original author's notice alongside this fork's.
  static const String copyright =
      '© 2026 Atharva Shirke · Based on SpotiFLAC © 2026 Zarz Eleutherius';

  static const String mobileAuthor = 'Atharva7887';

  // Updates, announcements and issue links come from this fork, never from
  // the official SpotiFLAC repository.
  static const String githubRepo = String.fromEnvironment(
    'SPOTIFLAC_GITHUB_REPO',
    defaultValue: 'Atharva7887/spotiflac',
  );
  static const String githubUrl = 'https://github.com/$githubRepo';

  /// All platform packages are published alongside the source.
  static const String desktopGithubRepo = String.fromEnvironment(
    'SPOTIFLAC_DESKTOP_GITHUB_REPO',
    defaultValue: 'Atharva7887/spotiflac',
  );
  static const String remoteConfigApiUrl = String.fromEnvironment(
    'SPOTIFLAC_CONFIG_URL',
    defaultValue:
        'https://raw.githubusercontent.com/Atharva7887/spotiflac/main/config/app.json',
  );

  /// Enable only after registering and configuring your own Discord application.
  static const bool discordEnabled = bool.fromEnvironment(
    'SPOTIFLAC_DISCORD_ENABLED',
  );
}
