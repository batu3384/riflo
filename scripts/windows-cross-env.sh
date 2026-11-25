# Windows x86_64-pc-windows-msvc cross-compile ortamı (macOS host).
# Kullanım: source scripts/windows-cross-env.sh && cargo check -p riflo-host-win --target x86_64-pc-windows-msvc --features net-session
# Kurulum: brew/llvm gerektirmez — shim'ler ~/.local/share/xwin-shims altında:
#   clang-cl -> Xcode clang (argv[0] ile cl driver modu), llvm-lib -> rustup llvm-tools llvm-ar
# CRT/SDK: xwin (~/.cache/xwin) — bir kez: cargo install xwin && xwin --accept-license splat --output ~/.cache/xwin
export PATH="$HOME/.local/share/xwin-shims:$PATH"
export CPATH="$HOME/.cache/xwin/crt/include:$HOME/.cache/xwin/sdk/include/ucrt:$HOME/.cache/xwin/sdk/include/um:$HOME/.cache/xwin/sdk/include/shared"
export CC_x86_64_pc_windows_msvc="clang-cl"
export AR_x86_64_pc_windows_msvc="llvm-lib"
