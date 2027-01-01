/// Same as in pubspec.yaml (checked by a test). An older number can be given
/// when building, to try out updating.
const appVersion = String.fromEnvironment('KODIX_VERSION', defaultValue: '0.13.0');

/// Where new versions come from.
const updateRepository = 'jiraiya78/kodix';

/// Artwork and descriptions come with this key when it is given at build time.
/// Published versions have none; viewers enter their own in Settings.
const builtInTmdbKey = String.fromEnvironment('TMDB_KEY');
