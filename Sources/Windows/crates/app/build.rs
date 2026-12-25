//! Embeds the icon (id 1, which GPUI uses for its windows) and version info.
fn main() {
    println!("cargo:rerun-if-changed=assets/app.ico");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        winresource::WindowsResource::new()
            .set_icon_with_id("assets/app.ico", "1")
            .set("ProductName", "Messenger")
            .set("FileDescription", "Messenger")
            .compile()
            .expect("embed Windows resources");
    }
}
