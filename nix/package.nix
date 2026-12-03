# LANraragi built from this repository.
# Called from flake.nix with the flake's Perl environment and source tree.
{
  lib,
  buildNpmPackage,
  importNpmLock,
  makeBinaryWrapper,
  writeShellScript,
  ghostscript,
  libarchive,
  redis,
  perlEnv,
  runtimeLibs,
  src,
}:

let
  version = (lib.importJSON (src + "/package.json")).version;
  libPath = lib.makeLibraryPath runtimeLibs;

  # LANraragi reads and writes files relative to its own directory (logs, temp files, lrr.conf),
  # so it can't run from the read-only store. This launcher keeps a copy of the application in the
  # current directory, which should be a dedicated state directory, and runs it from there.
  launcher = writeShellScript "lanraragi-launcher" ''
    set -eu
    app="$1"
    shift

    if [ "$(cat .lanraragi-app 2>/dev/null || true)" != "$app" ]; then
      copied="lib public script locales templates tools package.json"
      if [ ! -e .lanraragi-app ]; then
        for path in $copied; do
          if [ -e "$path" ]; then
            echo "lanraragi: $PWD already contains $path, which wasn't installed by this launcher." >&2
            echo "lanraragi: run it from an empty state directory instead." >&2
            exit 1
          fi
        done
      fi

      # Plugins installed from the web interface live inside lib/ and are replaced along with it
      rm -rf $copied
      for path in $copied; do cp -r --no-preserve=mode "$app/$path" .; done
      [ -e lrr.conf ] || cp --no-preserve=mode "$app"/lrr.conf .
      echo "$app" > .lanraragi-app
    fi

    exec perl script/launcher.pl -f script/lanraragi "$@"
  '';
in
buildNpmPackage {
  pname = "lanraragi";
  inherit version src;

  # Read package-lock.json directly, so there's no npm dependency hash to keep updated
  npmDeps = importNpmLock { npmRoot = src; };
  npmConfigHook = importNpmLock.npmConfigHook;

  nativeBuildInputs = [
    perlEnv
    makeBinaryWrapper
    redis # tools/install.pl checks that a Redis server is available
  ];
  buildInputs = [ libarchive ]; # tools/install.pl checks for archive.h

  # node_modules is provided by npmConfigHook (the build has no network access), so install.pl is told to
  # skip `npm ci` and only bundles/copies assets
  buildPhase = ''
    runHook preBuild
    LRR_SKIP_NPM_CI=1 perl ./tools/install.pl install-front
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    export HOME="$TMPDIR" LD_LIBRARY_PATH="${libPath}"
    # plugins.t queries live websites, which the build sandbox can't reach.
    # Run it from the dev shell instead: prove -l tests/plugins.t
    prove -l $(find tests -name '*.t' ! -path tests/plugins.t | sort)
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall

    app="$out/share/lanraragi"
    mkdir -p "$app/tools"
    cp -r lib public script locales templates package.json lrr.conf "$app"
    cp tools/openapi.yaml "$app/tools/"

    makeWrapper ${launcher} "$out/bin/lanraragi" \
      --add-flags "$app" \
      --prefix PATH : ${
        lib.makeBinPath [
          perlEnv
          ghostscript
        ]
      } \
      --prefix LD_LIBRARY_PATH : "${libPath}"

    runHook postInstall
  '';

  meta = {
    description = "Web application for archival and reading of manga/doujinshi";
    homepage = "https://github.com/Difegue/LANraragi";
    license = lib.licenses.mit;
    mainProgram = "lanraragi";
    platforms = lib.platforms.linux;
  };
}
