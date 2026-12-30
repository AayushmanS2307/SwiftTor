#!/usr/bin/env bash
set -euo pipefail

# Safe signing and packaging helper for SwiftTor (macOS 15 & macOS 26).
#
# Safety guarantees:
#   - Never invents, hardcodes, or bypasses Apple signing credentials.
#   - Refuses to proceed unless --team <TEAM_ID> (or DEVELOPMENT_TEAM) is provided,
#     or the caller explicitly opts into --unsigned.
#   - Never prints personal emails, private keys, certificates, or passphrases.
#   - Never generates or trusts TLS certificates automatically (use --tls-cert-help
#     to print copy-pasteable openssl instructions for local development).
#
# Examples:
#   ./scripts/sign-and-package.sh --team AB12CD34EF --all
#   DEVELOPMENT_TEAM=AB12CD34EF ./scripts/sign-and-package.sh --macos26 --identity "Apple Development"
#   ./scripts/sign-and-package.sh --unsigned --macos26
#   ./scripts/sign-and-package.sh --tls-cert-help

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

TEAM_ID="${DEVELOPMENT_TEAM:-}"
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
CONFIGURATION="Release"
UNSIGNED=0
DRY_RUN=0
ALLOW_PROVISIONING_UPDATES=0

BUILD_MAC15=0
BUILD_MAC26=0
ANY_TARGET=0

usage() {
  cat <<'EOF'
Usage: scripts/sign-and-package.sh [signing options] [targets] [misc]

Signing options:
  --team <TEAM_ID>              Apple Developer Team ID (10 uppercase alphanumeric chars).
                                Also accepted via env var DEVELOPMENT_TEAM.
  --identity <IDENTITY>         Optional code signing identity (e.g. "Apple Development"
                                or "Developer ID Application: ...").
                                Also accepted via env var CODESIGN_IDENTITY.
  --unsigned                    Explicitly build/package without a Developer Team
                                (macOS ad-hoc "-").
  --allow-provisioning-updates  Pass -allowProvisioningUpdates to xcodebuild (signed mode only).

Target flags (specify one or more, or --all):
  --macos15                     Build SwiftTor-macOS15.app (+ 4 embedded .appex plugins)
  --macos26                     Build SwiftTor-macOS26.app (+ 4 embedded .appex plugins)
  --all                         Run --macos15 and --macos26

Misc options:
  --configuration <Config>      Build configuration: Release (default) or Debug
  --dry-run                     Validate inputs and print planned commands without building
  --tls-cert-help               Print local dev self-signed PKCS#12 (.p12) openssl commands
  -h, --help                    Show this help message

Notes:
  - For Developer ID notarization and stapling after signed macOS builds, see
    scripts/release-notarize.sh.
  - For full Xcode App Group, iCloud KV, extension activation, browser extension,
    and TLS instructions, see docs/SIGNING_AND_EXTENSIONS.md.
EOF
}

print_tls_cert_help() {
  cat <<'EOF'
Local Development Self-Signed PKCS#12 (.p12) TLS Certificate Helper
=================================================================
These commands are PRINTED ONLY — this script does NOT create, install, or trust
any certificate or key. Never commit *.key, *.pem, *.crt, or *.p12 files to git.

1) Create a local git-untracked directory (adjust path as preferred):
     mkdir -p "$HOME/.config/swifttor/tls"
     chmod 700 "$HOME/.config/swifttor/tls"

2) Generate a self-signed certificate with SANs for localhost/127.0.0.1
   (replace 192.168.1.50 with your Mac's LAN IP or remove it if unused):
     openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
       -sha256 -days 365 -nodes \
       -keyout "$HOME/.config/swifttor/tls/swifttor-dev.key" \
       -out "$HOME/.config/swifttor/tls/swifttor-dev.crt" \
       -subj "/CN=SwiftTor Local Dev" \
       -addext "subjectAltName=DNS:localhost,IP:127.0.0.1,IP:192.168.1.50" \
       -addext "basicConstraints=critical,CA:FALSE" \
       -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
       -addext "extendedKeyUsage=serverAuth"

3) Export the certificate + private key as a password-protected PKCS#12 bundle
   (openssl will prompt interactively for the export passphrase — avoid passing
   secrets directly on the command line or storing them in shell history):
     openssl pkcs12 -export \
       -inkey "$HOME/.config/swifttor/tls/swifttor-dev.key" \
       -in "$HOME/.config/swifttor/tls/swifttor-dev.crt" \
       -out "$HOME/.config/swifttor/tls/swifttor-dev.p12"
     chmod 600 "$HOME/.config/swifttor/tls/swifttor-dev.key" \
               "$HOME/.config/swifttor/tls/swifttor-dev.p12"

4) Configure SwiftTor:
   - Point LocalRESTServer TLS certificate path to swifttor-dev.p12
     (Settings -> Automation -> TLS, or EngineSettings.restUseTLS /
     restTLSCertPath / restTLSPassphrase; passphrase is stored in macOS Keychain).
   - This certificate is NOT auto-trusted. See docs/SIGNING_AND_EXTENSIONS.md
     for manual macOS trust steps, or use Tailscale (recommended alternative
     with zero self-signed certificate management).
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

run_cmd() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run]'
    for arg in "$@"; do
      printf ' %q' "$arg"
    done
    printf '\n'
    return 0
  fi
  "$@"
}

validate_team_id() {
  local tid="$1"
  if ! printf '%s' "$tid" | grep -Eq '^[A-Z0-9]{10}$'; then
    die "Invalid Team ID '$tid'. Expected exactly 10 uppercase alphanumeric characters (e.g. from Xcode -> Settings -> Accounts or developer.apple.com)."
  fi
  case "$tid" in
    TEAMIDXXXX|YOURTEAMID|XXXXXXXXXX|0000000000|1234567890|ABCDEFGHIJ)
      die "Refusing placeholder Team ID '$tid'. Provide your real Apple Developer Team ID or pass --unsigned."
      ;;
  esac
}

verify_macos_bundle() {
  local app_path="$1"
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] Verify bundle and PlugIns in: $app_path"
    return 0
  fi
  [ -d "$app_path" ] || die "Expected macOS app bundle not found at: $app_path"

  local plugins_dir="$app_path/Contents/PlugIns"
  local appex_count=0
  if [ -d "$plugins_dir" ]; then
    appex_count="$(find "$plugins_dir" -maxdepth 1 -name '*.appex' | wc -l | tr -d ' ')"
  fi
  echo "Embedded extensions found in $app_path: $appex_count"
  if [ "$appex_count" -ne 4 ]; then
    echo "WARNING: Expected 4 embedded .appex plugins, found $appex_count." >&2
  fi

  if [ "$UNSIGNED" -eq 0 ]; then
    echo "Verifying code signature for $app_path..."
    codesign --verify --deep --strict --verbose=2 "$app_path"
    echo "Active signing entitlements summary (main app):"
    codesign -d --entitlements - "$app_path" 2>/dev/null | grep -E 'application-groups|ubiquity-kvstore|app-sandbox|network\.' || true
  else
    echo "Verifying ad-hoc signature for $app_path..."
    codesign --verify --deep --strict "$app_path"
    echo "Unsigned/ad-hoc build complete: $app_path"
    echo "NOTE: App Group, iCloud KV, FinderSync, QuickLook, Share, and Widgets require a signed --team build to activate system-wide."
  fi
}

build_macos_target() {
  local label="$1"
  local scheme="$2"
  local out_subdir="$3"
  local derived_dir="$ROOT_DIR/build/DerivedData-$out_subdir"
  local symroot="$ROOT_DIR/build/$out_subdir"
  local app_path="$symroot/$CONFIGURATION/$scheme.app"

  echo "==> Building $label ($scheme, $CONFIGURATION)..."
  local -a args=(
    xcodebuild
    -project "$ROOT_DIR/AppShell/SwiftTor.xcodeproj"
    -scheme "$scheme"
    -configuration "$CONFIGURATION"
    -derivedDataPath "$derived_dir"
    SYMROOT="$symroot"
  )

  if [ "$UNSIGNED" -eq 1 ]; then
    args+=(
      CODE_SIGN_STYLE=Automatic
      CODE_SIGN_IDENTITY="-"
      DEVELOPMENT_TEAM=""
    )
  else
    args+=(
      DEVELOPMENT_TEAM="$TEAM_ID"
    )
    if [ -n "$SIGN_IDENTITY" ]; then
      args+=(CODE_SIGN_IDENTITY="$SIGN_IDENTITY")
    fi
    if [ "$ALLOW_PROVISIONING_UPDATES" -eq 1 ]; then
      args+=(-allowProvisioningUpdates)
    fi
  fi

  args+=(build)
  run_cmd "${args[@]}"
  verify_macos_bundle "$app_path"
}

# Parse arguments (portable Bash 3.2)
while [ "$#" -gt 0 ]; do
  case "$1" in
    --team)
      [ "$#" -ge 2 ] || die "--team requires a 10-character Apple Developer Team ID."
      TEAM_ID="$2"
      shift 2
      ;;
    --identity)
      [ "$#" -ge 2 ] || die "--identity requires a code signing identity string."
      SIGN_IDENTITY="$2"
      shift 2
      ;;
    --configuration)
      [ "$#" -ge 2 ] || die "--configuration requires Release or Debug."
      CONFIGURATION="$2"
      shift 2
      ;;
    --macos15)
      BUILD_MAC15=1
      ANY_TARGET=1
      shift
      ;;
    --macos26)
      BUILD_MAC26=1
      ANY_TARGET=1
      shift
      ;;
    --all)
      BUILD_MAC15=1
      BUILD_MAC26=1
      ANY_TARGET=1
      shift
      ;;
    --unsigned)
      UNSIGNED=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --allow-provisioning-updates)
      ALLOW_PROVISIONING_UPDATES=1
      shift
      ;;
    --tls-cert-help)
      print_tls_cert_help
      exit 0
      ;;
    -h|--help)
      usage
      echo ""
      echo "Tip: Run with --tls-cert-help for local dev PKCS#12 (.p12) TLS certificate commands."
      exit 0
      ;;
    *)
      die "Unknown option: $1 (run with --help for usage)"
      ;;
  esac
done

case "$CONFIGURATION" in
  Release|Debug) ;;
  *) die "Unsupported --configuration '$CONFIGURATION'. Expected 'Release' or 'Debug'." ;;
esac

if [ "$ANY_TARGET" -eq 0 ]; then
  usage >&2
  die "No target specified. Pass --macos15, --macos26, or --all."
fi

if [ "$UNSIGNED" -eq 1 ] && [ -n "$TEAM_ID" ]; then
  die "Cannot combine --unsigned with --team / DEVELOPMENT_TEAM. Choose one explicitly."
fi

if [ "$UNSIGNED" -eq 1 ] && [ -n "$SIGN_IDENTITY" ]; then
  die "Cannot combine --unsigned with --identity / CODESIGN_IDENTITY."
fi

if [ "$UNSIGNED" -eq 1 ] && [ "$ALLOW_PROVISIONING_UPDATES" -eq 1 ]; then
  die "Cannot combine --unsigned with --allow-provisioning-updates."
fi

if [ "$UNSIGNED" -eq 0 ]; then
  if [ -z "$TEAM_ID" ]; then
    cat >&2 <<'EOF'
ERROR: No Apple Developer Team ID was provided.

This script refuses to invent or bypass signing credentials. To continue:
  1) Find your 10-character Team ID in Xcode -> Settings -> Accounts
     (or at https://developer.apple.com/account under Membership details).
  2) Re-run with:
       ./scripts/sign-and-package.sh --team <TEAM_ID> --all
     or set:
       DEVELOPMENT_TEAM=<TEAM_ID> ./scripts/sign-and-package.sh --macos26
  3) For local ad-hoc macOS builds, explicitly opt in with:
       ./scripts/sign-and-package.sh --unsigned --macos26

For local dev TLS certificate (.p12) setup instructions:
  ./scripts/sign-and-package.sh --tls-cert-help
EOF
    exit 1
  fi
  validate_team_id "$TEAM_ID"
  echo "Signing mode: Team ID configured (no keys, emails, or passphrases logged)."
  if [ -n "$SIGN_IDENTITY" ]; then
    echo "Code signing identity override enabled."
  else
    echo "Code signing identity: Xcode automatic selection."
  fi
else
  echo "Signing mode: EXPLICIT UNSIGNED (--unsigned)"
fi

if [ "$BUILD_MAC15" -eq 1 ]; then
  build_macos_target "macOS 15" "SwiftTor-macOS15" "macOS15"
fi

if [ "$BUILD_MAC26" -eq 1 ]; then
  build_macos_target "macOS 26" "SwiftTor-macOS26" "macOS26"
fi

if [ "$UNSIGNED" -eq 0 ] && { [ "$BUILD_MAC15" -eq 1 ] || [ "$BUILD_MAC26" -eq 1 ]; }; then
  echo ""
  echo "Next step (optional Developer ID distribution): run scripts/release-notarize.sh"
  echo "after exporting DEVELOPER_ID_APP and storing a notarytool keychain profile."
fi
