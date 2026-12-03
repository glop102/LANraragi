{
  description = "LANraragi: package and development environment";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      # Only tried on Linux
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # Perl with every module from tools/cpanfile (plus the Linux extra tools/install.pl adds),
      # and with the code formatting and linting tools for the dev shell
      mkPerl =
        pkgs: dev:
        let
          pp = pkgs.perlPackages;

          # Not packaged in nixpkgs
          SemVer = pp.buildPerlModule {
            pname = "SemVer";
            version = "0.10.0";
            src = pkgs.fetchurl {
              url = "mirror://cpan/authors/id/D/DW/DWHEELER/SemVer-v0.10.0.tar.gz";
              hash = "sha256-jAriCFuniobqefYl5+UcotGs4SfPiM28UkPRudFTEBY=";
            };
          };

          # nixpkgs ships older versions than the cpanfile asks for
          CryptPassphrase = pp.buildPerlPackage {
            pname = "Crypt-Passphrase";
            version = "0.024";
            src = pkgs.fetchurl {
              url = "mirror://cpan/authors/id/L/LE/LEONT/Crypt-Passphrase-0.024.tar.gz";
              hash = "sha256-bPnN+2m+Y4KHS9A96RliPtpf1k+jpPUoeCRElzh67Qg=";
            };
            propagatedBuildInputs = [ pp.CryptSysRandom ];
          };
          CryptPassphraseBcrypt = pp.buildPerlPackage {
            pname = "Crypt-Passphrase-Bcrypt";
            version = "0.009";
            src = pkgs.fetchurl {
              url = "mirror://cpan/authors/id/L/LE/LEONT/Crypt-Passphrase-Bcrypt-0.009.tar.gz";
              hash = "sha256-Qa+kxVSpYhNorSoi4R/2bzuAQA7YHPJ93jTrjAlyu5E=";
            };
            propagatedBuildInputs = [
              pp.CryptBcrypt
              CryptPassphrase
            ];
          };
        in
        pkgs.perl.withPackages (
          p:
          with p;
          [
            locallib
            Redis
            Encode
            ArchiveLibarchiveExtract
            ArchiveLibarchivePeek
            ArchiveZip
            DigestSHA
            ListMoreUtils
            SortNaturally
            CryptPassphrase
            CryptPassphraseBcrypt
            FileReadBackwards
            URI
            CompressZlib
            TestHarness
            TestMockObject
            TestTrap
            TestDeep
            TestMockModule
            Mojolicious
            MojoliciousPluginTemplateToolkit
            MojoliciousPluginRenderFile
            MojoliciousPluginOpenAPI
            MojoliciousPluginStatus
            JSONValidator
            IOSocketSocks
            IOSocketSSL
            CpanelJSONXS
            Minion
            MinionBackendRedis
            ProcSimple
            ParallelLoops
            MCE
            MCEShared
            FileChangeNotify
            ModulePluggable
            SemVer
            TimeLocal
            YAMLPP
            StringSimilarity
            LocaleMaketext
            LocaleMaketextLexicon
            CHI
            CacheFastMmap
            FFIPlatypus
            ImageMagick # PerlMagick, fallback resizer and used by the resizer tests
            ConfigAutoConf
            NetDNSNative
            LinuxInotify2
          ]
          ++ pkgs.lib.optionals dev [
            PerlTidy
            PerlCritic
          ]
        );

      # Native libraries loaded at runtime through FFI
      runtimeLibs = pkgs: [
        pkgs.vips
        pkgs.libarchive
      ];

      mkPackage =
        pkgs:
        pkgs.callPackage ./nix/package.nix {
          perlEnv = mkPerl pkgs false;
          runtimeLibs = runtimeLibs pkgs;
          src = self;
        };
    in
    {
      packages = forAllSystems (pkgs: rec {
        lanraragi = mkPackage pkgs;
        default = lanraragi;
      });

      devShells = forAllSystems (
        pkgs:
        let
          libPath = pkgs.lib.makeLibraryPath (runtimeLibs pkgs);

          # Start a Redis matching lrr.conf, with its data under ./temp (gitignored)
          lrr-redis = pkgs.writeShellApplication {
            name = "lrr-redis";
            runtimeInputs = [ pkgs.redis ];
            text = ''
              dir="''${PWD}/temp/redis"
              mkdir -p "$dir"
              if redis-cli -h 127.0.0.1 -p 6379 ping >/dev/null 2>&1; then
                echo "Redis is already running on 127.0.0.1:6379"
                exit 0
              fi
              redis-server --bind 127.0.0.1 --port 6379 --dir "$dir" \
                --daemonize yes --pidfile "$dir/redis.pid" --logfile "$dir/redis.log"
              echo "Redis started on 127.0.0.1:6379 (data in $dir). Stop it with: redis-cli shutdown"
            '';
          };
        in
        {
          default = pkgs.mkShell {
            packages = [
              (mkPerl pkgs true)
              pkgs.redis
              pkgs.nodejs
              pkgs.libarchive
              pkgs.vips
              lrr-redis
            ];

            # FFI::CheckLib (libvips) and Archive::Libarchive look libraries up at runtime
            LD_LIBRARY_PATH = libPath;

            shellHook = ''
              echo "LANraragi dev shell"
              echo "  prove -l -r tests/        run the test suite"
              echo "  lrr-redis                 start a local Redis matching lrr.conf"
              echo "  npm run lanraragi-installer install-front   fetch frontend deps (first run only)"
              echo "  npm run dev-server        start LANraragi in development mode"
            '';
          };
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
