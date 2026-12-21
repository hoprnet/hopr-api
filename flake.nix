{
  description = "hopr-api — common high-level API traits for the HOPR protocol";

  inputs = {
    flake-utils.url = "github:numtide/flake-utils";
    flake-parts.url = "github:hercules-ci/flake-parts";
    rust-overlay.follows = "nix-lib/rust-overlay";
    crane.follows = "nix-lib/crane";

    # HOPR Nix Library (provides flake-utils and reusable build functions)
    nix-lib.url = "github:hoprnet/nix-lib/v2.2.1";
    # nix-lib anchors the heavy pins (nixpkgs, nixpkgs-unstable, rust-overlay, crane) so every
    # hoprnet flake on the same nix-lib release shares them. To bump them, point nix-lib.url at
    # the new release tag, then run `nix flake update nix-lib`.
    nixpkgs.follows = "nix-lib/nixpkgs";
    nixpkgs-unstable.follows = "nix-lib/nixpkgs-unstable";
    pre-commit.url = "github:cachix/git-hooks.nix";
    treefmt-nix.url = "github:numtide/treefmt-nix";
    flake-root.url = "github:srid/flake-root";

    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
    nix-lib.inputs.flake-utils.follows = "flake-utils";
    nix-lib.inputs.flake-parts.follows = "flake-parts";
    nix-lib.inputs.treefmt-nix.follows = "treefmt-nix";
    pre-commit.inputs.nixpkgs.follows = "nixpkgs";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-unstable,
      flake-utils,
      flake-parts,
      rust-overlay,
      nix-lib,
      pre-commit,
      ...
    }@inputs:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        inputs.treefmt-nix.flakeModule
        inputs.flake-root.flakeModule
      ];
      perSystem =
        {
          config,
          lib,
          system,
          ...
        }:
        let
          localSystem = system;
          overlays = [
            (import rust-overlay)
          ];
          pkgs = import nixpkgs { inherit localSystem overlays; };
          pkgs-unstable = import nixpkgs-unstable { inherit localSystem overlays; };

          # Import nix-lib for shared Nix utilities
          nixLib = nix-lib.lib.${system};

          # Create all Rust builders for cross-compilation using nix-lib
          builders = nixLib.mkRustBuilders {
            inherit localSystem;
            rustToolchainFile = ./rust-toolchain.toml;
          };

          hoprApiPackages = import ./nix/packages/hopr-api.nix {
            inherit
              builders
              nixLib
              pkgs
              self
              lib
              ;
          };

          # Load nightly toolchain from file for rustfmt
          nightlyToolchain = pkgs.rust-bin.selectLatestNightlyWith (
            toolchain:
            toolchain.minimal.override {
              extensions = [ "rustfmt" ];
            }
          );

          # Wrapper for rustfmt to fix macOS dylib loading issue
          rustfmtWrapper = pkgs.writeShellScriptBin "rustfmt" ''
            export DYLD_LIBRARY_PATH="${nightlyToolchain}/lib:$DYLD_LIBRARY_PATH"
            exec "${nightlyToolchain}/bin/rustfmt" "$@"
          '';

          # pre-commit in nixpkgs bundles heavyweight test-only
          # dependencies (dotnet-sdk, nodejs, go, coursier, …) into
          # nativeBuildInputs via its preCheck string interpolation,
          # even though doCheck is already false on Darwin.  Filter
          # them out so `direnv allow` / `nix develop` doesn't have
          # to build dotnet from source.
          pre-commit-lightweight = pkgs.pre-commit.overridePythonAttrs {
            nativeCheckInputs = [ ];
            doCheck = false;
            doInstallCheck = false;
            dontUsePytestCheck = true;
            preCheck = "";
            postCheck = "";
          };

          pre-commit-check = pre-commit.lib.${system}.run {
            src = ./.;
            package = pre-commit-lightweight;
            hooks = {
              treefmt.enable = false;
              treefmt.package = config.treefmt.build.wrapper;
              check-executables-have-shebangs.enable = true;
              check-shebang-scripts-are-executable.enable = true;
              check-case-conflicts.enable = true;
              check-symlinks.enable = true;
              check-merge-conflicts.enable = true;
              check-added-large-files.enable = true;
              commitizen.enable = true;
              sync-copilot-instructions = {
                enable = true;
                name = "Sync .claude/ instructions to Copilot files";
                entry = "bash .github/scripts/sync-copilot-instructions.sh";
                files = "(\\.claude/INSTRUCTIONS\\.md|\\.claude/rust\\.md)";
                language = "system";
                pass_filenames = false;
              };
              renovate-config-validator = {
                enable = true;
                name = "Renovate config validator";
                entry = "${pkgs.renovate}/bin/renovate-config-validator";
                files = "renovate\\.json$";
                language = "system";
                pass_filenames = true;
              };
              actionlint.enable = true;
              pinact = {
                enable = true;
                name = "pinact";
                description = "Check GitHub Action refs are SHA-pinned and resolvable";
                entry = "${pkgs.writeShellScript "pinact-check" ''
                  token="''${GITHUB_TOKEN:-$(${pkgs.gh}/bin/gh auth token 2>/dev/null || true)}"
                  if [ -z "$token" ]; then
                    echo "pinact: skipping — no GITHUB_TOKEN and gh not authenticated" >&2
                    exit 0
                  fi
                  export GITHUB_TOKEN="$token"
                  exec ${pkgs.pinact}/bin/pinact run --check
                ''}";
                files = "^\\.github/workflows/.*\\.ya?ml$";
                language = "system";
                pass_filenames = false;
              };
              dependabot-validator = {
                enable = true;
                name = "Dependabot config validator";
                entry = "${pkgs.check-jsonschema}/bin/check-jsonschema --builtin-schema vendor.dependabot";
                files = "\\.github/dependabot\\.yml$";
                language = "system";
                pass_filenames = true;
              };
            };
          };

          devShell = nixLib.mkDevShell {
            rustToolchainFile = ./rust-toolchain.toml;
            shellName = "hopr-api Development";
            treefmtWrapper = config.treefmt.build.wrapper;
            treefmtPrograms = pkgs.lib.attrValues config.treefmt.build.programs;
            extraPackages = with pkgs; [
              gh
              pkgs-unstable.cargo-audit
              cargo-machete
              # From unstable: cargo-release 1.1.7 needs rustc 1.97, release-26.05 ships 1.95.
              pkgs-unstable.cargo-release
              cargo-shear
              cargo-insta
            ];
            shellHook = ''
              # Runner-provided Nix binaries must not load libraries from this
              # shell's newer glibc closure.
              _hopr_ld_library_path="''${LD_LIBRARY_PATH-}"
              unset LD_LIBRARY_PATH

              export GITHUB_TOKEN="''${GITHUB_TOKEN:-$(gh auth token 2>/dev/null || true)}"
              ${pre-commit-check.shellHook}

              if [ -n "$_hopr_ld_library_path" ]; then
                export LD_LIBRARY_PATH="$_hopr_ld_library_path"
              else
                unset LD_LIBRARY_PATH
              fi
              unset _hopr_ld_library_path
            '';
          };

          ciShell = nixLib.mkDevShell {
            rustToolchainFile = ./rust-toolchain.toml;
            shellName = "hopr-api CI";
            treefmtWrapper = config.treefmt.build.wrapper;
            treefmtPrograms = pkgs.lib.attrValues config.treefmt.build.programs;
            extraPackages = with pkgs; [
              pkgs-unstable.cargo-audit
              cargo-machete
              pkgs-unstable.cargo-release
              cargo-shear
              zizmor
            ];
          };

          run-check = nixLib.mkCheckApp { inherit system; };
          run-audit = nixLib.mkAuditApp {
            rustToolchainFile = ./rust-toolchain.toml;
          };
          run-semver-checks = nixLib.mkSemverChecksApp {
            rustToolchain = pkgs.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml;
          };
        in
        {
          treefmt = {
            inherit (config.flake-root) projectRootFile;

            settings.global.excludes = [
              "**/*.id"
              "**/.cargo-ok"
              "**/.gitignore"
              ".editorconfig"
              ".gitattributes"
              "LICENSE"
              "target/*"
            ];

            programs.shfmt.enable = true;
            settings.formatter.shfmt.includes = [
              "*.sh"
            ];

            programs.yamlfmt.enable = true;
            settings.formatter.yamlfmt.includes = [
              ".github/labeler.yml"
              ".github/workflows/*.yaml"
            ];
            settings.formatter.yamlfmt.settings = {
              formatter.type = "basic";
              formatter.max_line_length = 120;
              formatter.trim_trailing_whitespace = true;
              formatter.scan_folded_as_literal = true;
              formatter.include_document_start = true;
            };

            programs.prettier.enable = true;
            settings.formatter.prettier.includes = [
              "*.md"
              "*.json"
            ];
            settings.formatter.prettier.excludes = [
              "*.yml"
              "*.yaml"
            ];
            programs.rustfmt.enable = true;
            programs.nixfmt.enable = true;
            programs.taplo.enable = true;

            settings.formatter.rustfmt = {
              command = "${rustfmtWrapper}/bin/rustfmt";
            };
          };

          checks = {
            inherit (hoprApiPackages)
              check
              clippy
              doc
              deny
              test-doc
              ;
          };

          apps = {
            check = run-check;
            audit = run-audit;
            semver-checks = run-semver-checks // {
              meta.description = "Check the public API against the last published release";
            };
          };

          packages = hoprApiPackages // {
            inherit pre-commit-check;
          };

          devShells.default = devShell;
          devShells.ci = ciShell;

          formatter = config.treefmt.build.wrapper;
        };
      # platforms which are supported as build environments
      # x86_64-darwin is not listed: nixpkgs-unstable and git-hooks.nix no longer support it.
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
    };
}
