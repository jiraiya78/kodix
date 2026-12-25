#!/bin/bash
# Builds a release and, with --publish, puts it on GitHub, where every Kodix finds it.
#   tool/release.sh [--publish "What is new"]      (Git Bash, from the app folder)
# First raise the version in pubspec.yaml and lib/data/version.dart, run the tests, commit and push.
# FLUTTER=<path of flutter> when it is not on PATH.
# TMDB_SECRET=<json file with TMDB_KEY>: makes sure that this key is in none of the files.
set -eo pipefail
flutter=${FLUTTER:-flutter}
version=$(sed -n 's/^version: \([0-9.]*\)+.*/\1/p' pubspec.yaml)
grep -q "defaultValue: '$version'" lib/data/version.dart || { echo "lib/data/version.dart has another version"; exit 1; }
out=build/release/$version
rm -rf "$out"; mkdir -p "$out"
"$flutter" build windows --release </dev/null
"$flutter" build apk --release --target-platform android-arm,android-arm64 </dev/null
cp build/app/outputs/flutter-apk/app-release.apk "$out/Kodix-$version.apk"
KODIX_ARM64_ONLY=1 "$flutter" build apk --release --target-platform android-arm64 </dev/null
cp build/app/outputs/flutter-apk/app-release.apk "$out/Kodix-$version-arm64.apk"
(cd build/windows/x64/runner/Release && /c/Windows/System32/tar.exe -a -cf "$(cygpath -w "$OLDPWD/$out/Kodix-$version-windows.zip")" *)
python -I - "$out" "${TMDB_SECRET:-}" <<'P'
import io, json, pathlib, sys, zipfile
key = json.load(open(sys.argv[2]))['TMDB_KEY'].encode() if sys.argv[2] else None
for f in sorted(pathlib.Path(sys.argv[1]).iterdir()):
    z = zipfile.ZipFile(f)
    for n in z.namelist():
        if key and key in z.read(n):
            sys.exit(f'{f.name}: {n} contains the private TMDB key')
    print(f.name, f.stat().st_size, 'key checked' if key else 'KEY NOT CHECKED')
P
if [ "$1" = --publish ]; then
  gh release create "v$version" "$out"/* --title "Kodix $version" --notes "${2:?Say what is new}"
fi
