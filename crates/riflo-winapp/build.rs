// Windows kaynak gömme: exe simgesi. embed-resource llvm-rc gerektirir —
// cargo-xwin zincirinde brew llvm sağlar (keg-only: PATH'e burada eklenir).
fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let brew_llvm = "/opt/homebrew/opt/llvm/bin";
    if std::path::Path::new(brew_llvm).exists() {
        let path = std::env::var("PATH").unwrap_or_default();
        // build script'in kendi process'inde PATH güncellemesi çocuklara geçer
        unsafe { std::env::set_var("PATH", format!("{brew_llvm}:{path}")) };
    }
    println!("cargo:rerun-if-changed=assets/riflo.ico");
    println!("cargo:rerun-if-changed=assets/riflo.rc");
    embed_resource::compile("assets/riflo.rc", embed_resource::NONE)
        .manifest_optional()
        .expect("riflo.rc derlenemedi");
}
