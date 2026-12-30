#!/usr/bin/env bash
# Vendors llama-server + every Homebrew dylib AND ggml Metal/CPU backend plugins (.so)
# into Scripts/{bin,lib} so the binary is 100% portable to ANY Apple Silicon Mac (M1/M2/M3/M4)
# with ZERO Homebrew installation required.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN_DIR="$ROOT/Scripts/bin"
LIB_DIR="$ROOT/Scripts/lib"
mkdir -p "$BIN_DIR" "$LIB_DIR"

# If Scripts/bin/llama-server is already a self-contained static Metal build (e.g. atomic-engine
# built with -DBUILD_SHARED_LIBS=OFF -DGGML_METAL_EMBED_LIBRARY=ON) and no explicit override was passed,
# preserve it instead of overwriting it with an older Homebrew dynamic build.
PRESERVE_STATIC_PRIMARY=0
if [[ -z "${LOCALMIND_LLAMA_SERVER:-}" && -x "$BIN_DIR/llama-server" ]]; then
  if ! otool -L "$BIN_DIR/llama-server" | awk 'NR>1 {print $1}' | grep -qvE '^(/System/|/usr/lib/)'; then
    codesign --force --sign - "$BIN_DIR/llama-server" 2>/dev/null || true
    echo "Motor estático autónomo detectado y preservado: $BIN_DIR/llama-server"
    PRESERVE_STATIC_PRIMARY=1
  fi
fi

SOURCE="${LOCALMIND_LLAMA_SERVER:-$(command -v llama-server || true)}"
if [[ -z "$SOURCE" && "$PRESERVE_STATIC_PRIMARY" == "0" ]]; then
  echo "llama-server no encontrado. Instálalo con: brew install llama.cpp" >&2
  exit 1
fi

if [[ "$PRESERVE_STATIC_PRIMARY" == "0" ]]; then
  cp -f "$SOURCE" "$BIN_DIR/llama-server"
  chmod 755 "$BIN_DIR/llama-server"
fi

NEXT_SOURCE="${LOCALMIND_LLAMA_NEXT_SERVER:-$(command -v llama-server || true)}"
if [[ -n "$NEXT_SOURCE" ]]; then
  cp -f "$NEXT_SOURCE" "$BIN_DIR/llama-server-next"
  chmod 755 "$BIN_DIR/llama-server-next"
elif [[ ! -x "$BIN_DIR/llama-server-next" ]]; then
  echo "Aviso: llama-server-next no quedó vendorizado; MiniCPM no estará disponible sin Homebrew." >&2
fi

# --- recursive Homebrew dylib vendoring -------------------------------------
resolve_lib() {
  local target="$1"
  otool -L "$target" | awk 'NR>1 {print $1}' | while read -r dep; do
    local base
    base="$(basename "$dep")"
    case "$dep" in
      /System/*|/usr/lib/*|@executable_path/*) continue ;;
    esac

    local real=""
    if [[ -f "$dep" ]]; then
      real="$dep"
    else
      for dir in /opt/homebrew/opt/*/lib /opt/homebrew/lib /opt/homebrew/Cellar/*/*/lib; do
        [[ -f "$dir/$base" ]] && real="$dir/$base" && break
      done
    fi
    [[ -z "$real" ]] && continue

    if [[ ! -f "$LIB_DIR/$base" ]]; then
      cp -f "$real" "$LIB_DIR/$base"
      chmod 755 "$LIB_DIR/$base"
      install_name_tool -id "@rpath/$base" "$LIB_DIR/$base" 2>/dev/null || true
      install_name_tool -add_rpath "@loader_path" "$LIB_DIR/$base" 2>/dev/null || true
      resolve_lib "$LIB_DIR/$base"
    fi

    install_name_tool -change "$dep" "@rpath/$base" "$target" 2>/dev/null || true
  done
}

for engine_bin in "$BIN_DIR/llama-server" "$BIN_DIR/llama-server-next"; do
  if [[ -f "$engine_bin" ]]; then
    resolve_lib "$engine_bin"
    install_name_tool -add_rpath "@loader_path/../lib" "$engine_bin" 2>/dev/null || true
  fi
done

# --- vendor ggml runtime backend plugins (.so for Metal, BLAS, M1, M2/M3, M4) ---
for ggml_dir in /opt/homebrew/opt/ggml/libexec /opt/homebrew/Cellar/ggml/*/libexec; do
  [[ -d "$ggml_dir" ]] || continue
  for plugin in "$ggml_dir"/libggml-*.so; do
    [[ -f "$plugin" ]] || continue
    pbase="$(basename "$plugin")"
    cp -f "$plugin" "$BIN_DIR/$pbase"
    chmod 755 "$BIN_DIR/$pbase"
    resolve_lib "$BIN_DIR/$pbase"
    install_name_tool -add_rpath "@loader_path/../lib" "$BIN_DIR/$pbase" 2>/dev/null || true
  done
  break
done

# Re-sign ad-hoc so macOS runs relocated Mach-O binaries cleanly on any Mac.
for f in "$LIB_DIR"/*.dylib "$BIN_DIR"/*.so "$BIN_DIR/llama-server" "$BIN_DIR/llama-server-next"; do
  [[ -f "$f" ]] && codesign --force --sign - "$f" 2>/dev/null || true
done

echo "Vendorizado portable (M1/M2/M3/M4 + Metal): $BIN_DIR/llama-server"
ls -1 "$BIN_DIR" "$LIB_DIR"
