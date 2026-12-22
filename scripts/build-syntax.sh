#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="$1"
cache=.build/syntax
mkdir -p "$cache" "$output/queries" "$output/licenses"
while read -r name repository revision; do
  checkout="$cache/$name"
  if [[ ! -d "$checkout/.git" ]]; then
    git init -q "$checkout"
    git -C "$checkout" remote add origin "https://github.com/$repository.git"
  fi
  if [[ "$(git -C "$checkout" rev-parse HEAD 2>/dev/null)" != "$revision" ]]; then
    git -C "$checkout" fetch -q --depth 1 origin "$revision"
    git -C "$checkout" checkout -q --detach FETCH_HEAD
  fi
  for license in "$checkout"/LICENSE*; do
    [[ -f "$license" ]] && cp "$license" "$output/licenses/$name-$(basename "$license")"
  done
done < scripts/syntax-revisions.txt

# These upstream repositories publish their generated parsers in release archives.
while read -r name crate version checksum; do
  archive="$cache/$name.crate"
  generated="$cache/$name-$version"
  if [[ ! -f "$generated/src/parser.c" ]]; then
    if [[ ! -f "$archive" ]]; then
      curl -fsSL "https://static.crates.io/crates/$crate/$crate-$version.crate" -o "$archive.download"
      mv "$archive.download" "$archive"
    fi
    printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 -c -
    mkdir -p "$generated"
    tar -xzf "$archive" -C "$generated" --strip-components=1
  fi
done <<'CRATES'
sql tree-sitter-sequel 0.3.13 711e236e1ae0708f911d8413c3b5656f522416cba683ea91589aebc49eda1b5a
swift tree-sitter-swift 0.7.1 4ef216011c3e3df4fa864736f347cb8d509b1066cf0c8549fb1fd81ac9832e59
CRATES

runtime="$cache/tree-sitter/lib"
flags=(-arch arm64 -mmacosx-version-min=13.0 -O2 -I"$runtime/include")
objects=()
compile() {
  local object="$cache/$1.o" source="$2"
  shift 2
  xcrun clang "${flags[@]}" "$@" -c "$source" -o "$object"
  objects+=("$object")
}
compile runtime "$runtime/src/lib.c" -I"$runtime/src"
compile bridge Sources/Syntax/Syntax.c

for language in python javascript typescript tsx json bash swift yaml toml html css c cpp sql; do
  checkout="$cache/$language"
  src="$checkout/src"
  case "$language" in
    swift) src="$cache/swift-0.7.1/src" ;;
    sql) src="$cache/sql-0.3.13/src" ;;
    typescript|tsx) checkout="$cache/typescript"; src="$checkout/$language/src" ;;
  esac
  compile "$language-parser" "$src/parser.c" -I"$src"
  if [[ -f "$src/scanner.c" ]]; then
    compile "$language-scanner" "$src/scanner.c" -I"$src"
  fi
  query="$output/queries/$language.scm"
  case "$language" in
    json) cp Sources/Syntax/json.scm "$query" ;;
    cpp) cat "$cache/c/queries/highlights.scm" "$checkout/queries/highlights.scm" > "$query" ;;
    typescript|tsx)
      cat "$cache/javascript/queries/highlights.scm" "$checkout/queries/highlights.scm" > "$query"
      if [[ "$language" == tsx ]]; then cat "$cache/javascript/queries/highlights-jsx.scm" >> "$query"; fi ;;
    javascript)
      cat "$checkout/queries/highlights.scm" "$checkout/queries/highlights-jsx.scm" > "$query" ;;
    *) cp "$checkout/queries/highlights.scm" "$query" ;;
  esac
done
xcrun clang "${flags[@]}" -dynamiclib "${objects[@]}" -o "$output/MarkViewSyntax.dylib"
