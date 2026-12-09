# Shared installer for the Swift GUI build scripts.

build_macos_app() (
  app="$1"
  module_cache="$2"
  assemble_bundle="$3"
  helper_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
  app_dir="$(dirname -- "$app")"
  mkdir -p -- "$app_dir"
  app_dir="$(cd -- "$app_dir" && pwd -P)"
  app="$app_dir/$(basename -- "$app")"
  staging="$(mktemp -d "$app_dir/.macos-app-build.XXXXXX")"
  replacement="$staging/new.app"
  previous="$staging/previous.app"
  lock="$app.build-lock"
  locked=""
  restart=""
  installed=""

  cleanup() {
    if [[ -d "$previous" && -z "$installed" ]]; then
      if [[ -e "$app" || -L "$app" ]] || ! mv -- "$previous" "$app"; then
        printf 'Previous application preserved at %s\n' "$previous" >&2
        rmdir -- "$lock"
        return
      fi
      if [[ "$restart" == restart ]]; then open -g "$app" || true; fi
    fi
    if [[ -n "$locked" ]]; then rmdir -- "$lock"; fi
    rm -rf -- "$staging"
  }
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  "$assemble_bundle" "$replacement" "$staging"
  codesign --force --sign - "$replacement"
  codesign --verify --strict "$replacement"

  if ! mkdir -- "$lock"; then
    printf 'Could not lock the installation path: %s\n' "$app" >&2
    exit 1
  fi
  locked=1
  if [[ -e "$app" || -L "$app" ]]; then
    identifier="$(plutil -extract CFBundleIdentifier raw "$replacement/Contents/Info.plist")"
    if [[ -L "$app" || ! -d "$app" ]] ||
      [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null)" != "$identifier" ]]; then
      printf 'Refusing to replace a bundle other than %s at %s\n' "$identifier" "$app" >&2
      exit 1
    fi
    restart="$(swift -module-cache-path "$module_cache" "$helper_dir/macos-app-stop.swift" "$app" "$identifier")"
    mv -- "$app" "$previous"
  fi
  mv -- "$replacement" "$app"
  installed=1
  if [[ "$restart" == restart ]]; then open -g "$app"; fi
  echo "built: $app"
)
