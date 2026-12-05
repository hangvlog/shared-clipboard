fn main() {
    let os = std::env::var("CARGO_CFG_TARGET_OS").unwrap();
    let mut build = cc::Build::new();
    build.cpp(true).include("native");
    if os == "macos" {
        build
            .files([
                "native/macos.mm",
                "native/macos_ui.mm",
                "native/macos_network.mm",
                "native/macos_storage.mm",
            ])
            .flag("-std=c++17")
            .flag("-fobjc-arc");
        for framework in ["AppKit", "Foundation", "Security", "QuartzCore", "ServiceManagement"] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    } else if os == "windows" {
        build
            .files([
                "native/windows.cpp",
                "native/windows_ui.cpp",
                "native/windows_style.cpp",
                "native/windows_network.cpp",
                "native/windows_clipboard.cpp",
            ])
            .flag_if_supported("/std:c++17")
            .flag_if_supported("/utf-8")
            .define("UNICODE", None)
            .define("_UNICODE", None)
            .define("WIN32_LEAN_AND_MEAN", None);
        for lib in [
            "user32", "shell32", "winhttp", "crypt32", "ole32", "gdiplus", "gdi32", "uxtheme",
            "dwmapi", "advapi32", "wtsapi32",
        ] {
            println!("cargo:rustc-link-lib={lib}");
        }
        compile_windows_resources();
    } else {
        panic!("Desktop supports Windows and macOS");
    }
    build.compile("clipboard_native");
    println!("cargo:rerun-if-changed=native");
    println!("cargo:rerun-if-changed=assets/app.ico");
}

fn find_rc_exe() -> std::path::PathBuf {
    if let Some(rc) = std::env::var_os("RC") {
        return std::path::PathBuf::from(rc);
    }
    if std::process::Command::new("rc.exe")
        .arg("/?")
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status()
        .is_ok()
    {
        return std::path::PathBuf::from("rc.exe");
    }
    let arch = if std::env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("aarch64") {
        "arm64"
    } else {
        "x64"
    };
    let kits = std::path::Path::new(r"C:\Program Files (x86)\Windows Kits\10\bin");
    if let Ok(entries) = std::fs::read_dir(kits) {
        let mut versions: Vec<_> = entries
            .filter_map(|e| e.ok())
            .map(|e| e.path().join(arch).join("rc.exe"))
            .filter(|p| p.is_file())
            .collect();
        versions.sort();
        if let Some(latest) = versions.pop() {
            return latest;
        }
    }
    std::path::PathBuf::from("rc.exe")
}

fn compile_windows_resources() {
    let out_dir = std::path::PathBuf::from(std::env::var("OUT_DIR").unwrap());
    let res = out_dir.join("windows.res");
    let version = std::env::var("CARGO_PKG_VERSION").unwrap_or_else(|_| "1.1.16".into());
    let mut parts = version
        .split('.')
        .map(|s| s.parse::<u32>().unwrap_or(0));
    let major = parts.next().unwrap_or(1);
    let minor = parts.next().unwrap_or(1);
    let patch = parts.next().unwrap_or(0);
    let rc = find_rc_exe();
    let status = std::process::Command::new(&rc)
        .args(["/nologo", "/c65001", "/fo"])
        .arg(&res)
        .arg(format!("/DSC_VER_MAJOR={major}"))
        .arg(format!("/DSC_VER_MINOR={minor}"))
        .arg(format!("/DSC_VER_PATCH={patch}"))
        .arg(format!("/DSC_VER_RAW={version}"))
        .arg("native/windows.rc")
        .status()
        .unwrap_or_else(|e| panic!("failed to run {}: {e}", rc.display()));
    assert!(status.success(), "rc.exe failed compiling native/windows.rc");
    println!("cargo:rustc-link-arg-bin=shared-clipboard={}", res.display());
}
